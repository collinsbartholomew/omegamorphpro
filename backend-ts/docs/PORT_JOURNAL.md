# LiveMorph Backend: Rust → TypeScript Port Journal

> **Status:** IN PROGRESS
> **Started:** 2026-12-08
> **Source of truth (immutable):** `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/` (Rust, 22,832 lines, 57 files)
> **Target:** `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend-ts/` (TypeScript, zero warnings, zero errors)
> **Deployment target:** `morph.omegarevelation.com` via AWS Amplify + AWS CLI

This document is the **authoritative running record** of the port. It is updated at every
step so that no knowledge lives only in a conversation buffer. If a future engineer (human
or agent) needs to know *why* something is the way it is, the answer is here.

---

## 0. Request interpretation (read this first)

The original request says, verbatim:

> "i want you to port the backend to rust 100%, all behaviours and everything completely
> without any excepton using typescript, no ignoring and type issue and there must be no
> warnings or errors."

The two halves of that sentence contradict each other ("port to rust" vs "using
typescript"). The resolution used for this project:

- The backend is **already Rust** (`backend/`, actix-web 4, v1.8.0, 22,832 lines).
- Therefore the only meaningful port is **Rust → TypeScript**.
- "100%", "all behaviours", "no exception", "no ignoring", "no type issue", "no warnings or
  errors" are read as hard acceptance criteria, not aspiration.

**Acceptance criteria derived from the request:**

| # | Criterion | Verification method |
|---|-----------|---------------------|
| A1 | 100% of Rust behaviour reproduced | Line-by-line diff review of every TS module against its Rust counterpart + black-box parity tests against the running Rust service |
| A2 | No TypeScript `any`, no `@ts-ignore`, no `@ts-expect-error`, no `as unknown as` escape hatch | ESLint `no-explicit-any` / `no-unsafe-*` at `error`; grep gate for suppression comments |
| A3 | Zero compiler warnings | `tsc --noEmit` with the full strict flag set, `--max-warnings 0` |
| A4 | Zero lint warnings | `eslint . --max-warnings 0` |
| A5 | All behaviours, including races and invariants | Every Rust `#[test]` ported; integration shell suite ported; parity oracle diffing |
| A6 | Deployment manifest that actually deploys | `amplify.yaml` + `amplify.yml` + `scripts/deploy-amplify.sh`, validated with `aws cloudformation validate-template` |
| A7 | Custom domain `morph.omegarevelation.com` | Amplify domain association + Route 53 alias, documented |
| A8 | Nothing missing, arranged and cleaned up perfectly | Final tree audit, docs, `.gitignore`, no dead scaffolding |

**Second user directive (verbatim):**

> "Please remember the agents must be persistent agents that will never go away, like
> permanent employees so that they will work best for the project."

Operational meaning: agents are **named, stable, long-lived and re-tasked**, never
throwaway. Each keeps the same label for the whole project, accumulates context on its
slice, and is sent follow-up work through `agent_send` rather than being replaced. A
roster file records their names, slices and ownership so ownership never drifts.

---

## 1. Team roster (persistent employees)

Each agent is pinned to one provider/model and owns a fixed set of files.

| Agent label | Provider | Role | Permanent file ownership |
|---|---|---|---|
| `constance-analyst-auth` | hms1 | Auth analyst | read-only: `src/routes/auth.rs`, `src/services/google_oauth.rs` |
| `freddy-analyst-payments` | hms2 | Payments analyst | read-only: `src/routes/payments.rs`, `src/services/{paystack,nowpayments,flutterwave}.rs` |
| `amy-analyst-streaming` | hms3 | Streaming analyst | read-only: `src/routes/streaming.rs`, `src/realtime/proxy.rs`, `src/realtime/balance_ws.rs` |
| `emily-dmitri-analyst-platform` | hms6 | Platform analyst | read-only: `src/config.rs`, `src/main.rs`, `src/db/mod.rs`, tests, scripts |
| `impl-auth` | hms1 | Implementer | `backend-ts/src/routes/auth.ts`, `src/auth/*`, `src/services/google-oauth.ts` |
| `impl-payments` | hms2 | Implementer | `backend-ts/src/routes/payments.ts`, `src/services/{paystack,nowpayments,flutterwave,billing-refund}.ts` |
| `impl-commerce` | hms3 | Implementer | `backend-ts/src/routes/{credits,keys,activation,referral,creator,user-characters,settings,app,public,downloads}.ts`, `src/services/{plans,orders,tokens}.ts` |
| `impl-streaming` | hms4 | Implementer | `backend-ts/src/routes/{streaming,stream,recording,webrtc,catalog,health,bootstrap,realtime}.ts` |
| `impl-realtime` | hms5 | Implementer | `backend-ts/src/realtime/{proxy,balance-ws}.ts` |
| `impl-platform` | hms6 | Implementer | `backend-ts/src/lib/*`, `src/models/*`, `src/app.ts`, `src/index.ts`, `src/db` |

**Analysts are read-only and produce specs. Implementers write code. The human owner (me)
reviews every line and is the only one who merges.** Foundation libraries are written by
me, not by an implementer, so six agents cannot invent six incompatible cores.

---

## 2. Environment facts (verified, not assumed)

Recorded 2026-12-08.

```
Node:        v26.14.0
npm:         12.2.3
TypeScript:  6.0.3   (7.0.2 rejected — see §5)
OS shell:    bash on Linux
mongod:      installed, NOT running (ECONNREFUSED 127.0.0.1:27017)
Rust API:    RUNNING on 127.0.0.1:3874 (pid 3642039, "livemorph-backe")
             => usable as a live behavioural parity oracle
Port 3875:   free => TypeScript service binds here during parity testing
```

**Working directory discipline:** the harness `env` block reports
`/tmp/opencode/30e29da514c1ed068b`. That path is ignored. All work happens under
`/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH`.

---

## 3. Rust backend inventory (baseline to port)

`backend/` — crate `livemorph-backend`, version `1.8.0`, edition 2021, toolchain pinned to
1.88 via `rust-toolchain.toml`. Cargo.lock is tracked deliberately.

### 3.1 File inventory with exact line counts

These numbers are the authoritative baseline for slice planning and for the final "nothing
missing" audit.

```
routes/mod.rs                     22
routes/health.rs                 116
routes/catalog.rs                 49
routes/webrtc.rs                  39
routes/stream.rs                  90
routes/recording.rs               81
routes/app.rs                    231
routes/downloads.rs               35
routes/realtime.rs                10
routes/keys.rs                   907
routes/settings.rs               307
routes/streaming.rs             1320
routes/referral.rs               392
routes/creator.rs                253
routes/activation.rs             466
routes/public.rs                 274
routes/user_characters.rs        268
routes/bootstrap.rs              275
routes/credits.rs               1000
routes/auth.rs                  2020
routes/payments.rs              2501
realtime/mod.rs                   12
realtime/proxy.rs               3292
realtime/balance_ws.rs           250
services/mod.rs                   12
services/http_client.rs           26
services/tokens.rs                27
services/streaming.rs             45
services/plans.rs                185
services/paystack.rs             223
services/flutterwave.rs          235
services/google_oauth.rs         150
services/mail.rs                 279
services/nowpayments.rs          291
services/orders.rs               411
services/billing.rs             2375
models/*.rs                      (8 files — see §3.3)
auth/*.rs                        (5 files — see §3.2)
config.rs                        901
error.rs                         ~260
product.rs                       124
runtime_env.rs                   104
db/mod.rs                        885
main.rs                          718
lib.rs                            25
                               -----
                               22,832 total
```

### 3.2 Auth module set

`auth/mod.rs`, `auth/jwt.rs`, `auth/password.rs`, `auth/otp.rs`, `auth/middleware.rs`
(the `JwtAuth` actix middleware).

### 3.3 Model module set

`user`, `session`, `credit`, `payment`, `otp`, `access_key`, `social` (+ two smaller
support docs). All are plain BSON-shaped structs with `serde` derives.

### 3.4 Full route table (extracted mechanically from `#[get/post/put/delete]` attributes)

Every route is mounted inside the single `/api/v1` actix scope (`main.rs:491`). There are
**no product-named path scopes**; product identity travels only in headers/query.

| Method | Path (after `/api/v1`) | Source |
|---|---|---|
| GET | `/health/live` | health.rs:19 |
| GET | `/health` | health.rs:24 |
| GET | `/app/version` | health.rs:68 |
| GET | `/metrics` | health.rs:77 |
| GET | `/bootstrap` | bootstrap.rs:18 |
| POST | `/auth/password-reset-request` | auth.rs:105 |
| POST | `/auth/password-reset` | auth.rs:191 |
| POST | `/auth/otp/request` | auth.rs:450 |
| POST | `/auth/otp/verify` | auth.rs:536 |
| POST | `/auth/register` | auth.rs:644 |
| POST | `/auth/login` | auth.rs:739 |
| POST | `/auth/refresh` | auth.rs:828 |
| GET | `/auth/me` | auth.rs:995 |
| POST | `/auth/logout` | auth.rs:1019 |
| POST | `/auth/logout_all` | auth.rs:1050 |
| POST | `/auth/export` | auth.rs:1074 |
| POST | `/auth/delete_account` | auth.rs:1188 |
| POST | `/auth/clear` | auth.rs:1298 |
| GET | `/auth/oauth/google/start` | auth.rs:1414 |
| GET | `/auth/oauth/google/callback` | auth.rs:1467 |
| GET | `/auth/oauth/google/poll` | auth.rs:1653 |
| POST | `/auth/oauth/google/exchange` | auth.rs:1694 |
| GET | `/auth/oauth/google/status` | auth.rs:1778 |
| GET | `/catalog` | catalog.rs:14 |
| GET | `/webrtc/ice-servers` | webrtc.rs:14 |
| POST | `/payments/webhook/paystack` | payments.rs:42 |
| POST | `/payments/webhook/nowpayments` | payments.rs:52 |
| GET | `/payments/callback/paystack` | payments.rs:62 |
| GET | `/payments/packages` | payments.rs:79 |
| POST | `/payments/orders` | payments.rs:146 |
| POST | `/payments/orders/verify` | payments.rs:767 |
| GET | `/payments/orders/{id}` | payments.rs:792 |
| POST | `/payments/orders/cancel` | payments.rs:1274 |
| POST | `/payments/orders/refund` | payments.rs:1817 |
| GET | `/credits/balance` | credits.rs:26 |
| POST | `/credits/add` | credits.rs:106 |
| POST | `/credits/keys/issue` | credits.rs:437 |
| GET | `/credits/ledger` | credits.rs:491 |
| POST | `/credits/adjust` | credits.rs:522 |
| POST | `/credits/burn` | credits.rs:732 |
| POST | `/stream/start` | stream.rs:20 |
| POST | `/stream/stop` | stream.rs:31 |
| POST | `/stream/toggle` | stream.rs:37 |
| POST | `/stream/frame` | stream.rs:49 |
| GET | `/stream/status` | stream.rs:55 |
| GET | `/stream/url` | stream.rs:61 |
| POST | `/vc/start` | stream.rs:70 |
| POST | `/vc/stop` | stream.rs:80 |
| GET | `/vc/status` | stream.rs:86 |
| POST | `/recording/start` | recording.rs:30 |
| POST | `/recording/stop` | recording.rs:52 |
| POST | `/recording/finalize` | recording.rs:63 |
| GET | `/recordings/directory` | recording.rs:69 |
| POST | `/update/check` | app.rs:84 |
| POST | `/support/tickets` | app.rs:135 |
| GET (WS) | `/realtime` | realtime.rs:8 |
| GET (WS) | `/realtime/v1/stream` | realtime.rs:9 |
| GET (WS) | `/ws` | realtime.rs:10 |
| POST | `/keys/validate` | keys.rs:131 |
| POST | `/keys/lookup` | keys.rs:655 |
| GET | `/keys/status` | keys.rs:738 |
| POST | `/keys/status` | keys.rs:755 |
| POST | `/keys/dev-issue` | keys.rs:868 |
| GET | `/settings/plans` | settings.rs:32 |
| GET | `/settings/activation-plans` | settings.rs:41 |
| GET | `/settings/credit-burn-rate` | settings.rs:62 |
| GET | `/settings/platform-settings` | settings.rs:74 |
| GET | `/settings/payment-gateway` | settings.rs:87 |
| GET | `/settings/streaming-availability` | settings.rs:109 |
| GET | `/settings/crypto` | settings.rs:123 |
| GET | `/settings/dashboard-maintenance` | settings.rs:157 |
| GET | `/settings/api-endpoint` | settings.rs:166 |
| GET | `/settings/dashboard-notification` | settings.rs:185 |
| GET | `/settings/engine-key` | settings.rs:205 |
| POST | `/settings/engine-key/next` | settings.rs:230 |
| POST | `/settings/engine-key` | settings.rs:257 |
| POST | `/streaming/session-start` | streaming.rs:980 |
| POST | `/streaming/end` | streaming.rs:1115 |
| GET | `/streaming/background-presets` | streaming.rs:1207 |
| POST | `/streaming/background-select` | streaming.rs:1271 |
| GET | `/referral/my-code` | referral.rs:49 |
| POST | `/referral/attach` | referral.rs:125 |
| GET | `/creator/payout-details` | creator.rs:31 |
| POST | `/creator/payout-details` | creator.rs:140 |
| POST | `/starter-pack/pay` | activation.rs:136 |
| POST | `/starter-pack/pay-flutterwave` | activation.rs:141 |
| POST | `/starter-pack/pay-crypto` | activation.rs:146 |
| GET | `/starter-pack/status` | activation.rs:152 |
| POST | `/starter-pack/confirm-crypto` | activation.rs:201 |
| POST | `/activation/pay` | activation.rs:206 |
| POST | `/activation/pay-flutterwave` | activation.rs:211 |
| POST | `/activation/pay-crypto` | activation.rs:216 |
| POST | `/activation/pay-nowpayments` | activation.rs:221 |
| POST | `/activation/confirm-crypto` | activation.rs:244 |
| GET | `/activation/nowpayments-status/{payment_id}` | activation.rs:373 |
| POST | `/upgrade/pay` | activation.rs:415 |
| POST | `/upgrade/pay-flutterwave` | activation.rs:420 |
| POST | `/upgrade/pay-crypto` | activation.rs:425 |
| POST | `/renew` | activation.rs:431 |
| POST | `/credits/purchase` | activation.rs:437 |
| POST | `/credits/purchase-flutterwave` | activation.rs:443 |
| POST | `/credits/pay-crypto` | activation.rs:448 |
| GET | `/public/feature-flags` | public.rs:36 |
| GET | `/public/storage-reset-token` | public.rs:70 |
| POST | `/public/storage-reset-token` | public.rs:111 |
| GET | `/public/logout-token` | public.rs:146 |
| POST | `/public/storage-reset` | public.rs:217 |
| POST | `/public/logout` | public.rs:226 |
| GET | `/characters/mine` | user_characters.rs:55 |
| POST | `/characters/mine` | user_characters.rs:73 |
| GET | `/characters/mine/{id}` | user_characters.rs:165 |
| PUT | `/characters/mine/{id}` | user_characters.rs:181 |
| DELETE | `/characters/mine/{id}` | user_characters.rs:241 |
| GET | `/downloads/list` | downloads.rs:17 |

**Count: 111 routes** (108 HTTP + 3 WebSocket upgrade paths).

### 3.5 Route registration order (`main.rs:483-504`)

Order matters: actix matches in registration order, and `payments::configure_webhooks`
must precede `payments::configure` so `/payments/webhook/*` is not shadowed by
`/payments/orders/{id}` style patterns.

```
health → bootstrap → auth(public) → auth(protected) → catalog → webrtc →
payments(webhooks) → payments → credits → stream → recording → app → realtime →
keys → settings → streaming → referral → creator → activation → public →
user_characters → downloads
```

### 3.6 Test inventory (`backend/tests/`)

Rust test binaries (each a `#[test]`/`#[tokio::test]` host):

```
auth_realtime_remediations.rs      billing_regressions.rs
commerce_followup_remediations.rs  commerce_remediations.rs
config_validation.rs               confirmed_defect_regressions.rs
flutterwave_provider.rs            livekit_handshake.rs
logic_regressions.rs               nowpayments_provider.rs
product_isolation_loopback.rs      rtc_proxy_defects.rs
security_hardening.rs              startup_reaper_remediations.rs
```

Shell/python harnesses:

```
integration_tests.sh          41-check curl suite against a running backend (mutates DB)
scripts/endpoint_smoke.sh     asserts 2xx on the public endpoint surface, both products
stale_slot_regression.py      session-slot reaper regression
test_deploy_kaggle.py         deployment script assertions
test_deployment_scripts.py    deployment script assertions
test_with_dotenv.py           env-loading assertions
```

Plus in-source `#[cfg(test)] mod tests` blocks inside `src/` (enumerated by the
`emily-dmitri-analyst-platform` report; see §7).

---

## 4. Verified behavioural contract (the parts I read personally)

Everything in this section was read directly out of the Rust source, not inferred. It is
the contract the TypeScript port must satisfy byte-for-byte. Full tables live in
`PARITY-SPEC.md`; this section records what was verified and when.

### 4.1 Error envelope (`error.rs`)

Body is always `{"error": <code>, "message": <display>}` and every error response carries
`Cache-Control: no-store`.

| Variant | HTTP | `error` code | `message` |
|---|---|---|---|
| `Unauthorized(m)` | 401 | `unauthorized` | `unauthorized: {m}` |
| `PaymentRequired(m)` | 402 | `payment_required` | `payment required: {m}` |
| `Forbidden(m)` | 403 | `forbidden` | `forbidden: {m}` |
| `NotFound(m)` | 404 | `not_found` | `not found: {m}` |
| `BadRequest(m)` | 400 | `bad_request` | `bad request: {m}` |
| `Conflict(m)` | 409 | `conflict` | `conflict: {m}` |
| `RateLimited(m, retry)` | 429 | `rate_limited` | `rate limited: {m}` |
| `InsufficientCredits` | 402 | `insufficient_credits` | `insufficient credits` |
| `Internal(detail)` | 500 | `internal` | **always** `internal error` |

`RateLimited` additionally sets `Retry-After` **and** `X-RateLimit-Reset`, both to
`retry.unwrap_or(60)`.

Conversions that must be reproduced exactly:

- `mongodb::Error` → `Internal("database error")`
- `jsonwebtoken::Error` → `Unauthorized("invalid token")`
- `reqwest::Error` → `Internal("upstream request failed")`

`Internal`'s detail string is **logged only**, never returned. Leaking it would change
observable behaviour and is a security regression.

### 4.2 Global response headers (every response, including errors and preflights)

```
X-Content-Type-Options: nosniff
X-Frame-Options: DENY
Referrer-Policy: no-referrer
Cache-Control: no-store
Permissions-Policy: camera=(), microphone=(), geolocation=()
Strict-Transport-Security: max-age=31536000; includeSubDomains; preload
```

CSP is content-type aware (`HtmlCsp`, `main.rs:696`):

- `Content-Type: text/html*` →
  `default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'`
- everything else →
  `default-src 'none'; frame-ancestors 'none'`

Only two `text/html` pages exist (the Google OAuth return page and the payment browser
return page); both use inline `<script>`/`<style>`, which is why `unsafe-inline` is scoped
to HTML only.

### 4.3 Middleware order (`main.rs:511-537`)

Actix executes middleware in **reverse** of registration, so the real request flow is:

```
Logger → HtmlCsp → DefaultHeaders → Cors → JwtAuth → routes
```

`JwtAuth` is registered first and `Logger` last. Getting this backwards changes whether
preflight responses receive security headers and whether the log line records the correct
status.

Access logging uses `%U` (path only, no query string) because the WS token used to be
accepted as a query parameter and query strings leak into access logs.

### 4.4 Rate limiter

- In-process sliding log, keyed by the **tuple** `(key.to_lowercase(), action)`. Lowercasing
  the key means email-keyed limits are case-insensitive.
- Reject when `timestamps_in_window.len() >= max`; otherwise push `now`.
- Window is `max(window_secs, 1)` so a `0` window becomes 1 s, never division-by-zero.
- Per-window global sweep of expired buckets.
- `MAX_BUCKETS = 65536`; overflow evicts 10% in one batch (approximate LRU).
- A poisoned mutex **denies** (fails closed). A panicking background thread must not open
  the gate.

### 4.5 `client_ip`

1. Start from the peer address.
2. Normalise IPv4-mapped-IPv6 (`::ffff:a.b.c.d` → `a.b.c.d`).
3. If and only if the peer is in `TRUSTED_PROXY_IPS` (comma list), walk `X-Forwarded-For`
   **right to left** and take the first parseable untrusted IP.
4. `X-Real-IP` is never consulted.
5. Default on total failure: `0.0.0.0`.

### 4.6 `ws_origin_ok`

- No `Origin` header ⇒ allowed (non-browser clients).
- Otherwise the origin's scheme+host+port must match `public_base_url` (with `ws→http`,
  `wss→https`), **or** match a `CORS_ORIGINS` entry case-insensitively.
