# Deployment plan — LiveMorph backend on Oracle Cloud, serving `morph.omegarevelation.com`

Execution record: 2026-12-12. AWS Route 53 owns `omegarevelation.com` (hosted zone
`Z0721579SR7QJAK4YIS`), the Oracle VM is the compute target, and Oracle Cloud DNS
(OCI zone `morph.omegarevelation.com`) serves the delegated subdomain.

## 1. What was completed already

| Step | State | Evidence |
|---|---|---|
| OCI public DNS zone `morph.omegarevelation.com` | Created | nameservers `ns1.p201.dns.oraclecloud.net` … `ns4.p201.dns.oraclecloud.net`, zone type PRIMARY |
| OCI zone records | Created | `A morph.omegarevelation.com → 148.116.75.2` (TTL 300), `TXT "livemorph-platform-production"` |
| Route 53 delegation | Applied, INSYNC | `NS morph.omegarevelation.com → ns1..ns4.p201.dns.oraclecloud.net.` (TTL 300) |
| Public resolution | Verified | `8.8.8.8`/`1.1.1.1`: `NS` → Oracle nameservers; `A` → `148.116.75.2` |
| VM firewall (OCI security list `arch-ssh-restricted`) | Updated | ingress TCP 80 + 443 from `0.0.0.0/0` added; **22 stays restricted to `89.47.234.148/32`; 27017 is NOT opened** |
| Oracle VM target | Identified | display-name `Arch Linux`, shape `VM.Standard.E2.1.Micro`, private `10.42.1.59`, public `148.116.75.2`, state RUNNING |

No public host already answers on the VM (nothing is deployed on 80/443 yet).

## 2. Runbook — VM side (run as root on the VM)

The VM display name is `Arch Linux`. All steps assume the repo is at
`/opt/livemorph` on the VM (adjust as needed) and that you cloned `master` with
the pinned LiveKit SDK for the client builds (backend-only deployment does not
need Qt/GStreamer).

### 2.1 Host prerequisites

```bash
# host firewall: allow 80/443 locally too (the OCI security list is only the
# first gate; Arch uses iptables/nftables)
sudo iptables -I INPUT -p tcp --dport 80  -j ACCEPT
sudo iptables -I INPUT -p tcp --dport 443 -j ACCEPT
sudo netfilter-persistent save          # or: iptables-save > /etc/iptables/iptables.rules

sudo pacman -S --needed docker docker-compose caddy   # or nginx + certbot instead of caddy
sudo systemctl enable --now docker caddy
sysctl -w net.core.somaxconn=1024                       # concurrent WS headroom
```

### 2.2 Backend environment (`/opt/livemorph/backend/.env.production`)

Copy `backend/.env.production.template` and set at least:

```ini
RUST_ENV=production
HOST=127.0.0.1                 # never expose the Rust port directly
PORT=3874
PUBLIC_BASE_URL=https://morph.omegarevelation.com
DECART_SIGNALING_URL=wss://api.decart.ai/v1/stream
JWT_SECRET=<64 hex chars>      # openssl rand -hex 32
OTP_PEPPER=<>=16 chars>        # openssl rand -hex 16   (bare env var, NOT in Config)
ADMIN_SECRET=<>=16 chars>      # openssl rand -hex 16
TRUSTED_PROXY_IPS=127.0.0.1,::1   # REQUIRED: Caddy/nginx on the same host. Absent
                                  # this, every client shares the proxy's rate-limit
                                  # bucket (mass OTP/login lockout) and logs lose the
                                  # real client IP.
MONGODB_URI=mongodb+srv://<user>:<pass>@<atlas-or-tls-mongo>/?retryWrites=true&w=majority
CORS_ORIGINS=                  # empty = desktop-only deny-all (Qt clients are not browsers)
# SMTP_* when OTP email is enabled; payment keys as applicable.
```

Notes from the code audit that matter here:

- `Config::validate()` **fails closed** in production: it rejects non-wss
  signaling, non-https base URL, non-TLS Mongo, missing/short secrets, wildcard
  CORS, and any manual-payments flag.
- `OTP_PEPPER` is read as a bare env var, not a Config field — it must be present
  in the systemd environment or the env file the process actually receives.
- Access logs use `%U` (path only) deliberately so WS `?token=` never lands in
  logs; with `TRUSTED_PROXY_IPS` set, `%a`/rate limits see the real client IP.

### 2.3 Run options

**Docker (shipped path).** From the repo root:

```bash
LIVEMORPH_BACKEND_ENV_FILE=/opt/livemorph/backend/.env.production \
docker compose up -d --build
docker compose logs -tail=50 api
curl -fsS http://127.0.0.1:3874/api/v1/health
```

The bundled compose binds `127.0.0.1` by default, which is what we want behind
Caddy. (`docker-compose.yml` defaults `RUST_ENV=development` for the local stack —
the file above forces production via the env file.)

**systemd (single-instance alternative).** Build once and run it under a unit with
`LimitNOFILE=65536` (needed for concurrent WS; the evidence gate uses the same):

```bash
cd /opt/livemorph/backend && cargo build --release   # Rust 1.88 pinned in rust-toolchain.toml
sudo systemctl edit --force --full livemorph-backend.service
# [Unit] Description=LiveMorph backend  After=network.target
# [Service] EnvironmentFile=/opt/livemorph/backend/.env.production
#          WorkingDirectory=/opt/livemorph/backend
#          ExecStart=/opt/livemorph/backend/target/release/livemorph-backend
#          Restart=always  LimitNOFILE=65536  User=livemorph
# [Install] WantedBy=multi-user.target
sudo systemctl enable --now livemorph-backend
```

