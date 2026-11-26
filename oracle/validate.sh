#!/bin/bash
# Static checks for the Oracle ARM64 stack (no cloud access needed).
set -euo pipefail
cd "$(dirname "$0")"
env=$(mktemp); printf 'SITE_NAME=t.duckdns.org\nLETSENCRYPT_EMAIL=t@example.com\nDB_PASSWORD=x\n' > "$env"
docker compose -p erpnext -f compose.yaml --env-file "$env" config --format json > "$env.json"
python3 - "$env.json" <<'PY'
import json,sys
s=json.load(open(sys.argv[1]))["services"]
need={"configurator","backend","frontend","websocket","queue-short","queue-long","scheduler","db","redis-cache","redis-queue","proxy"}
assert need==set(s), set(s)^need
for n,v in s.items():
    assert v.get("platform")=="linux/arm64", n
    assert "@sha256:" in v["image"], n
    assert v.get("restart") in ("unless-stopped","on-failure"), n
    assert not v.get("ports") or n=="proxy", f"{n} publishes ports"
print("compose: 11 services, all linux/arm64, digest-pinned, restart set, only proxy exposed")
PY
grep -q 'platform: linux/amd64' compose.yaml && { echo "FAIL: amd64 platform present"; exit 1; } || true
for f in install.sh backup.sh healthcheck.sh duckdns-update.sh; do bash -n "$f"; done; echo "scripts: syntax ok"
python3 -c "import yaml;yaml.safe_load(open('cloud-init.yaml'))"; echo "cloud-init: yaml ok"
rm -f "$env" "$env.json"
