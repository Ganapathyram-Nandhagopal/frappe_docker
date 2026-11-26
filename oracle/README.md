# ERPNext v15 on Oracle Cloud Always Free (ARM64)

Target: $0/month. One Ampere A1 VM running the full frappe_docker stack.

## Oracle resources (all Always Free-eligible, all in your home region)

| Resource | Setting | Always Free limit |
|---|---|---|
| Compute | 1x VM.Standard.A1.Flex, **2 OCPU / 12 GB** | 2 OCPU / 12 GB total A1 (reduced from 4/24 in 2026) |
| Image | Canonical Ubuntu 24.04 **aarch64** (platform image) | platform images are free |
| Boot volume | **100 GB**, default performance (10 VPU) | 200 GB block storage total |
| Block volumes | none | — |
| Volume backups | **manual only, max 5**; NO backup policy (Bronze/Silver/Gold would exceed 5) | 5 backups |
| VCN | 1 VCN + 1 public subnet + Internet Gateway (VCN wizard "with Internet connectivity") | networking objects are free |
| NAT / Service Gateway | **do not create** | — |
| Public IP | ephemeral (assigned to VNIC) | included |
| Load Balancer | **none** (Traefik on the VM does TLS) | — |
| Outbound data | ~negligible | 10 TB/month |

Do **not** upgrade to Pay As You Go. On an Always Free account, the Console will
refuse anything beyond the limits instead of billing for it.

### Security List (ingress) for the public subnet
| Port | Source | Why |
|---|---|---|
| 22/tcp | **your IP /32** only | SSH (key-based) |
| 80/tcp | 0.0.0.0/0 | Let's Encrypt HTTP challenge + redirect to HTTPS |
| 443/tcp | 0.0.0.0/0 | ERPNext over HTTPS |

Delete any other ingress rule (the default wizard also adds ICMP; harmless).
MariaDB (3306) and Redis (6379) are never published, not even on the VM's host IP.

## Stack (oracle/compose.yaml)

| Service | Image (linux/arm64, digest-pinned) | Restart | Persistent volume |
|---|---|---|---|
| backend, frontend, websocket, queue-short, queue-long, scheduler, configurator | `frappe/erpnext:v15.127.0` | unless-stopped | `sites` (site config + files), `logs` |
| db | `mariadb:10.6.28` | unless-stopped | `db-data` |
| redis-cache | `redis:7.2.17-alpine` | unless-stopped | none (cache) |
| redis-queue | `redis:7.2.17-alpine` (AOF on) | unless-stopped | `redis-queue-data` |
| proxy | `traefik:v3.8.0` (Let's Encrypt) | unless-stopped | `cert-data` |

Version notes: Frappe v15 runs Python 3.11 / Node 22 inside the image; it is tested
against MariaDB 10.6–10.8 (warns above 10.8), so upstream main's MariaDB 11.8 and
Redis 8.6 (chosen for v16) are not used.

## Backups
- `erpnext-backup.timer`: daily 02:30 → `bench backup --with-files --compress`, keeps 7 days,
  copies to `/opt/erpnext/backups` (download with `scp`).
- Optional: up to 5 **manual** boot-volume backups in the OCI Console before risky changes.

## Install
1. Fill the 4 values in `oracle/cloud-init.yaml`.
2. Create the instance with it (Management → cloud-init script).
3. Install takes ~15–25 min. Progress: `sudo tail -f /var/log/erpnext-install.log`
4. Result: `sudo cat /opt/erpnext/status.txt` (must end `RESULT: ALL PASS`)
5. Admin password: `sudo cat /opt/erpnext/secrets/admin_password`

## Idle reclamation
Oracle may stop Always Free instances idle for 7 days (CPU p95, network and memory
all <20%). Data on the boot volume survives a stop; start the instance again.
