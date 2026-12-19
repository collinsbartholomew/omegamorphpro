# LiveMorph backend VM deployment

Target: the Oracle Cloud VM at `148.116.75.2` (`morph.omegarevelation.com`).
Arch Linux, glibc 2.44, 1 GB RAM / 2 cores, user `ubuntu` with passwordless
sudo. **No Docker**: everything runs as system services owned by unprivileged
users, behind Caddy for TLS.

Both this machine and the VM run Arch with glibc 2.44, so a binary built here
with `cargo build --release --locked` runs on the VM unchanged. Copy it over
with `scp`; no rebuild, no container.

## Every environment variable to set

All of them go in `/etc/livemorph/backend.env`, one `KEY=VALUE` per line, no
quotes. systemd injects the file with `EnvironmentFile=`, so the binary reads
them at launch — **nothing is compiled in**. There is no `build.rs` and no
compile-time env read anywhere in `backend/src`; the only `env!()` uses left
are `CARGO_PKG_NAME` / `CARGO_PKG_VERSION` (build metadata, never config).
`Config::from_env()` runs through `envy` at startup and optionally reads the
dotenv file named by `LIVEMORPH_ENV_FILE`.

### Secrets — generate fresh, never reuse the dev values

| Key | How to set | Notes |
|-----|-----------|-------|
| `JWT_SECRET` | `openssl rand -base64 36` | ≥32 chars; production refuses shorter |
| `OTP_PEPPER` | `openssl rand -hex 16` | ≥16 chars; production refuses to boot without it |
| `ADMIN_SECRET` | `openssl rand -base64 32` | bearer token for `/admin` endpoints |
| `MONGO_PASSWORD` | `openssl rand -base64 24` | consumed once by the installer to create the DB user; delete the key afterwards |

### Values you keep from the Kaggle deploy config

| Key | Value |
|-----|-------|
| `DECART_API_KEY` | `dct_live-...` (upstream signaling; must never reach a client) |
| `SMTP_HOST` / `SMTP_PORT` / `SMTP_USERNAME` / `SMTP_PASSWORD` / `SMTP_FROM` | Brevo relay, as in `deploy_kaggle.py` |
| `PAYSTACK_SECRET_KEY` / `PAYSTACK_PUBLIC_KEY` | `rk_`/`pk_` keys |
| `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` | OAuth app (client id is public) |
| `PAYSTACK_CALLBACK_URL` | `https://morph.omegarevelation.com/api/v1/payments/callback/paystack` |
| `PAYSTACK_WEBHOOK_URL` | `https://morph.omegarevelation.com/api/v1/payments/webhook/paystack` |

### Keys the installer/maintenance path uses

| Key | Value |
|-----|-------|
| `MONGODB_URI` | `mongodb://livemorph:<MONGO_PASSWORD>@127.0.0.1:27017/livemorph?tls=true&tlsCAFile=/etc/livemorph/mongo/ca.pem&directConnection=true&authSource=admin` |

`MONGODB_DB=livemorph`, `MONGODB_DB_SECONDARY=secondary`,
`SECONDARY_PRODUCT_ID=secondary`. Production rejects a non-TLS `mongodb://`
URI, so the loopback database speaks TLS with a private CA the backend pins.

### Server knobs

