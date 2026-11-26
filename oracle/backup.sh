#!/bin/bash
# Daily ERPNext backup (systemd: erpnext-backup.timer, 02:30 server time).
#   * bench backup --with-files --compress  -> database .sql.gz, public files .tgz,
#     private files .tgz, site_config backup .json (contains the encryption key)
#   * integrity check of every new file (gzip -t, tar -t, dump-completed marker, JSON parse)
#   * copied to /opt/erpnext/backups/<UTC timestamp>/ with a SHA256SUMS file
#   * 7-day retention in both places
# WARNING: these copies sit on the SAME boot volume as the live data. They protect
# against mistakes and corruption, not against losing the disk or the VM.
# Download them off the VM with download-backups.sh (runs on your own PC).
set -euo pipefail
APP_DIR=/opt/erpnext
KEEP_DAYS="${KEEP_DAYS:-7}"
DC="docker compose --project-name erpnext --project-directory $APP_DIR -f $APP_DIR/compose.yaml --env-file $APP_DIR/.env"
SITE="$(grep '^SITE_NAME=' "$APP_DIR/.env" | cut -d= -f2)"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$APP_DIR/backups/$STAMP"
TMP="/tmp/erpnext-backup-$STAMP"
log() { echo "[backup $(date -u +%FT%TZ)] $*"; }
fail() { log "FAILED: $*"; $DC exec -T backend rm -rf "$TMP" 2>/dev/null || true; exit 1; }

# Write this run's files to a dedicated folder so "which files are new" is exact.
$DC exec -T backend mkdir -p "$TMP"
$DC exec -T backend bench --site "$SITE" backup --with-files --compress --backup-path "$TMP" \
  || fail "bench backup"

install -d -m 700 "$APP_DIR/backups"
install -d -m 700 "$OUT"
docker cp "$($DC ps -q backend):$TMP/." "$OUT/" >/dev/null || fail "docker cp"
$DC exec -T backend rm -rf "$TMP"
chmod 600 "$OUT"/*

# ---- integrity
db=( "$OUT"/*-database.sql.gz ); pub=( "$OUT"/*-files.t* ); prv=( "$OUT"/*-private-files.t* ); cfg=( "$OUT"/*-site_config_backup.json )
[ -f "${db[0]}" ]  || fail "no database dump produced"
[ -f "${pub[0]}" ] || fail "no public files archive produced"
[ -f "${prv[0]}" ] || fail "no private files archive produced"
[ -f "${cfg[0]}" ] || fail "no site_config backup produced"
gzip -t "${db[0]}"                                   || fail "database dump is not valid gzip"
{ zcat "${db[0]}" | tail -c 4096 || true; } | grep -q "Dump completed" || fail "database dump is truncated"
# (gzip -t already proved the stream; "|| true" stops grep -q's early exit tripping pipefail)
{ zcat "${db[0]}" || true; } | grep -q -m1 "CREATE TABLE \`tabDocType\`" || fail "database dump has no Frappe tables"
tar -tzf "${pub[0]}" >/dev/null                      || fail "public files archive unreadable"
tar -tzf "${prv[0]}" >/dev/null                      || fail "private files archive unreadable"
jq -e .db_name "${cfg[0]}" >/dev/null                || fail "site_config backup unreadable"
( cd "$OUT" && sha256sum -- * > SHA256SUMS )
log "verified: $(cd "$OUT" && du -ch -- *.gz *.t* | tail -1 | cut -f1) in $OUT"

# ---- retention (host copy; bench's own folder is not used by this script)
find "$APP_DIR/backups" -mindepth 1 -maxdepth 1 -type d -mtime +"$KEEP_DAYS" -exec rm -rf {} +
# also prune anything bench's scheduler-driven backups left in the site folder
$DC exec -T backend find "sites/$SITE/private/backups" -type f -mtime +"$KEEP_DAYS" -delete || true
log "ok: $(find "$APP_DIR/backups" -mindepth 1 -maxdepth 1 -type d | wc -l) backup sets kept"