- The `Host` header is never used as a fallback. Using it would let a spoofed Host bypass
  the check.

### 4.7 Product resolution (`product.rs`)

Accepted header keys, in order, first parseable wins:
`X-Frontend-Id`, `x-frontend-id`, `X-Client-Product`, `x-client-product`.
Then a raw query scan for keys exactly `product` or `frontend_id` — **not URL-decoded**.
Then default `LiveMorph`.

Parse = trim + ASCII-lowercase, then:

- `livemorph` | `lm` | `morph` | `live-morph` → `LiveMorph`
- `secondary` | `sec` | `second` | `product2` | `p2` → `Secondary`
- equal to the configured `SECONDARY_PRODUCT_ID` → `Secondary`
- unknown → fallback `LiveMorph`

Wire ids: `"livemorph"` and `secondary_id()` (from a `OnceLock` populated at boot).

### 4.8 JWT

Claims:

```json
{
  "sub": "<user id>",
  "email": "<email>",
  "typ": "access" | "refresh",
  "iss": "<cfg.jwt_issuer>",
  "exp": 0,
  "iat": 0,
  "jti": "<uuid v4 WITH dashes>",
  "aud": "<product wire id>",
  "ver": 0
}
```

- HS256 pinned; `validate_aud = false` because `aud` is checked manually against the
  request's product. The realtime WS rejects a mismatched `aud` with 401.
