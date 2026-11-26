# ERPNext v15 on Oracle Cloud Always Free (ARM64)

Target: **$0/month**. One Ampere A1 VM running the full frappe_docker stack on linux/arm64.
Audited code commit: `35db93c312f6b3a60e12e6dd49976cbefc25d980` (cloud-init fetches exactly this commit).

## Architecture

```
Internet ──► OCI Security List (22 from your IP, 80, 443)
         ──► VM host iptables (22, 80, 443; everything else REJECT)
         ──► proxy (Traefik v3.8, Let's Encrypt, :80→:443 redirect)
                 │  docker network "erpnext" (172.28.0.0/16), no other published ports
                 ▼
             frontend (nginx :8080) ──► backend (gunicorn :8000)
                    └── /socket.io ───► websocket (node :9000)
             queue-short, queue-long (RQ workers), scheduler
                    │                         │
             db (MariaDB 10.6.28)      redis-cache (LRU, no persistence)
             volume: db-data           redis-queue (AOF on) volume: redis-queue-data
   sites volume (site_config.json, public + private files) shared by all ERPNext containers
```

## Oracle resources and cost

| Resource | Setting | Always Free allowance | Monthly cost |
|---|---|---|---|
| Compute | 1x VM.Standard.A1.Flex, 2 OCPU, 12 GB | 2 OCPU / 12 GB A1 total | $0 |
| Image | Canonical Ubuntu 24.04 (aarch64) platform image | platform images | $0 |
| Boot volume | 100 GB, default performance | 200 GB block storage total | $0 |
| Extra block volumes | none | — | $0 |
| Volume backups | manual only, at most 5, **no backup policy** | 5 | $0 |
| VCN | 1 VCN, 1 public subnet, 1 Internet Gateway, route table, security list | up to 2 VCNs | $0 |
| Public IPv4 | ephemeral, on the instance VNIC | included | $0 |
| Outbound data | small | 10 TB/month | $0 |
| Monitoring | default instance metrics | 500 M data points | $0 |
| DNS + TLS | DuckDNS subdomain + Let's Encrypt (external, free) | — | $0 |
| **Total** | | | **$0** |

**Things that WOULD cost money — do not create them:**
| Risk | Free alternative used |
|---|---|
| Creating anything outside the home region | everything in the home region |
| Boot volume backup **policy** (Bronze/Silver/Gold) keeps >5 backups | daily `bench backup` + manual OCI backups (max 5) |
| A1 above 2 OCPU / 12 GB, or any non-"Always Free-eligible" shape | exactly 2 OCPU / 12 GB |
| Higher-performance (VPU) volume settings | default |
| NAT Gateway, extra Load Balancers, FastConnect | public subnet + Traefik on the VM |
| Upgrading the account to Pay As You Go | stay on Always Free; the console refuses over-limit resources instead of billing |
| Object Storage beyond 20 GB (optional off-site copy) | not configured; use `download-backups.sh` |

## Deployment (console steps)

1. **DuckDNS**: sign in at duckdns.org, add subdomain `erpnext-demo` (or your choice), copy the token.
2. **Oracle sign-up** (signup.oraclecloud.com): choose your **home region** carefully (cannot be changed;
   Singapore / Mumbai / Hyderabad are nearest to Sri Lanka). Card verification is required; you
   are not charged unless you upgrade. Do **not** upgrade.
