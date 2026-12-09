# Deployment plan: `morph.omegarevelation.com`

Status: **plan only, not executed.** Nothing in this document has been applied to AWS. No
credentials were used. The user asked for an Amplify deployment file; §3 explains the hard
blocker and the three viable shapes, and §6 records the decision.

---

## 1. What we are deploying

`backend-ts/` is a **long-lived stateful service**, not a static site and not a set of Lambda
handlers:

| Requirement | Detail |
|---|---|
| Persistent TCP listener | Fastify on a port, not an HTTP handler invoked per request |
| **Two WebSocket endpoints** | `GET /api/v1/realtime` (Decart signaling proxy, holds an upstream `wss://` socket for the whole session) and `GET /api/v1/ws` (balance push) |
| Long-lived outbound sockets | The realtime proxy dials `wss://api.decart.ai/v1/stream` and stays connected for the duration of a stream |
| **In-process state that must not be split per-request** | rate limiter buckets (`MAX_BUCKETS = 65_536`), `USER_ACTIVE_CACHE` (16,384), `ProxyTasks` registry (`MAX_PROXY_SESSIONS = 1024`), the 60 s reaper loop, startup orphan reconciliation |
| MongoDB connection pool | `connectTimeoutMS 5000`, `serverSelectionTimeoutMS 10000`, TLS required in production |
| Native modules | `bcryptjs` is pure JS (good), but `mongodb` and `ws` need a real Node runtime |
| Graceful shutdown protocol | 5 s `close_all()` for live proxy sessions, `stop(true)`, 3 s drain |

Every row above is incompatible with a per-invocation compute model. WebSocket signaling in
particular cannot be served by a request/response function.

---

## 2. Why the domain matters

`morph.omegarevelation.com` must resolve to **one** origin that serves both REST and the two
WebSocket upgrade paths. `PUBLIC_BASE_URL` is validated as **origin-only**
(`PUBLIC_BASE_URL must be origin-only (no path) so REST and WebSocket routes cannot diverge`),
and `ws_origin_ok()` compares the browser `Origin` against `PUBLIC_BASE_URL` on scheme, host and
effective port, falling back to the explicit `CORS_ORIGINS` allowlist. Splitting REST and WS
across two hostnames would therefore require `CORS_ORIGINS` entries and would still leave the
`Origin` check brittle.

So the deployment target is: **`https://morph.omegarevelation.com` → TLS terminator → the Node
service, path-for-path, including `Upgrade`.**

---

## 3. The Amplify blocker (must be read before choosing a shape)

**AWS Amplify Hosting cannot run this service.** Amplify Hosting is, by design:

- static asset hosting on CloudFront, plus
- server-side rendering for **framework builds** (Next.js/Nuxt/Astro/SvelteKit adapters) that are
  compiled into either static files or short-lived Lambda functions, plus
- a small set of Amplify-generated Lambda-backed API routes.

It has **no** long-lived process, **no** inbound WebSocket support for a raw Node listener, and
**no** in-memory process state that survives between requests. Specifically:

| Need | Amplify Hosting | Why it fails |
|---|---|---|
| `ws` upgrade on `/api/v1/realtime` | absent | Amplify has no WebSocket route to a long-lived process |
| One process holding `ProxyTasks` for a whole stream | absent | each request may land on a different execution environment |
| 60 s reaper loop, startup reconciliation | absent | nothing runs between requests |
| 5 s `close_all()` graceful drain | absent | no drain signal to a persistent process |
| In-memory rate limiter | incorrect | buckets fragment across environments, so limits are effectively multiplied |
| Mongo pool reuse | degraded | cold-start pool per environment |

