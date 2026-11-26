#!/bin/bash
# Runs as root at container start, before supervisord.
# 1. Fix ownership of the Render disk mounted on sites/
# 2. Re-create files the disk mount hides (apps.txt, assets link)
# 3. Wait for MariaDB and both Redis ports
# 4. Write common_site_config.json from environment variables
set -euo pipefail
umask 0002

BENCH=/home/frappe/frappe-bench
SITES="$BENCH/sites"

: "${DB_HOST:?DB_HOST is required}"
: "${DB_ROOT_PASSWORD:?DB_ROOT_PASSWORD is required}"
: "${REDIS_HOST:?REDIS_HOST is required}"
: "${REDIS_PASSWORD:?REDIS_PASSWORD is required}"
DB_PORT="${DB_PORT:-3306}"
REDIS_CACHE_PORT="${REDIS_CACHE_PORT:-6379}"
REDIS_QUEUE_PORT="${REDIS_QUEUE_PORT:-6380}"
export GUNICORN_WORKERS="${GUNICORN_WORKERS:-2}"
export GUNICORN_THREADS="${GUNICORN_THREADS:-4}"
export GUNICORN_TIMEOUT="${GUNICORN_TIMEOUT:-120}"

log() { echo "[entrypoint] $*"; }

# --- 1. disk ownership (fresh Render disks are root-owned) -----------------
mkdir -p "$SITES"
if [ "$(stat -c %u "$SITES")" != "1000" ]; then
  log "Fixing ownership of $SITES"
  chown -R frappe:0 "$SITES"
fi
chmod g+rwX "$SITES"

# --- 2. files hidden by the disk mount ---------------------------------------
ls -1 "$BENCH/apps" > "$SITES/apps.txt"
rm -rf "$SITES/assets"
ln -s "$BENCH/assets" "$SITES/assets"
chown -h frappe:0 "$SITES/apps.txt" "$SITES/assets"

# --- 3. wait for dependencies -----------------------------------------------
wait_for() {
  local name="$1"; shift
  for i in $(seq 1 90); do
    if "$@" >/dev/null 2>&1; then log "$name is reachable"; return 0; fi
    log "Waiting for $name ($i/90)..."; sleep 5
  done
  log "ERROR: $name not reachable after 7.5 minutes"; exit 1
}
wait_for "MariaDB $DB_HOST:$DB_PORT" \
  mariadb-admin --host="$DB_HOST" --port="$DB_PORT" --user=root --password="$DB_ROOT_PASSWORD" ping
wait_for "Redis cache $REDIS_HOST:$REDIS_CACHE_PORT" \
  sh -c "redis-cli -h '$REDIS_HOST' -p '$REDIS_CACHE_PORT' -a \"\$REDIS_PASSWORD\" --no-auth-warning ping | grep -q PONG"
wait_for "Redis queue $REDIS_HOST:$REDIS_QUEUE_PORT" \
  sh -c "redis-cli -h '$REDIS_HOST' -p '$REDIS_QUEUE_PORT' -a \"\$REDIS_PASSWORD\" --no-auth-warning ping | grep -q PONG"

# --- 4. common_site_config.json ----------------------------------------------
cd "$BENCH"
as_frappe() { setpriv --reuid=1000 --regid=0 --init-groups env HOME=/home/frappe "$@"; }
[ -f "$SITES/common_site_config.json" ] || echo '{}' > "$SITES/common_site_config.json"
chown frappe:0 "$SITES/common_site_config.json"

# Render-generated secrets are base64 (may contain / + =): URL-encode for redis:// URLs.
REDIS_PW_ENC="$(python3 -c 'import os,urllib.parse;print(urllib.parse.quote(os.environ["REDIS_PASSWORD"],safe=""))')"
REDIS_CACHE_URL="redis://:${REDIS_PW_ENC}@${REDIS_HOST}:${REDIS_CACHE_PORT}"
REDIS_QUEUE_URL="redis://:${REDIS_PW_ENC}@${REDIS_HOST}:${REDIS_QUEUE_PORT}"
as_frappe bench set-config -g  db_host "$DB_HOST"
as_frappe bench set-config -gp db_port "$DB_PORT"
as_frappe bench set-config -g  redis_cache "$REDIS_CACHE_URL"
as_frappe bench set-config -g  redis_queue "$REDIS_QUEUE_URL"
as_frappe bench set-config -g  redis_socketio "$REDIS_QUEUE_URL"
as_frappe bench set-config -gp socketio_port 9000
# socket.io authenticates users by calling the backend; send that straight to
# gunicorn on localhost instead of out through Render's public edge.
as_frappe bench set-config -g  webserver_host 127.0.0.1
as_frappe bench set-config -gp webserver_port 8000
log "common_site_config.json written (secrets not printed)"

# nginx: route every Host header to the single ERPNext site, trust Render's TLS proxy
export FRAPPE_SITE_NAME_HEADER="${SITE_NAME:?SITE_NAME is required}"
export TRUST_UPSTREAM_FORWARDED_PROTO=on
export UPSTREAM_REAL_IP_ADDRESS="${UPSTREAM_REAL_IP_ADDRESS:-10.0.0.0/8}"
export UPSTREAM_REAL_IP_RECURSIVE=on

exec "$@"