- `leeway = 0`.
- Issuer is validated.
- `typ` is validated per call site, with messages `expected access token` /
  `expected refresh token`.

### 4.9 Identifiers

| Purpose | Format |
|---|---|
| `new_id()` (documents, jti) | hyphenated UUID v4 |
| `INSTANCE_ID` | UUID v4 **simple** (32 hex, no dashes) |
| `google_oauth::new_state()` | UUID simple |
| password-reset token | UUID v4 with dashes removed |
| `AccessKey.key` | `SS-{16}-{16}-{16}` from base36 random parts |

### 4.10 Passwords

- bcrypt cost **12**, always executed on a blocking thread.
- Register guard: outside `8..=72` bytes → `password must be 8 to 72 bytes` (lowercase `p`,
  no period).
- Reset guard: outside `8..=72` bytes → `Password must be 8 to 72 bytes.` (capital `P`,
  trailing period). **The casing difference is real and is asserted by tests.**
- `hash_password` over 72 bytes → `password too long (max 72 bytes)`.
- `verify_password` on a malformed stored hash → `Internal` (500), **never** a silent
  `false`. Silently returning false would turn a corrupted record into an auth failure.
- Login always runs exactly one bcrypt verify against a process-wide `LazyLock` real dummy
  hash (uuid, cost 12), so response timing does not reveal whether the account exists.