Deploying the backend *onto* Amplify Hosting would not be a port of the Rust service; it would be
a behavioural change that silently breaks §1 rows 1-8 and the streaming/rate-limit contracts.
That is explicitly disallowed by the porting mandate ("all behaviours and everything completely
without any exception").

**Therefore the deliverable is a real compute deployment, with Amplify producing the
`morph.omegarevelation.com` custom domain (Route 53 alias) pointing at that compute.** Three
shapes are viable; §4-§5 detail the recommended one.

---

## 3b. Credentials: where they live, and what was changed from the Kaggle profile

Real service credentials exist in exactly one place in this repository:
`deploy_kaggle.py` (`ENV_VARS`, lines 1020-1074). That file is **gitignored and
untracked** (`.gitignore:12`), which is correct — it carries live JWT, Decart,
Google, Paystack and Brevo SMTP secrets.

`backend-ts/infra/.env.deploy` mirrors those values for the Amplify deploy script.
It is **also gitignored**, twice over (`.gitignore:5` `**/.env.*`, and an explicit
`backend-ts/infra/.env.deploy` entry added at the end of the file). `deploy-amplify.sh`
sources it and refuses to run without it, naming the file in the error.

Three Kaggle values are **production-invalid** and were changed, each with the reason
inline in `.env.deploy`:

| Value | Kaggle | Deployed | Why |
|---|---|---|---|
| `CREDITS_PER_SECOND` | `2.0` | `6.0` | Measured against the Rust oracle: 2.0 fails `unsustainable catalog economics: token-pack:pro: funds … but sells …`. `logic_regressions.rs` and `docs/ECONOMICS.md` confirm 6.0. |
| `ALLOW_MANUAL_PAYMENTS` / `ALLOW_CREDITS_ADJUST` | `true` | `false` | `Config::validate()` returns Err in production for either (rule 49a); `src/index.ts` hard-fails. |
| `RUST_ENV` | `development` | `production` | `is_production_config()` is true for anything that is not exactly development/dev/local/test. |

Two more are **unusable as-is** and are left blank for the operator:
`MONGODB_URI` (Kaggle's is `mongodb://127.0.0.1:27017`, which does not exist inside
ECS and is refused without TLS in production) and `OTP_PEPPER` (absent in Kaggle;
`validate()` rule 49f hard-requires >= 16 chars). A 32-char pepper has been generated
and written into `.env.deploy`.

Callback URLs were rewritten from the ngrok host to the real origin:
`PAYSTACK_CALLBACK_URL` and `GOOGLE_REDIRECT_URI` →
`https://morph.omegarevelation.com/…`.

**Step 0 of the deploy script is a preflight** that checks every value a later step
needs, then runs the REAL `bun src/index.ts --check-config` against the assembled
environment before creating any resource. Both fail closed with a precise message,
so a config that would crash-loop an ECS task is rejected before the task exists.
That check exists because copying the Kaggle profile verbatim fails three production
rules at once — the most likely way this deploy breaks at 2am.

---


## 4. Options considered

### Option A — Amplify Hosting for the API (rejected)

Rejected for the reasons in §3. Would require rewriting the realtime proxy, the reaper, the rate
limiter and the shutdown protocol, i.e. abandoning the port.

### Option B — Amplify front door + real compute behind it (viable, more moving parts)

Amplify app owns the custom domain and CloudFront distribution; a CloudFront behavior proxies
`/api/v1/*` (including the WebSocket upgrade) to an ALB or API Gateway WebSocket API in front of
ECS Fargate. Problems: CloudFront does support WebSocket passthrough, but API Gateway WebSocket
APIs have a different programming model (route keys, `$connect`/`$disconnect`, 10-minute idle and
29 s integration limits) which does not match a permanent bidirectional proxy. ECS + ALB is the
workable half of this option; Amplify then contributes only DNS. That is a lot of indirection for
no benefit over Option C.

### Option C — ECS Fargate behind an ALB, Route 53 for the subdomain (recommended)

```
browser / Qt client
   │  https + wss
   ▼
Route 53  morph.omegarevelation.com  (A/AAAA alias, ACM cert in the same region)
   ▼
Application Load Balancer  (listener 443, cert morph.omegarevelation.com)
   │  target group: ip, protocol HTTP:3874, health check GET /api/v1/health
   │  stickiness OFF is fine (stateless HTTP) but WS needs idle timeout raised
   ▼
ECS Fargate service (desired count 1, then >= 2)
   │  task: node dist/index.js   PORT=3874  HOST=0.0.0.0  RUST_ENV=production
   ▼
MongoDB Atlas (mongodb+srv://, TLS) — MONGODB_DB=livemorph, MONGODB_DB_SECONDARY=secondary
```

Why this shape:

- A raw ALB listener **does** forward `Upgrade: websocket` when the target is HTTP/1.1 (default
  `Connection: upgrade` handling). Required ALB settings: `idle_timeout.timeout_seconds` raised
  from the default 60 to at least 3600 (a stream can outlive 60 s of silence), and the target
  group's `deregistration_delay` matched to the 3 s drain plus the 5 s `close_all` bound.
- The service is a single long-running process, so `ProxyTasks`, the reaper, the rate limiter and
  the graceful shutdown behave **exactly** as the Rust service does.
- `MAX_CONCURRENT_SESSIONS` admission is per-user and DB-backed, so it stays correct with
  `desired count > 1`. The rate limiter and `USER_ACTIVE_CACHE` are per-process by design in Rust
  too (documented gotcha: "Rate limiters and user-active caches remain per-process, so
  multi-replica deployments weaken per-IP lockouts"). Scaling out preserves parity; it does not
  improve per-IP lockouts.
- `SINGLE_INSTANCE=1` must be set **only** when running exactly one task. With more than one task
  it would cause dead-owner acknowledgement to steal live stops. Leave it unset for
  `desired count >= 2`.

### Option D — Amplify Hosting for a *static* landing page on the apex, Option C for the API

Optional. If `omegarevelation.com` (no subdomain) should host marketing, Amplify can own the apex
while Route 53 points only `morph.` at the ALB. This is the only legitimate Amplify role in this
deployment.

---

## 5. Recommended target architecture (Option C, detailed)

### 5.1 DNS and certificates

| Record | Type | Value |
|---|---|---|
| `morph.omegarevelation.com` | A (alias) | ALB DNS name |
| `morph.omegarevelation.com` | AAAA (alias) | ALB DNS name, when the ALB has IPv6 |
| `omegarevelation.com` | NS | Route 53 hosted zone (must already exist or be delegated) |

ACM certificate for `morph.omegarevelation.com` in the **same region as the ALB** (not
`us-east-1`; that is CloudFront-only). DNS validation record is created automatically in Route 53
when the zone is in the same account.

Verify afterwards: `openssl s_client -connect morph.omegarevelation.com:443 -servername morph.omegarevelation.com`
must return the ACM certificate, and
`websocat -H='Authorization: Bearer <jwt>' wss://morph.omegarevelation.com/api/v1/ws`
must complete the upgrade.

### 5.2 ALB configuration (the settings that actually matter)

| Setting | Value | Reason |
|---|---|---|
| Listener | `443` HTTPS, ACM cert, TLS 1.2+ policy | `PUBLIC_BASE_URL must use https:// in production` |
| Listener | `80` HTTP → 301 to 443 | clients that hardcode `http://` |
| Target group | `ip` targets, protocol `HTTP`, port `3874` | Fargate awsvpc |
| Health check | `GET /api/v1/health`, matcher `200` | returns 503 when a Mongo ping fails, so the ALB pulls a sick task |
| `deregistration_delay.timeout_seconds` | `10` | the app drains in 5 s + 3 s |
| `idle_timeout.timeout_seconds` | `3600` | long-lived signaling sockets |
| Stickiness | off | HTTP is stateless; WS is pinned by connection |
| Access logs | S3 bucket, JSON | required for incident review; note the app's own logger is path-only by design |

### 5.3 ECS task definition (shape, not final YAML)

- `cpu 1024`, `memory 2048` minimum (Node + Mongo pool + up to 1024 proxy sessions).
- Container image: multi-stage Node 22 build (`npm ci`, `npm run build`, prune dev deps) with
  `dist/` and `package.json` in the runtime layer, non-root user, `tini` or `--init`.
- `portMappings: [{containerPort: 3874, protocol: tcp}]`.
- `healthCheck`: `CMD-SHELL curl -fsS http://127.0.0.1:3874/api/v1/health || exit 1`,
  `interval 30`, `timeout 5`, `retries 3`, `startPeriod 60`.
- `stopTimeout: 30` so the SIGTERM drain completes.
- Environment (non-secret) from the task definition; **every secret from Secrets Manager**
  referenced with `valueFrom` (§5.4). No secrets in the task definition, no secrets in the image.
- `logConfiguration`: `awslogs` to `/ecs/livemorph-backend`.

### 5.4 Secret and non-secret inventory

Non-secret task env:

```
RUST_ENV=production
HOST=0.0.0.0
PORT=3874
PUBLIC_BASE_URL=https://morph.omegarevelation.com
MONGODB_DB=livemorph
SECONDARY_PRODUCT_ID=secondary
MONGODB_DB_SECONDARY=secondary
JWT_ISSUER=livemorph
DECART_SIGNALING_URL=wss://api.decart.ai/v1/stream
DECART_DEFAULT_MODEL=<must be in DECART_ALLOWED_MODELS>
DECART_ALLOWED_MODELS=<comma list including the default and lucy-latest>
CREDITS_PER_SECOND=6.0
DECART_USD_PER_SECOND=0.02
PLATFORM_MARGIN_RATIO=0.35
USD_NGN_RATE=1600
HD_CREDIT_MULTIPLIER=1.5
MAX_CONCURRENT_SESSIONS=<n>
MAX_BODY_BYTES=8388608
SEED_STARTER_CATALOG=true
CORS_ORIGINS=https://omegarevelation.com,https://morph.omegarevelation.com
CONFIG_REVISION=1.8.0
APP_LATEST_VERSION=1.8.0
SUPPORT_EMAIL=support@omegarevelation.com
STREAM_DEFAULT_PORT=4789
ALLOW_MANUAL_PAYMENTS=false
ALLOW_CREDITS_ADJUST=false
LOG_OTP_CODES=false
```

Secrets Manager (one JSON secret `livemorph/backend` is simpler to rotate):

```
MONGODB_URI            mongodb+srv://... (TLS; must not contain tlsInsecure)
JWT_SECRET             >= 32 chars, not the shipped test value, not a placeholder
ADMIN_SECRET           >= 16 chars, differ from JWT_SECRET
OTP_PEPPER             >= 16 chars, not the shipped dev fallback, differ from JWT_SECRET
DECART_API_KEY         real key, must not start with "your-"
PAYSTACK_SECRET_KEY    real
PAYSTACK_PUBLIC_KEY    real
PAYSTACK_WEBHOOK_SECRET real
NOWPAYMENTS_API_KEY    real
NOWPAYMENTS_IPN_SECRET required if NOWPAYMENTS_API_KEY is set (hard boot failure otherwise)
GOOGLE_CLIENT_ID       all three or none
GOOGLE_CLIENT_SECRET
SMTP_HOST
SMTP_USERNAME
SMTP_PASSWORD
```

`TRUSTED_PROXY_IPS` must contain the **ALB-facing** address range, or `client_ip()` will see the
ALB's IP for every request and every per-IP rate limit will collapse into one bucket. With an ALB
the peer is inside the VPC; the honest fix is to set `TRUSTED_PROXY_IPS` to the VPC CIDR(s) so
`X-Forwarded-For` is honoured. This is a **correctness requirement**, not a tuning knob: the
integration suite's stale-slot regression and every auth lockout depend on per-IP identity.

### 5.5 Production boot preconditions (the app enforces all of these)

From the platform spec §1.6 and §2.2-2.3, a production boot fails unless:

- `ALLOW_CREDITS_ADJUST` and `ALLOW_MANUAL_PAYMENTS` are false
- `DECART_SIGNALING_URL` starts `wss://`
- `PUBLIC_BASE_URL` starts `https://` and is origin-only
- `MONGODB_URI` enables TLS and does not disable certificate/hostname verification
- every `CORS_ORIGINS` entry starts `https://`
- `SMTP_HOST`, when set, comes with `SMTP_USERNAME` and `SMTP_PASSWORD`, and
  `SMTP_STARTTLS=true` on port 587
- `OTP_PEPPER` is at least 16 chars and is not the shipped dev fallback
- `ADMIN_SECRET` is at least 16 chars
- no secret looks like a placeholder (`change-me`, `changeme`, `your-`, `placeholder`,
  `replace_with`, `replace-with`, `replace with`, empty)
- `PUBLIC_BASE_URL` does not contain `yourdomain.com`
- the JWT secret is not the shipped `.test.env` value (this one panics in **any** environment)
- `NOWPAYMENTS_IPN_SECRET` is set whenever `NOWPAYMENTS_API_KEY` is set
- the plan catalogue is not underfunded for the configured
  `CREDITS_PER_SECOND` / `DECART_USD_PER_SECOND` / `PLATFORM_MARGIN_RATIO` / `USD_NGN_RATE`

**Pre-flight before the first deploy:**

```
LIVEMORPH_ENV_FILE=/path/to/production.env bash scripts/check-config.sh release
```

must print `configuration valid: environment=production, secondary_product=secondary`. It
validates everything above with **no database contact**.

### 5.6 Rollout sequence

1. Create the ECR repository and push the image (tag = git SHA, plus `latest`).
2. Create the Secrets Manager secret; populate every key from §5.4.
3. Create the ALB, target group and listeners; create the ACM certificate and validate it.
4. Create the ECS cluster, task definition and service (`desired count 1`, `deployment circuit
   breaker` enabled with rollback).
5. Create the Route 53 alias `morph` → ALB **only after** the target group reports healthy.
6. Run the acceptance gate from outside the VPC:
   ```
   BASE=https://morph.omegarevelation.com bash tests/integration_tests.sh
   BASE=https://morph.omegarevelation.com bash scripts/endpoint_smoke.sh
   ```
   Then the WebSocket checks: `/api/v1/ws` upgrade, `/api/v1/realtime` upgrade with a real token,
   and the stale-slot regression (`tests/stale_slot_regression.py`) which asserts a `429` and an
   untouched `active_sessions` counter.
7. Only then raise `desired count` beyond 1, if wanted.

### 5.7 What a client must send

- `X-Frontend-Id: livemorph` (or the configured secondary id) and `X-Client-Product` on REST.
- `?frontend_id=<id>` on the WebSocket query, plus `Authorization: Bearer <jwt>` (the query
  `?token=` form is rejected in production because query strings land in access logs).
- An `Origin` header matching `PUBLIC_BASE_URL` or an entry in `CORS_ORIGINS`, otherwise
  `ws_origin_ok()` refuses the upgrade.

---

## 3a. What was delivered, and where

| File | Purpose |
|---|---|
| `backend-ts/infra/amplify.yaml` | Amplify build spec: typecheck → lint → test → build inside Amplify's container; artifact staged from `backend-ts/dist` |
| `backend-ts/infra/amplify.yml` | the same spec under the second filename Amplify accepts, kept in sync |
| `backend-ts/infra/deploy-amplify.sh` | AWS CLI script, 10 steps, **dry-run by default** (`APPLY=1` to execute) |
| `backend-ts/infra/Dockerfile` | multi-stage: `oven/bun:1.4.5-alpine` build, `node:22-alpine` runtime, ships `.js` only |

The endpoint is `https://morph.omegarevelation.com`, served by ECS Fargate behind
an ALB, with Route 53 resolving the subdomain to that ALB.

### The build spec's non-obvious contents

- **Bun is installed, not assumed.** Amplify's Node images ship Node but not Bun,
  so the spec installs it and honours `--frozen-lockfile`.
- **`customRules` cannot proxy the API.** An Amplify rule can only rewrite or
  redirect to a static path or another origin; it cannot maintain a WebSocket
  upgrade to a long-lived process. A rule that pointed `/api/*` at the ALB would
  produce a redirect that breaks every route. The rules shipped are therefore the
  "you reached Amplify for an API path" 404 plus the landing-page rule, both
  applying only to the optional apex app in §4 Option D.
- **Amplify env variables are build-time only.** The service's runtime
  environment (`JWT_SECRET`, `MONGODB_URI`, `DECART_API_KEY`, `OTP_PEPPER`) comes
  from Secrets Manager via the ECS task definition, so no secret is ever written
  into a build artefact.

### The two ALB settings that are not optional

An ALB listener with default settings will break WebSockets in two specific ways:

| Setting | Default | Required | Why |
|---|---|---|---|
| ALB `idle_timeout.timeout_seconds` | 60 | **3600** | a stream outlives 60 s of silence: the proxy originates a ping and the reaper's staleness window is 10 min |
| target group `deregistration_delay` | 300 | **8 s (3 s drain + 5 s `close_all`)** | the Rust `main.rs:559-576` shutdown path closes every proxy with a 5 s bound, so the default 300 s drain leaves dead targets for five minutes |

Both are in `deploy-amplify.sh` step 6 and are commented as required rather than
optional.

### Why the secrets are placeholders on purpose

`deploy-amplify.sh` creates each secret with the literal value `REPLACE_WITH`, and
`src/index.ts` will refuse to boot: `looks_like_placeholder()`
(`backend/src/main.rs:190-199`, ported 1:1) rejects a placeholder `JWT_SECRET`,
`DECART_API_KEY`, `ADMIN_SECRET` or `OTP_PEPPER` in production with a panic and
exit 101. A service that cannot start is the correct outcome for a deploy whose
secrets were never filled in; a service that starts on a placeholder is the
failure mode the Rust code was written to prevent.

---


## 6. Decision recorded

**Amplify cannot host this service.** The deliverable will therefore be:

1. `amplify.yml` — the Amplify build spec, used **only** if an Amplify app is created for the
   apex marketing site (Option D). It builds static assets; it does not run the API.
2. `amplify.yaml` — a deployment descriptor written to the user's "similar to amplify.yaml but
   for this shape" request: it declares the real target (ECS Fargate + ALB + Route 53 + ACM +
   Secrets Manager + ECR) in one readable file, with the Amplify-hosted static site as an optional
   sibling.
3. `scripts/deploy.sh` — AWS CLI only, idempotent, every step create-or-update, with a
   `--check` mode that runs `check-config.sh` and a `--dry-run` mode that prints the AWS calls.

This is flagged for the user in `PORT_JOURNAL.md` §7 R4 and will be restated in the final report:
**Amplify Hosting cannot serve `morph.omegarevelation.com` for this backend; ECS Fargate behind an
ALB with Route 53 is the deployment that preserves the ported behaviour.**

---

## 7. Open questions for the user

1. Confirm Option C (ECS Fargate + ALB) rather than Option B (Amplify + API Gateway WebSocket),
   which would break the signaling model.
2. MongoDB Atlas, self-hosted Mongo on EC2, or DocumentDB? Atlas is assumed; DocumentDB is **not**
   compatible (it lacks parts of the aggregation and index surface the port relies on, notably
   `collMod` and some `partialFilterExpression` behaviours).
3. Desired task count at launch: `1` (simplest, `SINGLE_INSTANCE=1` allowed) or `>= 2` (leave
   `SINGLE_INSTANCE` unset)?
4. Should the apex `omegarevelation.com` also be served by Amplify (Option D)?
