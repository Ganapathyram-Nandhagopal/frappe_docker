#!/bin/bash
# ERPNext v15 installer for Oracle Cloud Always Free Ampere A1 (Ubuntu 24.04 aarch64).
#
# Runs as the systemd unit erpnext-install.service, which repeats on every boot
# until /opt/erpnext/.installed exists. Every step is idempotent, so a reboot or
# failure midway is recovered by simply running it again:
#     sudo systemctl start erpnext-install   (or: sudo bash install.sh)
#
# Inputs (from /root/erpnext-install.env, written by cloud-init):
#   SITE_NAME, LETSENCRYPT_EMAIL, DUCKDNS_SUBDOMAIN, DUCKDNS_TOKEN
# Secrets are generated here and are never printed.
set -euo pipefail
umask 022

APP_DIR=/opt/erpnext
SECRETS="$APP_DIR/secrets"
SRC="$(cd "$(dirname "$0")" && pwd)"
INPUT_ENV=/root/erpnext-install.env
mkdir -p "$APP_DIR"
log() { echo "[install $(date -u +%FT%TZ)] $*"; }
die() { log "ERROR: $*"; exit 1; }

[ "$(id -u)" = 0 ] || die "run as root"
[ "$(uname -m)" = aarch64 ] || die "expected aarch64 (Ampere A1), got $(uname -m)"

# Inputs: first run reads cloud-init's file; later runs reuse the saved copy.
if [ -f "$INPUT_ENV" ]; then set -a; . "$INPUT_ENV"; set +a; fi
if [ -f "$APP_DIR/install-inputs.env" ]; then set -a; . "$APP_DIR/install-inputs.env"; set +a; fi
: "${SITE_NAME:?SITE_NAME missing}"; : "${LETSENCRYPT_EMAIL:?LETSENCRYPT_EMAIL missing}"
case "$SITE_NAME" in *[!a-z0-9.-]*|"") die "SITE_NAME must be a lowercase hostname";; esac
grep -q REPLACE <<<"${DUCKDNS_TOKEN:-}" && die "DUCKDNS_TOKEN still has the placeholder value"
printf 'SITE_NAME=%s\nLETSENCRYPT_EMAIL=%s\n' "$SITE_NAME" "$LETSENCRYPT_EMAIL" > "$APP_DIR/install-inputs.env"

# ------------------------------------------------------------ 1. host firewall
# Done BEFORE Docker is installed, so the saved ruleset never contains Docker's
# own chains (saving those corrupts the next boot). Oracle's Ubuntu image
# REJECTs everything but SSH in INPUT; insert 80/443 just before that REJECT.
log "1/9 host firewall"
export DEBIAN_FRONTEND=noninteractive
echo "iptables-persistent iptables-persistent/autosave_v4 boolean false" | debconf-set-selections
echo "iptables-persistent iptables-persistent/autosave_v6 boolean false" | debconf-set-selections
apt-get update -q
apt-get install -y -q iptables-persistent curl jq gzip tar
if ! systemctl is-active --quiet docker 2>/dev/null; then
  for p in 443 80; do
    if ! iptables -C INPUT -p tcp -m state --state NEW --dport "$p" -j ACCEPT 2>/dev/null; then
      rej="$(iptables -L INPUT --line-numbers -n | awk '$2=="REJECT"{print $1; exit}')"
      if [ -n "$rej" ]; then iptables -I INPUT "$rej" -p tcp -m state --state NEW --dport "$p" -j ACCEPT
      else iptables -A INPUT -p tcp -m state --state NEW --dport "$p" -j ACCEPT; fi
    fi
  done
  netfilter-persistent save >/dev/null
fi

# ------------------------------------------------------------ 2. SSH hardening
log "2/9 ssh: key-only, no root login"
# sshd uses the FIRST value it reads; 01- sorts before the image's 60-cloudimg file.
cat > /etc/ssh/sshd_config.d/01-erpnext.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
sshd -t || die "sshd config test failed"
# Ubuntu 24.04 may socket-activate ssh; reload only if the service is running.
systemctl try-reload-or-restart ssh.service || true