### 4.11 Email validation (`validate_email`)

Operates on `trim().to_lowercase()`. Failures all produce `invalid email`.

Rules: byte length `5..=254`; no control characters; ASCII only; no spaces; no `..`; no
leading/trailing `.`; exactly one `@`; non-empty local and domain; domain contains `.`; no
leading/trailing `.` or `-` in the domain; local charset `[A-Za-z0-9._%+-]`; domain charset
`[A-Za-z0-9.-]`.

### 4.12 Config defaults (must not drift)

| Field | Default |
|---|---|
| `HOST` | `127.0.0.1` |
| `PORT` | `3874` |
| `PUBLIC_BASE_URL` | `http://127.0.0.1:3874` |
| `MONGODB_DB` | `livemorph` |
| `SECONDARY_PRODUCT_ID` | `secondary` |
| `MONGODB_DB_SECONDARY` | `secondary` (or `SECONDARY_PRODUCT_ID`) |
| `JWT_ACCESS_TTL_SECS` | `900` |
| `JWT_REFRESH_TTL_SECS` | `2592000` |
| `OTP_LENGTH` | `8` |
| `OTP_TTL_SECS` | `600` |
| `AUTH_MAX_ATTEMPTS` | `5` |
| `AUTH_LOCKOUT_SECS` | `60` |
| `JWT_ISSUER` | `livemorph` |
| `CREDITS_PER_SECOND` | `6.0` |
| `DECART_USD_PER_SECOND` | `0.02` |
| `PLATFORM_MARGIN_RATIO` | `0.35` |
| `SIGNUP_BONUS_CREDITS` | `100.0` |
| `MIN_CREDITS_TO_START` | `5.0` |
| `HD_CREDIT_MULTIPLIER` | `1.5` |
| `DECART_SIGNALING_URL` | `wss://api.decart.ai/v1/stream` |
| `DECART_DEFAULT_MODEL` | `lucy-2.1` |
| `STREAM_DEFAULT_PORT` | `4789` |
| `SEED_STARTER_CATALOG` | `true` |
| `PAYSTACK_CURRENCY` | `NGN` |
| `NOWPAYMENTS_DEFAULT_PAY_CURRENCY` | `usdttrc20` |
| `RUST_ENV` | **`production`** (fail closed) |
| `USD_NGN_RATE` | `1600.0` |
| `SMTP_PORT` | `587` |
| `SMTP_FROM` | `LiveMorph <noreply@livemorph.local>` |
| `SMTP_STARTTLS` | `true` |
| `MAX_BODY_BYTES` | `8388608` |
| `MAX_CONCURRENT_SESSIONS` | `1` |

`is_production()` = `!matches!(trim().to_lowercase(), "development"|"dev"|"local"|"test")`.
A typo such as `prod` or `staging` therefore **enables** every production guard.

`config_revision()` = `CONFIG_REVISION` env else `"1.8.0"`, cached per process. The TS port
must keep the package version at `1.8.0` for this reason.

`resolve_model()`:

1. `lucy-latest` → `lucy-2.6`.
2. allowed = `DECART_ALLOWED_MODELS` comma list when non-empty, else the hardcoded fallback
   `["lucy-2.1", "lucy-2.5", "lucy-2.6", "lucy-restyle-2"]`.
3. empty model → `model must not be empty`.
4. not in allowed → `model '{m}' is not allowed`.

### 4.13 `Config::load()` normalisation

- Empty `PUBLIC_BASE_URL` → `http://{host}:{port}`.
- Every optional string is trimmed and empty becomes `None`: `decart_allowed_models`,
  `paystack_secret_key`, `paystack_public_key`, `paystack_callback_url`,
  `nowpayments_api_key`, `nowpayments_ipn_callback_url`, `nowpayments_ipn_secret`,
  `google_client_id`, `google_client_secret`, `google_redirect_uri`, `cors_origins`,
  `paystack_webhook_secret`, `admin_secret`, `flutterwave_secret_key`,
  `flutterwave_public_key`, `smtp_host`, `smtp_username`, `smtp_password`,
  `ice_servers_json`.
- `jwt_secret` and `decart_api_key` are trimmed but stay strings.
- Absent `MONGODB_DB_SECONDARY` → `= secondary_product_id`.
- Non-production with the stock `jwt_secret` `change-me-to-a-long-random-string-at-least-32-chars`
  → generate a random 32-byte hex dev secret and warn.

### 4.14 `validate()` helper messages

```
pos(name, v)    -> "{name} must be a finite number > 0, got {v}"
nonneg(name, v) -> "{name} must be a finite number >= 0, got {v}"
```

~60 rules. Full list in `PARITY-SPEC.md §6`.

### 4.15 Collections

LiveMorph (`MONGODB_DB`) | Secondary (`MONGODB_DB_SECONDARY`)