| Key | Value | Why |
|-----|-------|-----|
| `RUST_ENV` | `production` | enables every fail-closed guard |
| `HOST` / `PORT` | `127.0.0.1` / `3874` | only Caddy talks to the API |
| `PUBLIC_BASE_URL` | `https://morph.omegarevelation.com` | OAuth + Paystack callbacks |
| `TRUSTED_PROXY_IPS` | `127.0.0.1` | honours Caddy's `X-Forwarded-For` |
| `RUST_LOG` | `info,livemorph_backend=info` | |
| `JWT_ACCESS_TTL_SECS` / `JWT_REFRESH_TTL_SECS` | `900` / `2592000` | |
| `OTP_LENGTH` / `OTP_TTL_SECS` | `8` / `600` | |
| `AUTH_MAX_ATTEMPTS` / `AUTH_LOCKOUT_SECS` | `500` / `60` | per-IP lockout |
| `CREDITS_PER_SECOND` | `6.0` | the shipped catalog economics require this |
| `DECART_USD_PER_SECOND` / `PLATFORM_MARGIN_RATIO` | `0.02` / `0.35` | |
| `HD_CREDIT_MULTIPLIER` / `MIN_CREDITS_TO_START` / `SIGNUP_BONUS_CREDITS` | `1.5` / `5.0` / `100` | |
| `USD_NGN_RATE` | `1600` | |
| `DECART_SIGNALING_URL` | `wss://api.decart.ai/v1/stream` | `wss://` is required in production |
| `DECART_DEFAULT_MODEL` / `DECART_ALLOWED_MODELS` | `lucy-2.6` / list incl. `lucy-latest` | whitelist is exact-match |
| `STREAM_DEFAULT_PORT` | `4789` | local OBS/virtual-cam output |
| `MAX_CONCURRENT_SESSIONS` | `1` | 1 GB RAM |
| `MAX_BODY_BYTES` | `8388608` | |
| `SEED_STARTER_CATALOG` | `true` | first boot seeds the character catalog |
| `SMTP_STARTTLS` | `true` | |
| `ALLOW_MANUAL_PAYMENTS` / `ALLOW_CREDITS_ADJUST` / `LOG_OTP_CODES` | `false` / `false` / `false` | production **refuses to boot** with these enabled |

Leave `NOWPAYMENTS_API_KEY`, `FLUTTERWAVE_*`, `ICE_SERVERS_JSON` and
`CORS_ORIGINS` unset/empty unless you are enabling them; `CORS_ORIGINS` entries
must all be `https://` in production, and an empty value denies browser
cross-origin access, which is the correct default for a desktop client.

## Runbook

### What the production gate rejects

`Config::validate()` is the authority; these are the values it refuses when
`RUST_ENV=production`:

| Setting | Rejected because |
|---|---|
| `ALLOW_MANUAL_PAYMENTS=true` | manual settlement has no on-chain proof |
| `ALLOW_CREDITS_ADJUST=true` | admin credit edits bypass the ledger |
| `LOG_OTP_CODES=true` | writes live login codes to disk |
| `PAYSTACK_CURRENCY` not `USD` | charging is USD-only |
| `NOWPAYMENTS_API_KEY` set without `NOWPAYMENTS_IPN_SECRET` | crypto IPNs cannot be verified |

A non-TLS `mongodb://` URI, an `http://` public base URL, or a `ws://`
signaling URL fails the same gate.

### 1. Build and check

```bash
cd backend
cargo build --release --locked
ENV_FILE=/etc/livemorph/backend.env bash scripts/check-config.sh release   # offline preflight
```

### 2. Transfer three files

```bash
scp target/release/livemorph-backend ubuntu@148.116.75.2:/tmp/livemorph-backend
scp deploy/install-remote.sh        ubuntu@148.116.75.2:/tmp/install-remote.sh
scp /tmp/vm-backend.env             ubuntu@148.116.75.2:/tmp/vm-backend.env
```

`/tmp/vm-backend.env` already holds every key with the production values,
the VM hostname/callbacks, and freshly generated secrets. Regenerate it with
the generator in `deploy/make-env.py` if you want different secrets.

### 3. Install

```bash
ssh ubuntu@148.116.75.2
bash /tmp/install-remote.sh /tmp/vm-backend.env /tmp/livemorph-backend
```

The installer is idempotent: re-running it rewrites config and restart-bumps
the services, reuses existing TLS material, and skips database-user creation
when the credentials already work. It performs the mongod bootstrap in two
phases (start without `authorization`, create `livemorph`, restart with
`authorization`) because MongoDB 8's localhost auth bypass does not cover
this configuration.

### 4. Verify