3. **Networking → Virtual cloud networks → Start VCN Wizard → "Create VCN with Internet Connectivity"**.
   Then edit the **public subnet's Default Security List**, ingress rules:
   - `22/tcp` source `<YOUR.PUBLIC.IP>/32` (replace the wizard's 0.0.0.0/0 rule)
   - `80/tcp` source `0.0.0.0/0`
   - `443/tcp` source `0.0.0.0/0`
   - remove any other TCP ingress rules (ICMP rules are fine)
4. **Compute → Instances → Create instance**
   - Image: Canonical Ubuntu 24.04 (choose the **aarch64** build)
   - Shape: Ampere → **VM.Standard.A1.Flex**, **2 OCPU, 12 GB**; check the "Always Free-eligible" label
   - Networking: the public subnet from step 3, "Assign a public IPv4 address" = yes
   - SSH keys: upload/paste **your public key** (password login is disabled)
   - Boot volume: "Specify a custom boot volume size" = **100 GB**; no encryption-in-transit change needed
   - Advanced options → Management → **Paste cloud-init script**: `oracle/cloud-init.yaml` with your 4 values
   - Create. If "Out of host capacity", try another availability domain or retry later.
5. Wait ~25–40 min (see timings). Then SSH in:
   ```bash
   ssh ubuntu@<public-ip>
   sudo tail -f /var/log/erpnext-install.log      # progress
   sudo cat /opt/erpnext/status.txt               # must end "RESULT: ALL PASS"
   sudo cat /opt/erpnext/secrets/admin_password   # Administrator password
   ```
6. Open `https://erpnext-demo.duckdns.org`, log in as **Administrator**, finish the setup wizard.

### Expected installation time (2 OCPU Ampere)
| Step | Time |
|---|---|
| VM provisioning + boot + cloud-init | 2–4 min |
| apt packages (Docker, iptables-persistent) | 2–4 min |
| Image pulls (~1.5–2 GB, mostly the ERPNext image) | 2–6 min |
| Stack start (MariaDB init, configurator) | 1–2 min |
| `bench new-site` + `install-app erpnext` | 10–20 min |
| First backup + Let's Encrypt + health checks | 1–5 min |
| **Total** | **~20–40 min** |

## Persistence and restart behaviour
- Named volumes live in `/var/lib/docker/volumes` on the boot volume, which survives container
  restarts, instance reboots and stop/start (including an idle-reclamation stop).
- `db-data` = MariaDB data; `sites` = site_config.json + public/private uploaded files;
  `redis-queue-data` = RQ queue (AOF); `cert-data` = Let's Encrypt account + certs.
- `redis-cache` is deliberately not persisted (it is a cache).
- Every long-running container has `restart: unless-stopped`; `docker.service` is enabled, so the
  whole stack comes back after a reboot. `configurator` is a one-shot whose output is persisted.
- The installer is a systemd unit that re-runs on each boot until `/opt/erpnext/.installed` exists;
  every step is idempotent, and an interrupted site creation is detected and recreated.

## Backup and restore

**Daily (02:30 server time, `erpnext-backup.timer`)**: `bench backup --with-files --compress` →
database dump (`.sql.gz`), public files, private files, site_config backup (includes the
**encryption key**). Each set is integrity-checked (gzip test, "Dump completed" marker, Frappe
tables present, both tar archives readable, JSON parse), checksummed (`SHA256SUMS`) and stored in
`/opt/erpnext/backups/<UTC timestamp>/` (root-only). **7-day retention.**

> **These backups are on the same boot volume as the live data.** They protect against
> mistakes, bad upgrades and data corruption — **not** against losing the disk, the VM or the
> Oracle account. Copy them off the VM regularly:

```bash
# on your own computer
./download-backups.sh ubuntu@erpnext-demo.duckdns.org ~/erpnext-backups   # pulls + re-verifies checksums
```

Optional extra (free): before risky changes, create a **manual** boot-volume backup in the console
(Block Storage → Boot Volumes → Create backup). Keep at most 5.

**Run a backup now:** `sudo erpnext-backup.sh`  ·  **Logs:** `journalctl -u erpnext-backup`

**Restore** (on the VM):
```bash
sudo ls /opt/erpnext/backups/                       # pick a set
sudo erpnext-restore.sh /opt/erpnext/backups/20261201T023012Z
```
It verifies checksums, asks you to type the site name, takes a safety backup, stops workers,
runs `bench restore … --with-public-files … --with-private-files …`, restores the backed-up
`encryption_key`, migrates and restarts. To restore a set from your PC, `scp -r` it to
`/tmp` on the VM and pass that path.

## Troubleshooting

| Symptom | Check / fix |
|---|---|
| Can't SSH | Security list 22 must match your **current** IP (/32). |
| Install stuck/failed | `sudo tail -100 /var/log/erpnext-install.log`; fix, then `sudo systemctl start erpnext-install` (safe to repeat). |
| "Out of host capacity" | Retry later / other availability domain. Do not upgrade the account. |
| Site not reachable on 80/443 | Security list 80/443 from 0.0.0.0/0; `sudo iptables -S INPUT` shows ACCEPT for 80/443 before REJECT. |
| Certificate not issued | DNS: `getent hosts erpnext-demo.duckdns.org` == VM IP; `journalctl -u duckdns`; `sudo docker compose -p erpnext --project-directory /opt/erpnext logs proxy`; then `... restart proxy`. Let's Encrypt limits: 5 failures/hour per hostname. |
| 502 / blank page | `... ps`; `... logs backend frontend`. First start after site creation can take ~1 min. |
| Realtime (socket.io) errors | `... logs websocket`; the proxy's network alias must equal SITE_NAME. |
| Background jobs not running | `sudo erpnext-healthcheck.sh` ("Workers online"); `... logs queue-short queue-long scheduler`. |
| VM stopped by Oracle (idle) | Start it in the console; everything restarts automatically; data intact. |
| Disk filling | `df -h /`; `docker system df`; container logs are rotated (5×20 MB each). |

`...` above = `sudo docker compose -p erpnext --project-directory /opt/erpnext`.

## Files
| File | Purpose |
|---|---|
| `compose.yaml` | 11 services, linux/arm64, digest-pinned, restart policies, volumes, secret |
| `install.sh` | idempotent installer (firewall, SSH hardening, Docker, secrets, DNS, images, site) |
| `cloud-init.yaml` | 4 inputs; fetches the pinned commit; starts `erpnext-install.service` |
| `traefik/dynamic.yml.template` | Traefik router → frontend (file provider, no Docker socket) |
| `backup.sh` / `restore.sh` / `download-backups.sh` | backup with verification, restore, off-VM copy |
| `healthcheck.sh` | full pass/fail report → `/opt/erpnext/status.txt` |
| `duckdns-update.sh` + `systemd/duckdns.*` | keeps DNS on the VM's IP (every 5 min) |
| `systemd/erpnext-*.service/.timer` | installer, daily backup, metadata-endpoint guard |
| `validate.sh` | offline checks incl. simulated backup run |