# ------------------------------------------------------------ 3. Docker
log "3/9 docker (Ubuntu arm64 packages) + log rotation"
mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<'EOF'
{ "log-driver": "json-file", "log-opts": { "max-size": "20m", "max-file": "5" } }
EOF
apt-get install -y -q docker.io docker-compose-v2
systemctl enable --now docker
docker compose version >/dev/null || die "docker compose plugin missing"
# Block containers from the instance metadata HTTP endpoint (holds user-data).
# DNS on 169.254.169.254:53 stays allowed.
install -m 644 "$SRC/systemd/erpnext-docker-guard.service" /etc/systemd/system/
systemctl daemon-reload && systemctl enable --now erpnext-docker-guard.service

if ! swapon --show | grep -q /swapfile; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap -q /swapfile && swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# ------------------------------------------------------------ 4. secrets + config
log "4/9 secrets and config"
install -d -m 700 "$SECRETS"
gen() { openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-32; }
[ -s "$SECRETS/db_root_password" ] || gen > "$SECRETS/db_root_password"
[ -s "$SECRETS/admin_password" ]   || gen > "$SECRETS/admin_password"
# db_root_password is bind-mounted into MariaDB, whose entrypoint re-execs as
# uid 999, so the file itself is 0644; the 0700 directory blocks host users.
chmod 644 "$SECRETS/db_root_password"; chmod 600 "$SECRETS/admin_password"

cat > "$APP_DIR/.env" <<EOF
SITE_NAME=$SITE_NAME
LETSENCRYPT_EMAIL=$LETSENCRYPT_EMAIL
DB_BUFFER_POOL=${DB_BUFFER_POOL:-1G}
GUNICORN_WORKERS=${GUNICORN_WORKERS:-3}
DOCKER_SUBNET=172.28.0.0/16
EOF
chmod 600 "$APP_DIR/.env"
install -m 644 "$SRC/compose.yaml" "$APP_DIR/compose.yaml"
install -d -m 755 "$APP_DIR/traefik"
sed "s/__SITE_NAME__/$SITE_NAME/" "$SRC/traefik/dynamic.yml.template" > "$APP_DIR/traefik/dynamic.yml"
DC="docker compose --project-name erpnext --project-directory $APP_DIR -f $APP_DIR/compose.yaml --env-file $APP_DIR/.env"
$DC config -q || die "compose config invalid"

# ------------------------------------------------------------ 5. DuckDNS
log "5/9 DNS"
if [ -n "${DUCKDNS_SUBDOMAIN:-}" ] && [ -n "${DUCKDNS_TOKEN:-}" ]; then
  ( umask 077; printf 'DUCKDNS_SUBDOMAIN=%s\nDUCKDNS_TOKEN=%s\n' "$DUCKDNS_SUBDOMAIN" "$DUCKDNS_TOKEN" > "$SECRETS/duckdns.env" )
fi
if [ -f "$SECRETS/duckdns.env" ]; then
  install -m 755 "$SRC/duckdns-update.sh" /usr/local/bin/duckdns-update.sh
  install -m 644 "$SRC/systemd/duckdns.service" "$SRC/systemd/duckdns.timer" /etc/systemd/system/
  systemctl daemon-reload && systemctl enable --now duckdns.timer
  /usr/local/bin/duckdns-update.sh || log "WARN: DuckDNS update failed (check token)"
fi
MYIP="$(curl -fsS --max-time 10 https://api.ipify.org || true)"
for i in $(seq 1 30); do
  [ -n "$MYIP" ] && [ "$(getent ahostsv4 "$SITE_NAME" | awk 'NR==1{print $1}')" = "$MYIP" ] && { log "  $SITE_NAME -> $MYIP"; break; }
  [ "$i" = 30 ] && log "WARN: $SITE_NAME does not resolve to $MYIP yet; certificate issuance will retry"
  sleep 10
done

# ------------------------------------------------------------ 6. images
log "6/9 pull pinned images and verify arm64"
for i in 1 2 3; do $DC pull -q && break; [ "$i" = 3 ] && die "image pull failed"; sleep 15; done
for img in $($DC config --images | sort -u); do
  a="$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$img")"
  [ "$a" = "linux/arm64" ] || die "$img is $a, expected linux/arm64"
  log "  $a  $img"
