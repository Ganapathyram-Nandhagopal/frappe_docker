#!/bin/bash
# Static + simulated checks for the Oracle ARM64 stack (no cloud access needed).
set -euo pipefail
cd "$(dirname "$0")"
pass() { echo "  ok   $*"; }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

echo "compose.yaml"
mkdir -p "$W/secrets" "$W/traefik"; echo x > "$W/secrets/db_root_password"
sed 's/__SITE_NAME__/t.duckdns.org/' traefik/dynamic.yml.template > "$W/traefik/dynamic.yml"
cp compose.yaml "$W/"
printf 'SITE_NAME=t.duckdns.org\nLETSENCRYPT_EMAIL=t@example.com\n' > "$W/.env"
docker compose -p erpnext --project-directory "$W" -f "$W/compose.yaml" --env-file "$W/.env" config --format json > "$W/c.json"
python3 - "$W/c.json" <<'PY'
import json,sys
c=json.load(open(sys.argv[1])); s=c["services"]
need={"configurator","backend","frontend","websocket","queue-short","queue-long","scheduler","db","redis-cache","redis-queue","proxy"}
assert need==set(s), set(s)^need
for n,v in s.items():
    assert v.get("platform")=="linux/arm64", n
    assert "@sha256:" in v["image"], n
    assert v.get("restart")==("on-failure" if n=="configurator" else "unless-stopped"), n
    assert not v.get("ports") or n=="proxy", f"{n} publishes ports"
    for vol in v.get("volumes",[]):
        assert "docker.sock" not in vol.get("source",""), f"{n} mounts docker.sock"
    env=v.get("environment") or {}
    assert not any("PASSWORD" in k and not k.endswith("_FILE") for k in env), f"{n} has password env"
assert [p["published"] for p in s["proxy"]["ports"]]==["80","443"]
assert s["proxy"]["networks"]["erpnext"]["aliases"]==["t.duckdns.org"]
for n,t in {"db":"/var/lib/mysql","backend":"/home/frappe/frappe-bench/sites","redis-queue":"/data","proxy":"/letsencrypt"}.items():
    assert any(x["target"]==t and x["type"]=="volume" for x in s[n]["volumes"]), (n,t)
print("  ok   11 services: linux/arm64, digest-pinned, restart policy, only proxy :80/:443,")
print("       no docker.sock, no password env vars, named volumes for db/sites/queue/certs")
PY
grep -q 'platform: linux/amd64' compose.yaml && { echo "FAIL amd64 platform present"; exit 1; }; pass "no linux/amd64"

echo "scripts"
for f in install.sh backup.sh restore.sh healthcheck.sh duckdns-update.sh download-backups.sh; do bash -n "$f"; done
pass "bash syntax (6 scripts)"
python3 -c "import yaml;d=yaml.safe_load(open('cloud-init.yaml'));import re;assert re.search(r'[0-9a-f]{40}', str(d['runcmd']))"
pass "cloud-init parses, pinned to a full commit SHA"
! grep -RInE '(password|token)[=:][[:space:]]*[A-Za-z0-9]{16,}' --exclude=validate.sh . >/dev/null
pass "no literal secrets in repo"

echo "backup.sh (simulated: stub docker, real gzip/tar/jq/sha256 checks)"
S="$W/sim"; mkdir -p "$S/bin" "$S/opt/erpnext" "$S/ctr"
printf 'SITE_NAME=t.duckdns.org\n' > "$S/opt/erpnext/.env"
cat > "$S/bin/docker" <<'STUB'
#!/bin/bash
# minimal docker stub: "compose ... exec -T backend <cmd>", "compose ... ps -q backend", "cp"
C="$SIM/ctr"
if [ "$1" = cp ]; then src="${2#*:}"; cp -r "$C$src" "$3"; exit; fi
args=("$@"); for i in "${!args[@]}"; do [ "${args[$i]}" = exec ] && start=$((i+3)); [ "${args[$i]}" = ps ] && { echo ctr; exit; }; done
cmd=("${args[@]:$start}")
case "${cmd[0]}" in
  mkdir) mkdir -p "$C${cmd[2]}";;
  rm) rm -rf "$C${cmd[2]}";;
  find) exit 0;;
  bench) p="$C${cmd[-1]}"; [ "${FAILMODE:-}" = truncate ] && t="" || t="-- Dump completed on 2026-11-26"
         printf 'CREATE TABLE `tabDocType` (x int);\n%s\n' "$t" | gzip > "$p/x-database.sql.gz"
         mkdir -p "$SIM/f"; echo hi > "$SIM/f/a.txt"
         tar -czf "$p/x-files.tgz" -C "$SIM/f" . ; tar -czf "$p/x-private-files.tgz" -C "$SIM/f" .
         echo '{"db_name":"_abc","encryption_key":"k"}' > "$p/x-site_config_backup.json";;
esac
STUB
chmod +x "$S/bin/docker"
sed "s#APP_DIR=/opt/erpnext#APP_DIR=$S/opt/erpnext#" backup.sh > "$S/backup.sh"
SIM="$S" PATH="$S/bin:$PATH" bash "$S/backup.sh" > "$S/out" 2>&1 || { cat "$S/out"; exit 1; }
set_dir="$(ls -d "$S"/opt/erpnext/backups/*/)"
( cd "$set_dir" && sha256sum -c --quiet SHA256SUMS ) && [ "$(stat -c %a "$set_dir"/x-database.sql.gz)" = 600 ]
pass "good backup: verified, SHA256SUMS written, files 0600"
if SIM="$S" FAILMODE=truncate PATH="$S/bin:$PATH" bash "$S/backup.sh" > "$S/out2" 2>&1; then
  echo "  FAIL truncated dump was accepted"; exit 1; fi
grep -q "truncated" "$S/out2"; pass "truncated dump rejected"
echo "All checks passed."
