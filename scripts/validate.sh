#!/bin/bash
# Static checks that run without Docker Hub access.
set -euo pipefail
cd "$(dirname "$0")/.."
fail=0
ok()  { echo "  ok   $*"; }
bad() { echo "  FAIL $*"; fail=1; }

echo "Shell syntax"
for f in app/render-entrypoint.sh app/site-init.sh; do bash -n "$f" && ok "$f" || bad "$f"; done
sh -n redis/start.sh && ok redis/start.sh || bad redis/start.sh

echo "render.yaml"
python3 - <<'EOF' && ok "parses; services, regions, disks, refs consistent" || bad "render.yaml"
import yaml, sys
d = yaml.safe_load(open("render.yaml"))
svcs = {s["name"]: s for s in d["services"]}
assert set(svcs) == {"erpnext-demo", "erpnext-mariadb", "erpnext-redis"}, svcs.keys()
assert len({s["region"] for s in svcs.values()}) == 1, "services in different regions"
assert svcs["erpnext-mariadb"]["type"] == "pserv" and svcs["erpnext-redis"]["type"] == "pserv"
assert "disk" in svcs["erpnext-demo"] and "disk" in svcs["erpnext-mariadb"]
for s in svcs.values():
    for e in s.get("envVars", []):
        fs = e.get("fromService")
        if fs:
            tgt = svcs[fs["name"]]
            assert tgt["type"] == fs["type"]
            if "envVarKey" in fs:
                assert fs["envVarKey"] in {x["key"] for x in tgt["envVars"]}, fs
        v = str(e.get("value", ""))
        assert not any(w in e["key"] for w in ("PASSWORD", "SECRET", "KEY")) or "value" not in e, \
            f"hard-coded secret: {e['key']}"
EOF

echo "supervisord.conf"
python3 - <<'EOF' && ok "parses; all ERPNext processes present" || bad "supervisord.conf"
import configparser
c = configparser.RawConfigParser(); c.read("app/supervisord.conf")
need = {"nginx", "gunicorn", "socketio", "worker-short", "worker-long", "scheduler", "site-init"}
have = {s.split(":", 1)[1] for s in c.sections() if s.startswith("program:")}
assert need <= have, need - have
EOF

echo "Secrets scan"
if grep -RInE '(password|secret|token)\s*[:=]\s*["'\'']?[A-Za-z0-9+/]{12,}' --exclude-dir=.git --exclude=validate.sh . ; then
  bad "possible secret committed"
else ok "no literal secrets"; fi

[ $fail -eq 0 ] && echo "All checks passed." || { echo "Checks failed."; exit 1; }