done

# ------------------------------------------------------------ 7. start stack
log "7/9 start stack (MariaDB + Redis healthy -> configurator -> ERPNext services)"
# `up -d` itself blocks until db/redis are healthy and configurator exited 0
# (depends_on conditions), then starts the ERPNext services.
$DC up -d --remove-orphans || die "compose up failed. See: $DC logs db configurator"
st="$($DC ps -a --format '{{.Service}} {{.State}} {{.ExitCode}}' | awk '$1=="configurator"{print $2" "$3}')"
[ "$st" = "exited 0" ] || die "configurator did not complete (state: $st). See: $DC logs configurator db"
for s in backend frontend websocket queue-short queue-long scheduler db redis-cache redis-queue proxy; do
  for i in $(seq 1 24); do
    [ "$($DC ps --format '{{.State}}' "$s")" = running ] && break
    [ "$i" = 24 ] && die "service $s is not running after 2 min. See: $DC logs $s"
    sleep 5
  done
done

# ------------------------------------------------------------ 8. site
log "8/9 ERPNext site"
MARK="sites/$SITE_NAME/.erpnext-install-complete"
if $DC exec -T backend test -f "$MARK"; then
  log "  site already installed; running migrate"
  $DC exec -T backend bench --site "$SITE_NAME" migrate
else
  FORCE=""
  if $DC exec -T backend test -d "sites/$SITE_NAME"; then
    log "  incomplete site from an interrupted run; recreating with --force"
    FORCE="--force"
  fi
  log "  bench new-site + install erpnext (10-20 min on 2 OCPU)"
  # Passwords go in on stdin, never on a command line or in the environment.
  { cat "$SECRETS/db_root_password"; echo; cat "$SECRETS/admin_password"; echo; } | \
    $DC exec -T backend bash -c 'read -r DBPW; read -r ADMINPW; exec bench new-site "$0" $1 \
      --mariadb-user-host-login-scope=% \
      --db-root-password "$DBPW" --admin-password "$ADMINPW" \
      --install-app erpnext --set-default' "$SITE_NAME" "$FORCE"
  $DC exec -T backend touch "$MARK"
fi
$DC exec -T backend bench --site "$SITE_NAME" enable-scheduler
$DC exec -T backend bench --site "$SITE_NAME" set-maintenance-mode off
$DC exec -T backend bench --site "$SITE_NAME" set-config host_name "https://$SITE_NAME"
$DC restart queue-short queue-long scheduler websocket

# ------------------------------------------------------------ 9. backups + report
log "9/9 backups, health report"
install -m 755 "$SRC/backup.sh" /usr/local/bin/erpnext-backup.sh
install -m 755 "$SRC/restore.sh" /usr/local/bin/erpnext-restore.sh
install -m 755 "$SRC/healthcheck.sh" /usr/local/bin/erpnext-healthcheck.sh
install -m 644 "$SRC"/systemd/erpnext-backup.{service,timer} /etc/systemd/system/
systemctl daemon-reload && systemctl enable --now erpnext-backup.timer
[ -n "$(ls -A "$APP_DIR/backups" 2>/dev/null)" ] || /usr/local/bin/erpnext-backup.sh || log "WARN: first backup failed"

ok=0
for i in $(seq 1 18); do   # up to 6 min for the Let's Encrypt certificate
  if /usr/local/bin/erpnext-healthcheck.sh > "$APP_DIR/status.txt" 2>&1; then ok=1; break; fi
  sleep 20
done
cat "$APP_DIR/status.txt"
[ "$ok" = 1 ] || die "health check has failures (see /opt/erpnext/status.txt); re-run after fixing"

touch "$APP_DIR/.installed"
rm -f "$INPUT_ENV"   # DuckDNS token now lives only in $SECRETS/duckdns.env (0600)
log "DONE. https://$SITE_NAME  user: Administrator  password: sudo cat $SECRETS/admin_password"