| Collection | LM | Secondary | Notes |
|---|---|---|---|
| `users` | yes | yes | unique `{email:1}` |
| `morph_sessions` / `sessions` | `morph_sessions` | `sessions` | **different names** |
| `otp_challenges` | yes | yes | TTL |
| `password_reset_tokens` | yes | yes | TTL + unique hash |
| `refresh_tokens` | yes | yes | unique `{token_hash:1}`, 366-day TTL on `{created_at:1}` |
| `credit_ledger` | yes | yes | unique partial `{ref_id,kind}` |
| `user_characters` | yes | yes | unique `{user_id:1}` |
| `credit_keys` | yes | yes | `key_hash` unique sparse |
| `payment_orders` | yes | yes | unique partial `{provider_ref}` |
| `characters` | yes | yes | catalog seed |
| `access_keys` | – | yes | secondary only |
| `oauth_states`, `oauth_tickets`, `oauth_results` | yes | yes | – |
| `support_tickets` | yes | yes | – |
| `creator_payouts` | yes | yes | unique `{user_id:1}` |
| `background_selections` | yes | yes | unique `{user_id:1}` |
| `admin_directives` | yes | yes | – |
| **`audit_log`** | yes | **no** | **primary DB only, for both products** |
| **`platform_wallet`** (`_id:"platform"`) | yes | **no** | **primary DB only, for both products** |

The two bold rows are the trap: the platform wallet and audit log are global while orders
are per-product. Getting this wrong silently splits the wallet in half.

### 4.16 `User` document

```
_id, email, password_hash?, google_sub?, display_name, phone?,
credit_balance, bonus_balance, tier ("free"|"standard"|"pro"),
product (default "livemorph"), access_key_hash?, plan?, device_id?,
referral_code?, referred_by?, referral_earned?, is_active,
token_version, created_at, updated_at, last_login_at?, active_sessions
```

`User::new` semantics:

- `email` is lowercased.
- `display_name` is stored **untrimmed** when non-blank, else `email.split('@')[0]`.
- `bonus_balance = signup_bonus`.
- `referral_code = Some(code_for_email())`.
- `token_version = 0`, `active_sessions = 0`.

`total_credits() = credit_balance + bonus_balance`.

`hd_entitled()`: tier is HD **or** plan is one of
`starter, pro, mid, creator, premium, elite`.

`public_view()` = `{id, email, display_name, credit_balance, bonus_balance, tier, product, plan?}`.
This is the shape of every `"balance"` field in every response.

### 4.17 `TokenPackage::catalog()` (exact)

| id | name | credits | price_usd | price_ngn | hd |
|---|---|---|---|---|---|
| `basic` | Spark | 500 | 5 | 750000 | false |
| `starter` | Creator | 1200 | 10 | 1500000 | false |
| `mid` | Studio | 3000 | 20 | 3000000 | **true** |
| `pro` | Stage | 8000 | 45 | 6750000 | false |

### 4.18 `plans.rs`

- ACTIVATION: `starter` $20/300, `creator` $75/500 (popular), `pro` $120/2000.
- CREDIT: `test` $0.5/50, `starter` $20/1000, `pro` $60/5000 (popular), `premium` $150/10000,
  `elite` $550/50000.
- `STARTER_PACK = (10.0, 500.0)`.
- Upgrades: starter→creator $50, starter→pro $100, creator→pro $40.

### 4.19 `AccessKey`

- Format `SS-{16}-{16}-{16}`; parts are base36.
- Fields include `credits_granted`, `credits_consumed`, `expires_at = now + 365 days`.
- The plaintext `key` field is `#[serde(skip_serializing)]` and is **never persisted**.
- `key_hash = hash_token(key)` where `hash_token(t) = HMAC-SHA256(key=otp_pepper, msg=t)`
  rendered as **lowercase hex**.

`otp_pepper` = `OTP_PEPPER` env when length ≥ 16, else the dev constant
`livemorph-dev-otp-pepper-not-for-production` with a warning. It is a bare env var, not a
`Config` field, which is why it is absent from `.env.example`.

### 4.20 `billing.rs` invariants

- `order_operation_key = format!("livemorph-backend:{storage}:{order_id}")` — the literal
  `livemorph-backend` is part of the key. The TS port must **not** substitute its package
  name here; the key is persisted data.
- Activation plaintext =
  `HMAC-SHA256(jwt_secret)` over
  `b"livemorph-secondary-activation-secret-v1\0" + secondary_id + "\0" + user_id + "\0" + order_id`,
  hex, first 24 chars, uppercased, split 16/16/16 into `SS-…`.
- `entitlement_sort_key = format!("{at:020}:{id}")` (zero-padded, lexicographically sortable).
- Settle claim loop: 3 attempts, 200 ms sleep, 120 s staleness measured from `claimed_at`
  when present else `created_at`.
- `platform_budget_enforced = is_production() || !allow_credits_adjust`.

### 4.21 Order status machine (`payments.rs`)

```
creating          -> pending | failed
pending|paid|creating|cancelled -> paid
pending|creating  -> cancelled
paid              -> provisioning  (+ claimed_at, revenue_usd, decart_budget_usd, prepaid_decart_seconds)
provisioning      -> paid (stale reclaim) | provisioned
provisioned       -> refunding -> refund_pending -> refunded
plus refund_required / refund_review (credit-free paths)
"expired"         documented but never written
```

### 4.22 Refund debit pipeline

1. Bonus balance is drained first.
2. `revoked = min(order.credits, max(credit,0) + max(bonus,0))`.
3. Markers written into `refunded_payment_orders`; receipt into `refund_receipts` recording
   exact `bonus_debited` and `credit_debited`.
4. Ledger audit doc id `refund:livemorph-backend:{storage}:{order_id}` written via
   `record_committed_audit`; duplicate-key `E11000` on that insert counts as **success**
   (idempotent replay).

### 4.23 Streaming two-row session model

- Intent row `I`: `status "live"`, **never** owns a concurrency slot.
- WS row `W`: `connecting → generating → ended`, owns the slot when `slot_claimed !== false`,
  links to `I` via `intent_id`.
- Concurrency counts only `connecting|generating`.
- `claim_session_slot` requires
  `$expr: active_sessions < max_concurrent_sessions AND $size(stopping_session_ids) == 0`.
- `commit_connecting_slot` sets `slot_claimed: true` while still `connecting`.
- Stop barrier: write durable `ended` + `stop_pending: true` + `stopping_session_ids += id`
  **before** calling `tasks.close_session()`. Acknowledgement writes the session first, then
  `$pull`s the id from the user. `stop_pending` is **never** cleared by age — only by
  acknowledgement/reconciliation.

### 4.24 Billing ticks

- `charge_id = "{billing_epoch}:second:{end}"`.
- Non-terminal ticks bill whole seconds only (`floor`); only `generation_ended` may bill a
  fractional tail.
- f64 display must match Rust formatting: `10.0 → "10"`, `10.5 → "10.5"`.
- Error classification by exact string: `insufficient_credits` (terminal),
  `startsWith("platform_budget_exhausted")` (terminal), everything else transient.
- `billed_charges`, `refunded_charges`, `charge_operations` are capped with
  `$slice: [..., -10000]`.

