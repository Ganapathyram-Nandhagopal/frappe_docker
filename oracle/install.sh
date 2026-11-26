#!/bin/bash
# ERPNext v15 installer for an Oracle Cloud Always Free Ampere A1 VM
# (Ubuntu 24.04 aarch64). Idempotent: safe to re-run.
#
# Usage (as root):  SITE_NAME=erpnext-demo.duckdns.org LETSENCRYPT_EMAIL=you@x.com \
#                   DUCKDNS_SUBDOMAIN=erpnext-demo DUCKDNS_TOKEN=... ./install.sh
# cloud-init.yaml calls this automatically on first boot.
set -euo pipefail

APP_DIR=/opt/erpnext
SECRETS="$APP_DIR/secrets"
STATUS="$APP_DIR/status.txt"
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
log() { echo "[install $(date -u +%H:%M:%S)] $*" | tee -a "$APP_DIR/install.log"; }

mkdir -p "$APP_DIR" "$SECRETS" && chmod 700 "$SECRETS"

# ---------------------------------------------------------------- 0. sanity
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
ARCH="$(uname -m)"
[ "$ARCH" = "aarch64" ] || { log "ERROR: expected aarch64 (Ampere A1), got $ARCH"; exit 1; }
: "${SITE_NAME:?SITE_NAME required, e.g. erpnext-demo.duckdns.org}"
: "${LETSENCRYPT_EMAIL:?LETSENCRYPT_EMAIL required}"

# ---------------------------------------------------------------- 1. OS packages
log "Installing Docker (Ubuntu packages, arm64)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q docker.io docker-compose-v2 curl jq iptables-persistent unattended-upgrades
systemctl enable --now docker

# 2 GB swap as a safety net for bench build/migrate spikes
if ! swapon --show | grep -q /swapfile; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# ---------------------------------------------------------------- 2. host firewall
# Oracle's Ubuntu images ship iptables rules that REJECT everything except SSH.
# OCI Security List must ALSO allow 80/443 (see README).
for p in 80 443; do
  iptables -C INPUT -p tcp --dport $p -m state --state NEW -j ACCEPT 2>/dev/null \
    || iptables -I INPUT 5 -p tcp --dport $p -m state --state NEW -j ACCEPT
done
netfilter-persistent save >/dev/null
log "Host firewall: 22, 80, 443 open; everything else rejected"

# ---------------------------------------------------------------- 3. secrets
gen() { openssl rand -base64 36 | tr -d '/+=' | cut -c1-32; }
[ -s "$SECRETS/db_root_password" ] || gen > "$SECRETS/db_root_password"
[ -s "$SECRETS/admin_password" ]   || gen > "$SECRETS/admin_password"
chmod 600 "$SECRETS"/*

cat > "$APP_DIR/.env" <<EOF
SITE_NAME=$SITE_NAME
LETSENCRYPT_EMAIL=$LETSENCRYPT_EMAIL
DB_PASSWORD=$(cat "$SECRETS/db_root_password")
DB_BUFFER_POOL=${DB_BUFFER_POOL:-1G}
GUNICORN_WORKERS=${GUNICORN_WORKERS:-3}
DOCKER_SUBNET=172.28.0.0/16
EOF
chmod 600 "$APP_DIR/.env"
install -m 644 "$REPO_DIR/compose.yaml" "$APP_DIR/compose.yaml"
DC="docker compose --project-name erpnext --project-directory $APP_DIR -f $APP_DIR/compose.yaml --env-file $APP_DIR/.env"

# ---------------------------------------------------------------- 4. DuckDNS
if [ -n "${DUCKDNS_SUBDOMAIN:-}" ] && [ -n "${DUCKDNS_TOKEN:-}" ]; then
  umask 077
  printf 'DUCKDNS_SUBDOMAIN=%s\nDUCKDNS_TOKEN=%s\n' "$DUCKDNS_SUBDOMAIN" "$DUCKDNS_TOKEN" > "$SECRETS/duckdns.env"
  umask 022
  install -m 755 "$REPO_DIR/duckdns-update.sh" /usr/local/bin/duckdns-update.sh
  install -m 644 "$REPO_DIR/systemd/duckdns.service" "$REPO_DIR/systemd/duckdns.timer" /etc/systemd/system/
  systemctl daemon-reload && systemctl enable --now duckdns.timer
  /usr/local/bin/duckdns-update.sh
  log "Waiting for $SITE_NAME to resolve to this VM"
  MYIP="$(curl -fsS https://api.ipify.org || true)"
  for i in $(seq 1 30); do
    [ "$(getent ahostsv4 "$SITE_NAME" | awk 'NR==1{print $1}')" = "$MYIP" ] && break; sleep 10
  done
fi

# ---------------------------------------------------------------- 5. images
log "Pulling pinned arm64 images and verifying architecture"
$DC pull -q
for img in $($DC config --images | sort -u); do
  a="$(docker image inspect --format '{{.Architecture}}' "$img")"
  [ "$a" = "arm64" ] || { log "ERROR: $img is $a, not arm64"; exit 1; }
  log "  arm64 ok: $img"
done

# ---------------------------------------------------------------- 6. start stack
log "Starting stack"
$DC up -d --remove-orphans
for i in $(seq 1 60); do
  [ "$($DC ps -a --format '{{.Service}} {{.State}} {{.ExitCode}}' | awk '$1=="configurator"{print $2$3}')" = "exited0" ] && break
  sleep 5
done

# ---------------------------------------------------------------- 7. site
if $DC exec -T backend test -f "sites/$SITE_NAME/site_config.json"; then
  log "Site exists; running migrate"
  $DC exec -T backend bench --site "$SITE_NAME" migrate
else
  log "Creating site $SITE_NAME + installing ERPNext (5-15 min on 2 OCPU)"
  $DC exec -T \
    -e DBPW="$(cat "$SECRETS/db_root_password")" \
    -e ADMINPW="$(cat "$SECRETS/admin_password")" \
    backend bash -c 'bench new-site "'"$SITE_NAME"'" \
      --mariadb-user-host-login-scope=% \
      --db-root-password "$DBPW" \
      --admin-password "$ADMINPW" \
      --install-app erpnext \
      --set-default'
fi
$DC exec -T backend bench --site "$SITE_NAME" enable-scheduler
$DC exec -T backend bench --site "$SITE_NAME" set-config host_name "https://$SITE_NAME"
$DC restart queue-short queue-long scheduler websocket

# ---------------------------------------------------------------- 8. backups + boot
install -m 755 "$REPO_DIR/backup.sh" /usr/local/bin/erpnext-backup.sh
install -m 755 "$REPO_DIR/healthcheck.sh" /usr/local/bin/erpnext-healthcheck.sh
install -m 644 "$REPO_DIR"/systemd/erpnext-backup.{service,timer} /etc/systemd/system/
systemctl daemon-reload && systemctl enable --now erpnext-backup.timer
# Docker's restart: unless-stopped brings containers back after reboot;
# docker.service is enabled above.

# ---------------------------------------------------------------- 9. report
sleep 20
/usr/local/bin/erpnext-healthcheck.sh | tee "$STATUS"
log "Done. Administrator password: sudo cat $SECRETS/admin_password"
