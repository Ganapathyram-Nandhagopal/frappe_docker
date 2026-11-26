#!/bin/bash
# Pass/fail report for every component. Run: sudo erpnext-healthcheck.sh
# Exit code 0 only if everything passes.
APP_DIR=/opt/erpnext
DC="docker compose --project-name erpnext --project-directory $APP_DIR -f $APP_DIR/compose.yaml --env-file $APP_DIR/.env"
SITE="$(grep '^SITE_NAME=' "$APP_DIR/.env" | cut -d= -f2)"
# Test through the real TLS endpoint but without depending on hair-pin NAT.
CURL=(curl -fsS --max-time 15 --resolve "$SITE:443:127.0.0.1")
fail=0
chk() { local name="$1"; shift; local out; if out="$("$@" 2>&1)"; then echo "PASS  $name"; else echo "FAIL  $name: $(echo "$out" | tail -1)"; fail=1; fi; }

echo "== ERPNext health $(date -u +%FT%TZ)  site=$SITE  arch=$(uname -m)"
for s in backend frontend websocket queue-short queue-long scheduler db redis-cache redis-queue proxy; do
  chk "container $s running" bash -c "[ \"\$($DC ps --format '{{.State}}' $s)\" = running ]"
done
chk "MariaDB healthy"        bash -c "[ \"\$($DC ps --format '{{.Health}}' db)\" = healthy ]"
chk "MariaDB query from app" $DC exec -T backend bench --site "$SITE" execute frappe.get_installed_apps
chk "Redis cache ping"       bash -c "$DC exec -T redis-cache redis-cli ping | grep -q PONG"
chk "Redis queue ping + AOF" bash -c "$DC exec -T redis-queue redis-cli config get appendonly | grep -q yes"
chk "ERPNext app installed"  bash -c "$DC exec -T backend bench --site '$SITE' list-apps | grep -q '^erpnext'"
chk "Scheduler enabled"      bash -c "! $DC exec -T backend bench --site '$SITE' scheduler status | grep -qi disabled"
chk "Workers online >= 2"    bash -c "n=\$($DC exec -T backend bench doctor 2>/dev/null | awk -F': ' '/Workers online/{print \$2}'); [ \"\${n:-0}\" -ge 2 ]"
chk "Let's Encrypt cert"     bash -c "echo | openssl s_client -connect 127.0.0.1:443 -servername '$SITE' 2>/dev/null | openssl x509 -noout -issuer | grep -qi \"let's encrypt\""
chk "HTTPS /api/method/ping" bash -c "${CURL[*]} https://$SITE/api/method/ping | grep -q pong"
chk "Login page"             bash -c "${CURL[*]} https://$SITE/login | grep -qi login"
chk "Socket.io handshake"    bash -c "${CURL[*]} 'https://$SITE/socket.io/?EIO=4&transport=polling' | grep -q sid"
echo "INFO  host TCP listeners (expect only :22 :80 :443 + loopback): $(ss -Hltn | awk '{print $4}' | sort -u | tr '\n' ' ')"
chk "Backup timer active"    systemctl is-active --quiet erpnext-backup.timer
[ $fail -eq 0 ] && echo "RESULT: ALL PASS" || echo "RESULT: FAILURES ABOVE"
exit $fail