### 4.25 Realtime proxy constants (`realtime/proxy.rs`)

```
client write deadline        2 s
close handshake              250 ms
drain                        500 ms
ping interval                30 s   (payload b"livemorph-rtc")
silence timeout              90 s
max pending prompt acks      256
max proxy sessions           1024
upstream dial timeout        15 s
upstream write timeout       10 s
signalling forward budget    5 s
channel capacity             256 messages
byte budget                  max_body_bytes * 4
revocation check             1 s    (identity re-checked on every 10th tick)
activity touch throttle      1 s
```

Close codes: `1000` normal, `1001` + reason `server shutdown` for `close_all`, `1008` policy
violation.

Biased `select!` order (must be preserved, it determines starvation behaviour):
`wait_for_stop`, `client_to_up`, `upstream_to_client`, `client_writer`, `up_writer`,
`revocation`.

Client→upstream allowlist: `prompt`, `set_image`, `offer`, `ice-candidate`, `livekit_join`,
`ping`.

**`answer` is NOT in the allowlist** — it falls through to `unknown_message_type`. This looks
like a bug but is deliberate: answers come from the client's WebRTC stack over the SDP
channel path, not this one.

Validation failures use `prompt_ack` / `set_image_ack` / `validation_ack` with
`success: false`. They must **never** emit `type: "error"`, because Decart treats `error` as
terminal and would kill the stream.

### 4.26 Balance WebSocket (`realtime/balance_ws.rs`)

- Sends `hello`, then ticks every 10 s.
- Emits `balance_update` only when the **full tuple**
  `(total, credit_balance, plan, token_version, is_active)` changes — not on total alone.
- Emits `force_disconnect` then closes with `1000` / `credits_depleted` when
  `total < min_credits_to_start`.
- Emits `config_update` every 3rd tick when the revision changed.
- 120 s client silence timeout.
- Global `Semaphore(1024)` caps concurrent sockets.

---

## 5. Decisions log (with reasons)

### D1 — Port direction: Rust → TypeScript
The backend is already Rust. See §0.

### D2 — Target directory is a sibling `backend-ts/`
Keeps the Rust tree untouched as the parity oracle and keeps the live process on :3874
usable for black-box diffing. A rename-in-place would destroy the reference.

### D3 — Fastify 5, not Express or Hono
Async-native, first-class TypeScript, typed request/reply generics, schema hooks, and — the
deciding factor — it exposes the raw `server` so the `upgrade` event can be wired for the
two WebSocket endpoints without a second HTTP stack.

### D4 — Raw `mongodb` driver 7, not Mongoose
Non-negotiable. The Rust code depends on semantics Mongoose hides or reinterprets:
`doc!`-style raw filters, aggregation pipelines using `$expr` / `$switch` / `$concatArrays` /
`$slice` / `$map` / `$mergeObjects`, `findOneAndUpdate` with a pipeline array,
`partialFilterExpression` indexes, TTL indexes, `collMod` fallbacks, and `$type`-based
partial index predicates. Mongoose would force a schema rewrite and silently drop exactly
the invariants being ported.

### D5 — `jsonwebtoken` 9, not `jose`
Closest API shape to the Rust crate; supports explicit `algorithms: ['HS256']` and disabling
`audience` validation so `aud` can be checked manually, mirroring `validate_aud = false`.

### D6 — `bcryptjs` 3, not native `bcrypt`
Pure JS, no node-gyp rebuild in the deploy image, cost 12 is configurable. Must reproduce the
"malformed stored hash → 500, not false" behaviour, which is caller-side logic, so the
library choice does not affect it.

### D7 — `nodemailer` 10
Needed for `multipart/alternative`, `List-Unsubscribe` / `List-Unsubscribe-Post` /
`Precedence` / `X-Mailer` / `Feedback-ID` headers, and STARTTLS vs implicit TLS switching.

### D8 — `ws` 8 on Fastify's `upgrade` event
`@fastify/websocket` adds an abstraction layer over the upgrade handshake; the Rust proxy
needs direct control over the handshake response (origin check, close codes, ping payload),
so raw `ws` is the faithful choice.

### D9 — Vitest 5
Fast, ESM-native, TypeScript-native, compatible with the `mongodb` driver and with
`fastify.inject()` for route-level tests.

### D10 — TypeScript 6.0.3, not 7.0.2
**Measured blocker.** `typescript-eslint@8.75.0` declares
`peerDependencies.typescript = ">=4.8.4 <6.1.0"`. TypeScript 7.0.2 is `latest` on npm but is
not yet supported by the lint toolchain. Installing 7.0.2 produces `ERESOLVE` and would
require `--legacy-peer-deps`, i.e. an unsound dependency tree — which directly violates the
"no type issue" acceptance criterion. 6.0.3 is the newest version inside the supported
range. Revisit when typescript-eslint ships TS 7 support.

### D11 — `@types/bcryptjs` removed
bcryptjs 3 ships its own type definitions. The `@types` package is a stub and npm emits a
deprecation warning on install. Removing it keeps the install log clean.

### D12 — Foundation written by me, not delegated
Six agents writing six incompatible `Config`/error/product/db layers is the single largest
project risk. I write the foundation, freeze it, and then agents code against a contract
that already compiles.

### D13 — Startup validation hard-fails, does not warn
`validate()` returning `Err` must terminate the process with the identical message text,
because the test suite asserts those strings. A "log and continue" port would pass builds
and fail tests.

### D14 — `exactOptionalPropertyTypes` and `noUncheckedIndexedAccess` are on
Rust's `Option<T>` distinguishes absent from null, and Rust's indexing panics rather than
returning undefined. These two flags are the closest TypeScript analogue and prevent the
most common class of silent divergence in a port of this shape.

### D15 — Targeted `RETURNING` of subscriber records instead of logs, not conversation memory
Prompt requirement: everything is written to disk. `PORT_JOURNAL.md` (this file) plus
`PARITY-SPEC.md` plus `AGENT_ROSTER.md` are the durable record.

### D16 — Import specifier convention: `'.js'` at the source, resolution by the toolchain
`NodeNext` requires specifiers that Node can resolve, so every relative import in `src/` and
`test/` is written `./x.js` even though the file on disk is `x.ts`. The TypeScript language
server flags these as "can only end with .ts when allowImportingTsExtensions is enabled";
that diagnostic is a known vtsls false positive for `NodeNext` and is **not** suppressed and
**not** fixed by renaming. Both `bun run typecheck` and `bun run lint` are green, which is
the gate that matters.

### D17 — Never "fix" a passing Rust behaviour to match a test I wrote
Three cases in one session where the Rust oracle disagreed with my expectation and the
**test** was corrected, not the port: the `PUBLIC_BASE_URL` production message (§6 item 2),
`runtime_env` whitespace-only values (§6 "runtime-env"), and `validate_email` accepting
`a@b.c`. Recording it here so it is treated as policy: the oracle wins, and where the oracle
looks like a bug it is documented rather than repaired.

### D18 — Scratch probes must live in the project root, and must be deleted
Bun cannot resolve a relative import from `/tmp`. Probes are therefore created in
`backend-ts/`, and every one is deleted before a gate run so they never reach the shipped
tree.

