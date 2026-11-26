#!/bin/bash
# Points <subdomain>.duckdns.org at this VM's current public IP.
set -euo pipefail
. /opt/erpnext/secrets/duckdns.env
r="$(curl -fsS "https://www.duckdns.org/update?domains=${DUCKDNS_SUBDOMAIN}&token=${DUCKDNS_TOKEN}&ip=")"
echo "[duckdns] $(date -u +%FT%TZ) $r"
[ "$r" = "OK" ]
