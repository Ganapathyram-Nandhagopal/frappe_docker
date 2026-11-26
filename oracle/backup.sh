#!/bin/bash
# Daily ERPNext backup: DB dump + public/private files via bench, kept 7 days.
# Backups land in the sites volume (sites/<site>/private/backups) and are
# copied to /opt/erpnext/backups on the host for easy download (scp).
set -euo pipefail
APP_DIR=/opt/erpnext
KEEP_DAYS="${KEEP_DAYS:-7}"
DC="docker compose --project-name erpnext --project-directory $APP_DIR -f $APP_DIR/compose.yaml --env-file $APP_DIR/.env"
SITE="$(grep '^SITE_NAME=' "$APP_DIR/.env" | cut -d= -f2)"

$DC exec -T backend bench --site "$SITE" backup --with-files --compress
$DC exec -T backend find "sites/$SITE/private/backups" -type f -mtime +"$KEEP_DAYS" -delete

mkdir -p "$APP_DIR/backups" && chmod 700 "$APP_DIR/backups"
CID="$($DC ps -q backend)"
docker cp "$CID:/home/frappe/frappe-bench/sites/$SITE/private/backups/." "$APP_DIR/backups/"
find "$APP_DIR/backups" -type f -mtime +"$KEEP_DAYS" -delete
echo "[backup] $(date -u +%FT%TZ) ok: $(ls "$APP_DIR/backups" | wc -l) files in $APP_DIR/backups"
