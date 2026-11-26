#!/bin/bash
# Prints a pass/fail report for every component. Run: sudo erpnext-healthcheck.sh
APP_DIR=/opt/erpnext
DC="docker compose --project-name erpnext --project-directory $APP_DIR -f $APP_DIR/compose.yaml --env-file $APP_DIR/.env"
SITE="$(grep '^SITE_NAME=' "$APP_DIR/.env" | cut -d= -f2)"
fail=0
chk() { local name="$1"; shift; if out="$("$@" 2>&1)"; then echo "PASS  $name"; else echo "FAIL  $name: $(echo "$out" | tail -1)"; fail=1; fi; }

echo "== ERPNext health $(date -u +%FT%TZ)  site=$SITE  arch=$(uname -m)"
for s in backend frontend websocket queue-short queue-long scheduler db redis-cache redis-queue proxy; do
  chk "container $s running" bash -c "[ \"\$($DC ps --format '{{.State}}' $s)\" = running ]"
done
chk "MariaDB query"        $DC exec -T backend bench --site "$SITE" execute frappe.get_installed_apps
chk "Redis cache ping"     $DC exec -T redis-cache redis-cli ping
chk "Redis queue ping"     $DC exec -T redis-queue redis-cli ping
chk "ERPNext installed"    bash -c "$DC exec -T backend bench --site '$SITE' list-apps | grep -q erpnext"
chk "Scheduler enabled"    bash -c "$DC exec -T backend bench --site '$SITE' scheduler status | grep -qi enabled"
chk "Workers registered"   bash -c "$DC exec -T backend bench doctor | grep -qi 'worker'"
chk "HTTPS /api/method/ping" bash -c "curl -fsS https://$SITE/api/method/ping | grep -q pong"
chk "Login page"           bash -c "curl -fsS https://$SITE/login | grep -qi 'login'"
chk "Socket.io handshake"  bash -c "curl -fsS 'https://$SITE/socket.io/?EIO=4&transport=polling' | grep -q sid"
chk "Backup timer active"  systemctl is-active --quiet erpnext-backup.timer
[ $fail -eq 0 ] && echo "RESULT: ALL PASS" || echo "RESULT: FAILURES ABOVE"
exit $fail
