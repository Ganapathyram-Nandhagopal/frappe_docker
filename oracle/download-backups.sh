#!/bin/bash
# Run on YOUR computer (Linux/macOS/WSL), not on the VM. Copies all backup sets
# off the Oracle VM and re-verifies checksums locally.
#   ./download-backups.sh ubuntu@erpnext-demo.duckdns.org ~/erpnext-backups
# This is the only copy that survives losing the VM/disk. Keep it somewhere safe:
# it contains the site's encryption key and all business data.
set -euo pipefail
HOST="${1:?usage: download-backups.sh user@host [local-dir]}"
DEST="${2:-$HOME/erpnext-backups}"
mkdir -p "$DEST" && chmod 700 "$DEST"
# backups are root-owned 0600 on the VM; stream them via sudo tar
ssh "$HOST" 'sudo tar -C /opt/erpnext/backups -cf - .' | tar -C "$DEST" -xf -
verify() { if command -v sha256sum >/dev/null; then sha256sum -c --quiet SHA256SUMS; else shasum -a 256 -c --quiet SHA256SUMS; fi; }
bad=0
for d in "$DEST"/*/; do
  if ( cd "$d" && verify ); then echo "ok   $d"; else echo "BAD  $d"; bad=1; fi
done
exit $bad