```bash
# public surface
python3 -c "import urllib.request;print(urllib.request.urlopen('https://morph.omegarevelation.com/api/v1/health',timeout=15).read().decode())"
env DOMAIN=148.116.75.2 BASE=https://morph.omegarevelation.com LIVEMORPH_TEST_MONGODB_URI=mongodb://127.0.0.1:27027 \
  bash backend/tests/integration_tests.sh     # against a freshly deployed VM
```

Run the post-install gate, then inspect service state:

```bash
bash deploy/verify-deploy.sh          # services, mongod TLS+auth+loopback, health, TLS issuer
systemctl status mongodb.service livemorph-backend.service caddy.service
journalctl -u livemorph-backend -f
```

## What the installer guarantees

- mongod binds `127.0.0.1:27017`, requires TLS, requires auth, and never
  exposes the database port.
- The backend runs as `livemorph` (nologin, home `/opt/livemorph-backend`),
  reads `/etc/livemorph/backend.env` owned by `root:livemorph` mode 0640, and
  can only write its own app directory (`ReadWritePaths`).
- Caddy terminates TLS for `morph.omegarevelation.com` with automatic
  Let's Encrypt and proxies to `127.0.0.1:3874`, forwarding `X-Forwarded-For`
  and `X-Forwarded-Proto` so `TRUSTED_PROXY_IPS=127.0.0.1` resolves real client IPs.
- `/api/v1/health` is the only public route; every other route is behind
  `JwtAuth`. Incoming webhooks are the public exceptions by design.

## Daily operations (env, restart, auto-apply)

Configuration lives in **one user-owned file** on the VM:

| Path | Owner | Mode | Who reads it |
|------|-------|------|--------------|
| `/home/ubuntu/.livemorph-backend.env` | `ubuntu` | `600` | systemd (`EnvironmentFile=`) and `~/.bashrc` |

The backend binary has **no configuration compiled in** — there is no `build.rs`
and no compile-time env read anywhere in `backend/src`; `Config::from_env()`
(envy) reads the process environment at launch. So changing a value is a file
edit plus a restart, never a rebuild.

```bash
nano ~/.livemorph-backend.env    # change any value; no sudo needed
livemorph-restart                # apply immediately and check health
```

`livemorph-restart` (`/usr/local/bin/livemorph-restart`) restarts the service,
polls `/api/v1/health` for up to 60 s, and prints service status plus recent
logs. It exits non-zero and dumps the journal if the backend fails to come up.

### Automatic application

`livemorph-updater.timer` runs `/opt/livemorph-backend/update-agent.sh` every
5 minutes. Each run does two independent things:

1. **Config drift** — sha256 of the env file vs the last applied hash. If it
   changed, restart the service so the new values take effect.
2. **Release updates** — poll GitHub releases with an ETag (a 304 costs one
   request). On a new tag: download, verify the `.sha256`, swap the binary,
   restart, health-gate, and roll back to the previous release automatically.

A 404 from the releases API means "no release published yet" and is treated as
a valid config-only run, not a failure.

```bash
systemctl list-timers livemorph-updater.timer     # next run
journalctl -t livemorph-update-agent -n 5         # what the agent did
```

### Publishing a release

```bash
# on this machine, after changing backend/ code:
cd backend && bash scripts/endpoint_smoke.sh && bash tests/check-config.sh release
cargo build --release --locked
bash scripts/publish-release.sh        # tags, builds the tarball, uploads to GitHub
```

## Rolling updates

Copy a new binary over and restart:

```bash
scp target/release/livemorph-backend ubuntu@148.116.75.2:/tmp/livemorph-backend
ssh ubuntu@148.116.75.2 \
  'sudo install -o root -g livemorph -m 0750 /tmp/livemorph-backend /opt/livemorph-backend/current/livemorph-backend && sudo systemctl restart livemorph-backend'
```

If a release is bad, the previous binary is not kept — snapshot it first:
`sudo cp /opt/livemorph-backend/current/livemorph-backend{,.prev}`.

Backups are `mongodump` from the VM; the database is the only state.