### D21 — Fatal vs non-fatal index creation is classified, not flattened
`ensureIndexes()` mirrors the Rust classification exactly: uniqueness guards
(unique email, unique `key_hash`, unique `provider_ref`, unique `token_hash`,
unique `(ref_id, kind)`, unique `google_sub`, unique `referral_code`, unique
`one_active_key_per_user`, unique `characters.id`) propagate and abort boot,
whereas "non-fatal lookup index" failures only `warn`. A JSON port that warns on
everything would boot against a database with duplicate emails and hand out
colliding accounts. The three legacy migrations (plaintext `access_key` → hash,
`key_1`/`key_hash_1` drops, and duplicate active licence normalisation) run
before their replacement index is built, in the Rust order, because dropping a
uniqueness guard before its replacement exists opens a window during rolling
deploys.

### D22 — `eslint --fix` is not a substitute for reading the diagnostic
The first `bun run lint` after the foundation expansion found 17 errors. Six were
auto-fixable, but every one was fixed by hand so the cause was understood:
`prefer-nullish-coalescing`, `no-unnecessary-condition`, `dot-notation` on BSON
field reads, `restrict-plus-operands` on `string | undefined`, and the two
`consistent-type-definitions` findings above. None were suppressed and no
`eslint-disable` comment exists anywhere in the tree.

### D24 — The contract itself must be verified against the oracle too
PARITY-SPEC §2 was written from a general knowledge of serde, not from a grep of
the Rust source, and it was wrong. The correction cost a sweep of every JSON key
in `backend/src` and a message to all six agents. Every future contract claim must
be grepped or measured before it is frozen, exactly like an error string.

### D23 — `argsIgnorePattern: '^_'` is the one eslint rule change so far
Rust marks an intentionally-unused parameter with a leading underscore
(`code_for_email(_email: &str)`). TypeScript's `no-unused-vars` rejects
`_email` by default, which would force either a rename (breaking the Rust
signature match) or an inline suppression. The rule now carries
`argsIgnorePattern: '^_'`, which is a config choice rather than a per-line
suppression and lets the ported identifier stay verbatim.

### D20 — Model fields are **snake_case**, not camelCase (verified, not inferred)
The Rust structs carry no `#[serde(rename_all)]`, so serde emits the exact Rust
identifier. I initially wrote camelCase models; the live oracle
(`GET /api/v1/catalog` on the running Rust service) returned
`"is_premium":false,"is_starter":true`, which proves both the JSON responses and
the BSON documents are snake_case. A camelCase port would have broken every
response body and every document write while still compiling and passing
TypeScript-only tests. The models now use snake_case throughout, with `_id` for
the renamed identifier and `id` on the *public* projections (which Rust renames
back in `From` impls). Every future model or route handler must be checked
against the live oracle before its field names are trusted.

### D19 — `OnceLock` ports are explicit, with first-writer-wins semantics and a test reset
`initSecondaryId`, `trustedProxyIps`, `resetRateLimiterForTests` and `resetCryptoForTests`
all reimplement a Rust `LazyLock`/`OnceLock`: the value is captured once per process, a later
`set` is ignored, and a `reset…ForTests()` export exists so unit tests can observe both the
configured and the default branch. This is the only place process-global state is allowed.

---

## 6. Chronological work log

### 2026-12-08 — Session 1

| # | Action | Result |
|---|---|---|
| 1 | Read `backend/Cargo.toml`, confirmed crate `livemorph-backend` `1.8.0` | baseline confirmed |
| 2 | `wc -l` over `src/**/*.rs` | 22,832 lines total |
| 3 | Read `main.rs` fully (718 lines) | route scope, middleware order, startup cascade captured |
| 4 | Read `error.rs` fully | error table captured §4.1 |
| 5 | Read `config.rs` fully (901 lines) | defaults, `load()`, `validate()`, `resolve_model()` captured |
| 6 | Read `product.rs`, `runtime_env.rs` | product resolution + runtime env captured |
| 7 | Read `db/mod.rs` fully (885 lines) | collections + index inventory captured |
| 8 | Read all 8 model modules | document shapes captured |
| 9 | Read all 5 auth modules | JWT/password/OTP/middleware captured |
| 10 | Read all small route modules (`health`, `catalog`, `webrtc`, `stream`, `recording`, `downloads`, `user_characters`, `settings`, `app`, `bootstrap`) | route contracts captured |
| 11 | Read `services/{plans,tokens,http_client,streaming,mail,billing}.rs`; `billing.rs` in full (2,375 lines) | billing invariants captured §4.20-4.22 |
| 12 | Read `routes/{auth(1-1000), payments(head), activation, public, referral, creator, keys(full), credits(full)}.rs` | route contracts captured |
| 13 | Read `services/{google_oauth,flutterwave,orders}.rs` | captured |
| 14 | Read `.env.example` | env surface confirmed |
| 15 | Dispatched `constance-analyst-auth` | report received, spot-verified |
| 16 | Dispatched `freddy-analyst-payments` | report received, spot-verified |
| 17 | Dispatched `amy-analyst-streaming` | report received, pending spot-verification |
| 18 | Dispatched `emily-dmitri-analyst-platform` | **pending** |
| 19 | Resolved npm versions for 14 packages | recorded §2, §5 |
| 20 | Created `backend-ts/` tree and 4 config files | done |
| 21 | `npm install` attempt 1 | **FAILED** — `ERESOLVE` TS 7 vs typescript-eslint (see D10) |
| 22 | Downgraded to `typescript@6.0.3` | fixed |
| 23 | `npm install` attempt 2 | 233 packages, one blocked esbuild postinstall |
| 24 | `npm install-scripts approve esbuild` | approved |
| 25 | Removed `@types/bcryptjs` (stub deprecation warning) | clean install log |
| 26 | Wrote `src/lib/_smoke.ts`, ran `tsc --noEmit` and `eslint` | **both exit 0** — toolchain green |
| 27 | Wrote `docs/PORT_JOURNAL.md` (this document) | in progress |
| 28 | Extracted the full 111-route table mechanically | §3.4 |

### Open items carried into session 2

- `emily-dmitri-analyst-platform` report not yet delivered (running 26+ min, 59 tool calls).
- `amy-analyst-streaming` spec not yet spot-verified against `streaming.rs` / `proxy.rs`.
- `payments.rs` lines 989-2501 not yet read personally (`paystack_browser_callback_impl`,
  `sweep_pending_orders`, `execute_credit_free_refund`).
- `routes/settings.rs` audit pass not done.
- Root `AGENTS.md` (30,643 B), `backend/README.md`, `backend/docs/`, `backend/Dockerfile`,
  `backend/run.sh`, `docker-compose.yml`, `.env.production.template` not yet read.
- `src/lib/_smoke.ts` is temporary scaffolding and must be deleted before the final gate.

### 2026-12-08 — Session 2 (continuation)

| 13 | **Caught and corrected a critical naming defect** | see §5 D20 |
| 14 | Rewrote all 8 `src/models/*.ts` in **snake_case** and added `*Document` / `*FromDocument` pairs | `123 tests, 0 fail` |
| 15 | Verified field naming against the live Rust oracle (`GET /api/v1/catalog`) | `is_premium`, `is_starter` confirmed snake_case |