### 2.4 TLS termination (Caddy)

`/etc/caddy/Caddyfile`:

```caddy
morph.omegarevelation.com {
    encode zstd gzip
    reverse_proxy 127.0.0.1:3874
}
```

Caddy auto-obtains the Let's Encrypt certificate (port 80 must answer the HTTP-01
challenge, already opened in the security list) and handles WebSocket upgrades
automatically — `/api/v1/realtime`, `/api/v1/realtime/v1/stream` and
`/api/v1/ws` need HTTP/1.1 `Upgrade` forwarding, which `reverse_proxy` does by
default. Then:

```bash
sudo systemctl reload caddy
curl -fsS https://morph.omegarevelation.com/api/v1/health
journalctl -u caddy -n 30 --no-pager
```

nginx alternative: standard 443 server block with
`proxy_set_header Upgrade $http_upgrade; proxy_set_header Connection "upgrade";`
and `proxy_http_version 1.1`, certs from certbot.

### 2.5 Desktop clients

Both apps already point at this origin in CI (`.github/workflows/release.yml:171,173`
bake `LIVEMORPH_API_URL` / `OMEGAMORPH_API_URL=https://morph.omegarevelation.com`).
A manual build picks it up from `.env`, and the shipped clients additionally accept
`LIVEMORPH_API_URL`/Settings at runtime. Client-side hard requirements satisfied by
this shape:

- same-origin REST + WS (Caddy single origin) — the client rejects a session
  otherwise;
- `https` only (non-loopback `http` is upgraded client-side, `ws://` refused);
- update/download artifacts served from the API origin itself (allowlist).

### 2.6 Verification

```bash
# public health (through TLS)
curl -fsS https://morph.omegarevelation.com/api/v1/health | jq
# WSS upgrade smoke (expect 101/426, not 404)
websocat -H "Authorization: Bearer <jwt>" wss://morph.omegarevelation.com/api/v1/ws   # or: wscat
# endpoint smoke against the public base
BASE=https://morph.omegarevelation.com backend/scripts/endpoint_smoke.sh
# optional full live suite (mutates the database — do not run against production data)
BASE=https://morph.omegarevelation.com backend/tests/integration_tests.sh
```

## 3. Sizing and operational cautions

1. **The VM is `VM.Standard.E2.1.Micro` (1 OCPU, 1 GB RAM).** Rust backend +
   local mongod + Caddy on 1 GB is tight; WiredTiger wants ~512 MB cache alone.
   Recommended: MongoDB Atlas free tier (M0) via `MONGODB_URI=mongodb+srv://…`
   (the srv form satisfies the production TLS requirement), or upgrade the shape.
   If Mongo must stay local, cap it: `/etc/mongodb.conf` with
   `storage.wiredTiger.engineConfig.journalCompressor: none`,
   `cacheSizeGB: 0.25`, and add swap.
2. **Single replica.** The in-memory rate limiter and user-active cache are
   per-process; keep exactly one API instance (or introduce Redis before scaling).
3. **`SINGLE_INSTANCE=1`** only when exactly one API process uses the database.
4. **Backup** `users`, `credit_ledger`, `payment_orders` (Atlas M0 has no
   continuous backups; mongodump to object storage on a timer).
5. **Do not open 27017** publicly; if Mongo stays on the VM, bind it to
   `127.0.0.1` and rely on the loopback.
6. **DNS**: TTLs are 300s, so any future IP change propagates within minutes.
7. **SMTP/payments/Google** credentials are still needed for the full surface;
   health and Realtime work without them.
---

## 8. Automatic backend updates (tiny agent, for the 1 GB VM)

Flow: build the backend on this machine in the VM's architecture, publish a
GitHub release, and the VM pulls it automatically within ~15 minutes.

**On this machine (publish):**

```bash
backend/scripts/publish-release.sh                     # tag from Cargo.toml version
backend/scripts/publish-release.sh --tag v1.8.1 --note "hotfix: ..."
```

It cargo-builds the release binary, asserts x86-64, ships
`livemorph-backend-x86_64.tar.gz` + `.sha256` to
`collinsbartholomew/omegamorphpro` releases via `gh`, and prints the tag the VM
will pick up. Build on a host whose glibc is <= the VM's (both Arch rolling); for
maximum portability build in Debian with the shipped Dockerfile and pass
`--binary`.

**On the VM (install once):**

```bash
sudo install -Dm755 backend/deploy/update-agent.sh /opt/livemorph-backend/update-agent.sh
sudo install -Dm644 backend/deploy/livemorph-updater.service /etc/systemd/system/
sudo install -Dm644 backend/deploy/livemorph-updater.timer   /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now livemorph-updater.timer
```

**Why it fits 1 GB RAM:** the agent is POSIX sh + `curl` + `sha256sum` — a few
MB of RSS, no jq/python/daemon. The timer polls GitHub with an ETag revalidate
(`304` when nothing changed, one tiny request), the systemd unit caps the unit at
`MemoryMax=64M` and runs at `Nice=10`/`IOSchedulingClass=idle` so it never
competes with the backend. Releases are kept in
`/opt/livemorph-backend/releases/<tag>/` behind a `current` symlink; the service
restarts against the symlinked binary, health-gates `/api/v1/health`, rolls back
to the previous release on restart or health failure, and keeps only the last 3.
Verify with: `systemctl list-timers livemorph-updater.timer` and
`logger -t livemorph-update-agent` output; force a run with
`systemctl start livemorph-updater.service`.
