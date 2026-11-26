#!/bin/bash
# Restore an ERPNext backup set created by backup.sh.
#   sudo erpnext-restore.sh /opt/erpnext/backups/20261201T023000Z
# Overwrites the current site's database and files. Takes a safety backup first.
set -euo pipefail
APP_DIR=/opt/erpnext
SET="${1:?usage: erpnext-restore.sh <backup-set-directory>}"
DC="docker compose --project-name erpnext --project-directory $APP_DIR -f $APP_DIR/compose.yaml --env-file $APP_DIR/.env"
SITE="$(grep '^SITE_NAME=' "$APP_DIR/.env" | cut -d= -f2)"

[ -d "$SET" ] || { echo "not a directory: $SET"; exit 1; }
( cd "$SET" && sha256sum -c --quiet SHA256SUMS ) || { echo "checksum mismatch; refusing to restore"; exit 1; }
db="$(ls "$SET"/*-database.sql.gz)"; pub="$(ls "$SET"/*-files.t*)"; prv="$(ls "$SET"/*-private-files.t*)"
cfg="$(ls "$SET"/*-site_config_backup.json)"

read -r -p "Restore $SET over $SITE? This replaces current data. Type the site name to confirm: " ans
[ "$ans" = "$SITE" ] || { echo "aborted"; exit 1; }

echo "Safety backup of current state..."; /usr/local/bin/erpnext-backup.sh

CID="$($DC ps -q backend)"; T=/tmp/erpnext-restore
$DC exec -T backend mkdir -p "$T"
for f in "$db" "$pub" "$prv"; do docker cp "$f" "$CID:$T/"; done
KEY="$(jq -r '.encryption_key // empty' "$cfg")"

$DC stop queue-short queue-long scheduler
cat "$APP_DIR/secrets/db_root_password" | $DC exec -T backend bash -c \
  'read -r DBPW; exec bench --site "$0" restore "$1" --with-public-files "$2" --with-private-files "$3" --db-root-password "$DBPW" --force' \
  "$SITE" "$T/$(basename "$db")" "$T/$(basename "$pub")" "$T/$(basename "$prv")"
# Restored data was encrypted with the backed-up key (passwords, API secrets).
[ -n "$KEY" ] && $DC exec -T backend bench --site "$SITE" set-config encryption_key "$KEY"
$DC exec -T backend bench --site "$SITE" migrate
$DC exec -T backend rm -rf "$T"
$DC start queue-short queue-long scheduler
$DC restart backend websocket
echo "Restore complete. Log in again; Administrator password is the one from the backup's time."