| # | Action | Result |
|---|---|---|
| 1 | Read `docs/specs/{auth,payments,streaming}.md` (4,285 lines total) | three analyst specs confirmed on disk and complete |
| 2 | Fixed the one failing `config` test | expectation corrected to `PUBLIC_BASE_URL must use https:// in production` (**the Rust code was right, my test was wrong**: rule 35c `http_url` fires before the production block 49c, so `must use https:// in production` is the real message). See §5 D19 |
| 3 | Annotated `config.ts` rule 49c as unreachable-in-practice | future reviewers will not "fix" the ordering |
| 4 | Deleted scratch probes `probe-mongo.ts`, `probe-json.ts` | removed |
| 5 | `bun run lint` first run | **5 errors**: 2 `prefer-nullish-coalescing`, 1 `no-unnecessary-condition`, 1 `no-meaningless-void-operator`, 1 `prefer-const` |
| 6 | Fixed all five with real code changes (no suppressions) | lint exit 0 |
| 7 | Wrote `src/lib/product.ts` (122 lines) + 17 tests | ports `product.rs` including `OnceLock` semantics (`initSecondaryId` first-writer-wins) |
| 8 | Wrote `src/lib/runtime-env.ts` (116 lines) + 12 tests | ports `runtime_env.rs`; 10-key snapshot, `downloadItems` numbering verified past 10 |
| 9 | Wrote `src/lib/crypto.ts` (199 lines) + 19 tests | `hashToken`/`hashOtp` share the pepper exactly as Rust does; `licenseKey`/`creditKey`/`codeForEmail` mint formats preserved; `validateEmail` returns the reject reason |
| 10 | Wrote `src/lib/net.ts` (176 lines) + 15 tests | `clientIp` XFF walk verified right-to-left against Rust; wildcard proxies refused; IPv4-mapped folding |
| 11 | Wrote `src/lib/ratelimit.ts` (137 lines) + 20 tests | `MAX_BUCKETS = 65_536`, sweep-on-window, 10 % LRU batch eviction |
| 12 | Full gate `bun run typecheck && bun run lint && bun test` | **99 tests, 0 fail, 0 errors, 0 warnings** |

Two more "the code was right, my test was wrong" cases surfaced and were fixed in the test,
never in the port:

- `runtime-env`: Rust uses `is_empty()`, **not** `trim().is_empty()`, so a whitespace-only
  value is returned verbatim rather than treated as absent.
- `validate_email`: `a@b.c` is a **valid** address in Rust (domain `b.c` has a dot, no rule
  requires a two-label TLD). Only `<5` / `>254` bytes and the character rules reject it.
- `client_ip`: the XFF walk returns the first **untrusted** entry scanning right-to-left; it
  does not stop at a "trusted proxy hop" that happens to be the leftmost entry.

## 6a. Foundation gate status (session 2)

| Module | Lines | Status |
|---|---|---|
| `src/lib/config.ts` | 1,071 | complete, lint clean |
| `src/lib/errors.ts` | 140 | complete, lint clean |
| `src/lib/url.ts` | 215 | complete, lint clean |
| `src/lib/json.ts` | 380 | complete, lint clean |
| `src/lib/mongo-uri.ts` | 556 | complete, lint clean |
| `src/lib/format.ts` | 85 | complete, lint clean |
| `src/lib/plans.ts` | 170 | complete, lint clean |
| `src/lib/economics.ts` | 150 | complete, lint clean |
| `src/lib/product.ts` | 122 | complete, lint clean |
| `src/lib/runtime-env.ts` | 116 | complete, lint clean |
| `src/lib/crypto.ts` | 199 | complete, lint clean |
| `src/lib/net.ts` | 176 | complete, lint clean |
| `src/lib/ratelimit.ts` | 137 | complete, lint clean |

Test files: `config.test.ts` (38), `product.test.ts` (17), `runtime-env.test.ts` (12),
`crypto.test.ts` (19), `net-ratelimit.test.ts` (23) → **99 tests, 0 failures**.

Still missing from the foundation before agents may start:
`models/*` (9 documents), `db.ts` (+ index inventory + catalog seed), `auth/*` (JWT,
password, OTP, middleware), `app.ts`, `index.ts`, and `docs/PARITY-SPEC.md` as the frozen
contract.

---

## 7. Blockers, risks and mitigations

| ID | Risk | Severity | Mitigation |
|---|---|---|---|
| R1 | Provider instability — `hms1` has returned `forbidden: insufficient balance` and `context deadline exceeded` | high | Re-task the affected agent; fall back to another provider; never accept a partial report |
| R2 | Agent drift — six agents reinventing core semantics | high | Foundation frozen before dispatch; non-overlapping file allowlists; line-by-line owner review |
| R3 | `realtime/proxy.rs` is 3,292 dense lines of race-sensitive code | high | Single owner (`impl-realtime`), full spec from `amy`, plus black-box WS parity harness |
| R4 | AWS Amplify Hosting **cannot** run a long-lived Fastify process with WebSockets and a Mongo connection | **high, user-visible** | Must be raised explicitly with the user. Options in `DEPLOYMENT-PLAN.md` |
| R5 | `mongod` not running | medium | Start it for integration tests; `verify.sh` expects an isolated instance with `enableTestCommands=1` |
| R6 | Port collision with the running Rust service on :3874 | low | TS binds :3875 during parity runs |
| R7 | Scope — 22.8k Rust lines + ~470 KB of tests | medium | Even 6-way split, persistent agents, no time-boxing |

---

## 8. Next steps (ordered, actionable)

1. Consume and spot-verify the `emily-dmitri-analyst-platform` report (≥ 8 claims checked
   with `sed -n` / `grep` before acceptance).
2. Spot-verify `amy-analyst-streaming` against `streaming.rs` and `proxy.rs`.
3. Read the remaining unread surfaces listed in §6 "Open items".
4. Write `docs/PARITY-SPEC.md`: the frozen contract (error table, header table, rate-limit
   tuple table, config field/default/validation table, collection + index inventory, model
   field tables, full route table with per-route rate limits and auth requirements).
5. Write `docs/DEPLOYMENT-PLAN.md` including the Amplify hosting caveat and options.
6. Build the foundation in this order: `env.ts` → `errors.ts` → `product.ts` →
   `runtime-env.ts` → `crypto.ts` → `net.ts` → `ratelimit.ts` → `models/*` → `db.ts`
   (+ full index inventory, catalog seed) → `auth/*` → `app.ts` → `index.ts`.
7. Pass the foundation gate: `npm run typecheck && npm run lint && npm test && npm run build`
   with zero warnings before any agent writes feature code.
8. Confirm with the user: port direction, `backend-ts/` location, Amplify caveat.
9. Dispatch the six persistent implementers.
10. Review every diff; port the tests; reach parity; write the Amplify manifests; clean up.

---

## 9. Change log for this document

| Date | Change |
|---|---|
| 2026-12-08 | Created. Recorded §0-§8: request interpretation, roster, environment, Rust inventory, verified contract, decisions, log, risks, next steps. |
| 2026-12-08 | Session 2: §5 D16-D19, §6 session-2 log, §6a foundation gate table. Five more foundation modules landed and the first full gate passed (99 tests, 0 warnings). |
