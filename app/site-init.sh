#!/bin/bash
# Supervisor one-shot (runs as frappe). Dependencies are already confirmed
# reachable by render-entrypoint.sh before supervisord starts.
#
# First boot : bench new-site + install erpnext + set default + enable scheduler
# Later boots: bench migrate
# Always     : print a health report to the Render log.
set -uo pipefail
cd /home/frappe/frappe-bench

SITE="${SITE_NAME:?SITE_NAME is required}"
MARKER="sites/$SITE/.render-site-ready"
log() { echo "[site-init] $*"; }

if [ ! -f "$MARKER" ]; then
  if [ -d "sites/$SITE" ]; then
    log "Found incomplete site from an interrupted first boot; recreating it."
    FORCE="--force"
  else
    FORCE=""
  fi
  log "Creating site $SITE and installing ERPNext (takes 5-10 minutes)..."
  if bench new-site "$SITE" $FORCE \
      --db-root-username root \
      --db-root-password "$DB_ROOT_PASSWORD" \
      --mariadb-user-host-login-scope='%' \
      --admin-password "$ADMIN_PASSWORD" \
      --install-app erpnext \
      --set-default; then
    bench --site "$SITE" enable-scheduler
    bench --site "$SITE" set-maintenance-mode off
    touch "$MARKER"
    log "Site $SITE created."
  else
    log "ERROR: bench new-site failed. See output above."
    exit 1
  fi
else
  log "Site exists; running migrations."
  bench --site "$SITE" migrate || { log "ERROR: migrate failed"; exit 1; }
  bench use "$SITE"
fi

if [ -n "${RENDER_EXTERNAL_URL:-}" ]; then
  bench --site "$SITE" set-config host_name "$RENDER_EXTERNAL_URL"
fi
[ -n "${PUBLIC_HOST_NAME:-}" ] && bench --site "$SITE" set-config host_name "$PUBLIC_HOST_NAME"

# Workers/scheduler started before the site existed; restart so they pick it up.
supervisorctl -c /etc/supervisor/supervisord.conf restart worker-short worker-long scheduler socketio >/dev/null 2>&1 || true

log "---- health report ----"
bench --site "$SITE" execute frappe.get_installed_apps 2>&1 | sed 's/^/[site-init] mariadb query (installed apps): /'
for p in "${REDIS_CACHE_PORT:-6379}" "${REDIS_QUEUE_PORT:-6380}"; do
  echo "[site-init] redis :$p ping: $(redis-cli -h "$REDIS_HOST" -p "$p" -a "$REDIS_PASSWORD" --no-auth-warning ping 2>&1)"
done
bench --site "$SITE" scheduler status 2>&1 | sed 's/^/[site-init] /'
bench doctor 2>&1 | sed 's/^/[site-init] doctor: /'
bench --site "$SITE" list-apps 2>&1 | sed 's/^/[site-init] app: /'
log "---- end health report ----"
log "READY"
