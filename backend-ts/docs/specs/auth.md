# Authentication and identity specification

> **OWNER-VERIFICATION NOTE — read this first.**
> Every claim in this document was read **directly from source** under
> `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/**` (plus the Rust integration/unit tests
> under `tests/`). Nothing here is inferred, paraphrased from a comment, or reconstructed from memory.
> Each row, message string, status code, header and rate-limit tuple was taken from a literal
> `grep -n` hit or a `sed -n` range read of the file named in the citation.
>
> Line numbers are for the tree as read on 2026-12-08 and **will drift**. The canonical line-count
> source is the table in §1. If the Rust tree changes, re-derive §1, §8, §9, §10, §11 with
> `grep -n` against `src/routes/auth.rs` and `src/auth/*.rs` before implementing.
>
> Target: a TypeScript re-implementation (Fastify + `mongodb` + `jsonwebtoken` + `bcrypt`).
> Wherever the Rust behaviour is accidental, inconsistent or dead, it is flagged inline as
> **[DEVIATION]** and collected in `## Parity hazards` at the end. Reproduce-or-fix decisions are
> the implementer's, but they must be *decisions*, not accidents.

---

## 1. Files and line counts in scope

Primary surfaces (read in full):

| File | Lines | Role |
|---|---|---|
| `src/routes/auth.rs` | 2020 | All 18 HTTP auth handlers, store selectors, `hash_token`, `store_refresh`, `audit`, Google user upsert |
| `src/services/google_oauth.rs` | 150 | Google Authorization-Code client: URL build, code exchange, userinfo |
| `src/services/mail.rs` | 279 | SMTP transport + OTP / reset / unsubscribe templates |
| `src/auth/jwt.rs` | 173 | `Claims`, `issue_pair_for`, `decode_access`, `decode_refresh`, alg-confusion tests |
| `src/auth/middleware.rs` | 251 | Optional-auth `JwtAuth`, `AuthUser`, `parse_bearer_token`, revocation cache, `require_user` |
| `src/auth/otp.rs` | 137 | Pepper resolution, `generate_otp`, `hash_otp`, `verify_otp`, `validate_email` |
| `src/auth/password.rs` | 35 | `hash_password` (bcrypt cost 12), `verify_password`, 72-byte guard |
| `src/auth/ratelimit.rs` | 338 | `client_ip`, `ws_origin_ok`, `check_rate_limit` |
| `src/auth/mod.rs` | 11 | Re-export surface |
| `src/models/user.rs` | 133 | `User`, `UserPublic`, `public_view`, `total_credits` |
| `src/models/otp.rs` | 23 | `OtpChallenge` document shape |
| `src/models/credit_ledger.rs` | 14 | `CreditLedgerEntry` document shape |
| `src/error.rs` | 114 | `AppError` → HTTP status / body / `Retry-After` mapping |
| `src/product.rs` | 124 | `ProductId`, `secondary_id()`, header/query resolution |
| `src/db/mod.rs` | 885 | `Db`, every collection accessor, every index |
| `src/config.rs` | 901 | `Config`, defaults, `is_production()`, `validate()` |
| `src/main.rs` | 718 | Route mounting under `/api/v1`, middleware order, boot guards |

Supporting reads: `src/routes/referral.rs` (`code_for_email`), `src/models/session.rs` (`MorphSession`).

Tests consulted: `tests/auth_realtime_remediations.rs`, `tests/product_isolation_loopback.rs`,
`tests/confirmed_defect_regressions.rs`, `tests/security_hardening.rs`, `tests/logic_regressions.rs`,
`tests/config_validation.rs`, `tests/integration_tests.sh`.

---

## 2. Runtime topology, mount points, middleware order

- **All 18 auth routes are mounted under `web::scope("/api/v1")`** (`src/main.rs:491`), configured by
  `routes::auth::configure_public` (`src/main.rs:494`) then `routes::auth::configure_protected`
  (`src/main.rs:495`). Therefore every wire path in this document is `"/api/v1" + <route path>`,
  e.g. `/auth/otp/request` → `/api/v1/auth/otp/request`.
- There are **no product-named scopes and no root-level aliases** (`src/main.rs:489-491` comment).
  Product identity is carried exclusively by headers/query (§3).
- Middleware registration order is `JwtAuth`, then `Cors`, then `DefaultHeaders`, then `HtmlCsp`,
  then `Logger` (`src/main.rs:524-546`). Actix executes middleware in **reverse** registration order,
  so the runtime request path is
  **`Logger → HtmlCsp → DefaultHeaders → Cors → JwtAuth → routes`** (`src/main.rs:521-523` comment).
  Net effect: preflight responses still get security headers and are logged.
- `DefaultHeaders` adds, on every response (`src/main.rs:529-540`):
  `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`,
  `Cache-Control: no-store`, `Permissions-Policy: camera=(), microphone=(), geolocation=()`,
  `Strict-Transport-Security: max-age=31536000; includeSubDomains; preload`.
- JSON body limit and payload limit both come from `max_body_bytes` (`src/main.rs:515-516`).
- `client_request_timeout` is raised to **30 s** (`src/main.rs:551-553`) because bcrypt cost-12 plus
  reconnect handshakes exceed actix's 5 s default.
- Server binds `cfg.bind_addr()` = `"{host}:{port}"` (`src/config.rs:385-387`).

### 2.1 Request auth is per-handler, not per-group

`configure_public` (`src/routes/auth.rs:20-33`) registers 12 handlers and `configure_protected`
(`src/routes/auth.rs:35-42`) registers 6. **The grouping is organisational only.** The
`JwtAuth` middleware never short-circuits (§13.1); enforcement is whatever the handler itself does
(`require_user`, or an explicit extensions read). Two consequences that matter for the port:

- `logout` lives in the *protected* group but is **unauthenticated by design** — it enforces nothing
  and only consumes a refresh token (`src/routes/auth.rs:1019-1048`).
- `refresh`, `password-reset-request`, `password-reset`, `otp/*`, and all five Google OAuth routes
  live in the *public* group and require no bearer at all.

---

## 3. Product identity — the `X-Frontend-Id` axis

Sources: `src/product.rs:55-118`, `src/config.rs:22-30`, `src/main.rs:31`.

- `enum ProductId { LiveMorph, Secondary }` (`src/product.rs:55-61`).
- `as_str()`: `LiveMorph → "livemorph"` (hard-coded); `Secondary → secondary_id()`
  (`src/product.rs:64-69`), which is a `OnceLock<String>` installed once at boot from
  `cfg.secondary_product_id` (`src/main.rs:31`, `src/product.rs:39-53`), env `SECONDARY_PRODUCT_ID`,
  default `"secondary"` (`src/config.rs:225-227`).
- `parse(raw)` (`src/product.rs:71-85`): trims, lowercases ASCII, then
  `"livemorph" | "lm" | "morph" | "live-morph"` → LiveMorph;
  `"secondary" | "sec" | "second" | "product2" | "p2"` → Secondary;
  otherwise case-insensitive equality with `secondary_id()` → Secondary; else `None`.
- `from_headers_query(headers, query)` (`src/product.rs:89-112`) resolution order:
  1. first readable of headers `X-Frontend-Id`, `x-frontend-id`, `X-Client-Product`,
     `x-client-product` **that parses**;
  2. else raw query-string scan: split on `&`, `splitn(2,'=')`, keys `product` or `frontend_id`
     (exact, lowercase, case-sensitive key match) **that parse**;
  3. else `LiveMorph`.
  The JSON **body is never consulted** for product identity.
- `from_request(req)` = `from_headers_query(req.headers(), req.query_string())`
  (`src/product.rs:115-117`).

### 3.1 Two databases

- `Db { client, db, db_secondary }` (`src/db/mod.rs:12-21`); `db` = `cfg.mongodb_db`
  (default `"livemorph"`, `src/config.rs:222-224`), `db_secondary` = `cfg.mongodb_db_secondary`
  (default `"secondary"`, `src/config.rs:228-230`). Both are created from the **same** Mongo client
  (`src/db/mod.rs:46-48`).

Per-product collection mapping used by auth (`src/routes/auth.rs:321-431`, `src/db/mod.rs:59-122`):

| Logical store | LiveMorph | Secondary |
|---|---|---|
| users | `livemorph.users` | `secondary.users` |
| otp challenges | `livemorph.otp_challenges` | `secondary.otp_challenges` |
| password reset tokens | `livemorph.password_reset_tokens` | `secondary.password_reset_tokens` |
| refresh tokens | `livemorph.refresh_tokens` | `secondary.refresh_tokens` |
| credit ledger | `livemorph.credit_ledger` | `secondary.credit_ledger` |
| sessions | `livemorph.morph_sessions` | `secondary.sessions` |
| characters | `livemorph.characters` | `secondary.characters` |
| user characters | `livemorph.user_characters` | `secondary.user_characters` |
| credit keys | `livemorph.credit_keys` | `secondary.credit_keys` |
| access keys | *(no accessor exists)* | `secondary.access_keys` |
| payment orders | `livemorph.payment_orders` | `secondary.payment_orders` |
| oauth_states / oauth_tickets / oauth_results | same names in `livemorph` | same names in `secondary` |
| audit log | `livemorph.audit_log` **only** — shared by both products | same collection |

**[DEVIATION]** `sessions` is named `morph_sessions` in the primary DB but `sessions` in the
secondary DB (`src/db/mod.rs:73`, `src/db/mod.rs:115`). The auth `export` handler hard-codes
`"morph_sessions"` for the LiveMorph branch (`src/routes/auth.rs:1111`).

---

## 4. Error envelope and status mapping

Source: `src/error.rs:7-84`.

Every error response is JSON `{"error": <code>, "message": <msg>}` (`src/error.rs:29-33`) with
header `Cache-Control: no-store` (`src/error.rs:69`). For `RateLimited` it adds **both**
`Retry-After` and `X-RateLimit-Reset` with the same value, `retry.unwrap_or(60)`
(`src/error.rs:63-67`) — i.e. an explicit `None` becomes **60**.

| Variant | HTTP | `error` | `message` |
|---|---|---|---|
| `Unauthorized(m)` | 401 | `unauthorized` | `"unauthorized: {m}"` |
| `PaymentRequired(m)` | 402 | `payment_required` | `"payment required: {m}"` |
| `Forbidden(m)` | 403 | `forbidden` | `"forbidden: {m}"` |
| `NotFound(m)` | 404 | `not_found` | `"not found: {m}"` |
| `BadRequest(m)` | 400 | `bad_request` | `"bad request: {m}"` |
| `Conflict(m)` | 409 | `conflict` | `"conflict: {m}"` |
| `RateLimited(m, retry)` | 429 | `rate_limited` | `"rate limited: {m}"` + `Retry-After`/`X-RateLimit-Reset` |
| `InsufficientCredits` | 402 | `insufficient_credits` | `"insufficient credits"` |
| `Internal(detail)` | 500 | `internal` | **always** the literal `"internal error"`; `detail` is only logged (`src/error.rs:73-76`) |

The `message` prefix (`"bad request: "` etc.) comes from `thiserror` `#[error(...)]` attributes
(`src/error.rs:9-26`) and **is part of the wire string**. A TS port that returns the bare message
will fail every exact-match test.

Conversions that produce auth-visible errors:

- `jsonwebtoken::errors::Error` → `Unauthorized("invalid token")` — the JWT error kind is never
  echoed (`src/error.rs:107-112`). So a malformed/expired/wrong-signature JWT anywhere yields
  `401 {"error":"unauthorized","message":"unauthorized: invalid token"}`.
- `mongodb::error::Error` → `Internal("database error")` → wire `"internal error"`
  (`src/error.rs:100-105`).
- `reqwest::Error` → `Internal("upstream request failed")` (`src/error.rs:86-91`).
- `serde_json::Error` → `Internal("invalid json")` (`src/error.rs:93-98`).

---

## 5. JWT shape and claims

Source: `src/auth/jwt.rs:8-109`.

```
Claims {
  sub:   string,          // user _id (uuid v4 with dashes, from User::new)
  email: string,
  typ:   "access" | "refresh",
  iss:   string,          // cfg.jwt_issuer, default "livemorph" (config.rs:252-254)
  exp:   i64 (unix secs),
  iat:   i64 (unix secs),
  jti:   string,          // Uuid::new_v4().to_string() — WITH dashes
  aud:   string | absent, // product wire id; #[serde(default)]
  ver:   i64              // user.token_version; #[serde(default)] => 0 when absent
}
```

- Algorithm **HS256 only**, pinned on both encode and decode (`src/auth/jwt.rs:58`, `:71`, `:94`).
  Decode sets `algorithms = [HS256]` explicitly so the token's own `alg` header is never trusted.
- `leeway: 0` (`src/auth/jwt.rs:67`, `:90`) — **no clock-skew tolerance**.
- `validate_aud = false` (`src/auth/jwt.rs:75`, `:98`) because `jsonwebtoken` v11 rejects any token
  carrying `aud` when the validator has no audience set. Audience is enforced manually in the
  middleware (§13.1) and in `refresh` (§8.7).
- `set_issuer(&[cfg.jwt_issuer])` (`src/auth/jwt.rs:76`, `:99`) — **`iss` is validated**.
- `exp` is validated by default; `iat` is **not** validated.
- `decode_access` additionally requires `claims.typ == "access"` else
  `Unauthorized("expected access token")` (`src/auth/jwt.rs:82-84`).
- `decode_refresh` additionally requires `claims.typ == "refresh"` else
  `Unauthorized("expected refresh token")` (`src/auth/jwt.rs:105-107`).

`issue_pair_for(cfg, user_id, email, product, ver)` (`src/auth/jwt.rs:34-42`):

- access = `issue(..., "access", cfg.jwt_access_ttl_secs, product, ver)`
- refresh = `issue(..., "refresh", cfg.jwt_refresh_ttl_secs, product, ver)`
- `expires_in = cfg.jwt_access_ttl_secs` — **always the access TTL**, never the refresh TTL.
- Every issued token carries `aud: Some(product)` and `ver` (`src/auth/jwt.rs:54-55`).

Config defaults (`src/config.rs:234-254`): `JWT_ACCESS_TTL_SECS=900`,
`JWT_REFRESH_TTL_SECS=2_592_000` (30 d), `JWT_ISSUER="livemorph"`.
Validation: `jwt_secret.len() >= 32` in every env; access TTL `> 0` and `<= 86_400`;
refresh TTL `<= 31_536_000` and **strictly greater** than access TTL
(`src/config.rs:483-499`, `:644-646`).

---

## 6. Token hashing, peppering, and the OTP primitive module

### 6.1 `hash_token` — the one hash used for every server-side secret

`src/routes/auth.rs:1375-1385`:

```
hash_token(token) = lowercase_hex( HMAC-SHA256( key = otp_pepper(), msg = token.as_bytes() ) )
```

Output is **64 lowercase hex chars**. It is the *same construction* as `hash_otp`
(`src/auth/otp.rs:36-43`). It is used for: refresh-token rows, password-reset-token rows, OTP
`code_hash`, and (outside auth) license-key / credit-key `key_hash` (`src/db/mod.rs:158`).

### 6.2 Pepper resolution

`src/auth/otp.rs:10-26`:

- Env `OTP_PEPPER` is used **only if `len >= 16`** (byte length of the Rust `String`).
- Otherwise a process-global `LazyLock` falls back to the constant
  `b"livemorph-dev-otp-pepper-not-for-production"` and logs a warning. Resolved **once per process**.
- Production gates (`src/config.rs:717-724`): `OTP_PEPPER` must be set with `len >= 16` **and** must
  not equal the shipped dev fallback, else boot fails.

### 6.3 OTP generation and verification

- `generate_otp(len)` (`src/auth/otp.rs:28-34`): clamps `len` to `6..=12`, returns that many
  ASCII decimal digits via `rand`. `OTP_LENGTH` config is also validated to `6..=12`
  (`src/config.rs:450-452`), default `8` (`src/config.rs:240-242`).
- `hash_otp(code)` = same HMAC construction (`src/auth/otp.rs:36-43`).
- `verify_otp(code, hash)` (`src/auth/otp.rs:45-54`): recomputes the hash, and if the two strings
  differ in **length** runs a dummy constant-time compare and returns `false`; otherwise
  `subtle::ConstantTimeEq` on the bytes. Constant-time by construction.

### 6.4 Email validation (`validate_email`)

`src/auth/otp.rs:56-95`. Input is `trim().to_lowercase()`d first, so **validation and the stored
value are always lowercase**. Rejection reasons all collapse to `BadRequest("invalid email")`:

1. length `< 5` or `> 254`;
2. any char that `is_control()` or `!is_ascii()` (blocks `\n`, `\r`, `\t`, non-ASCII domains);
3. contains `' '` or `".."`, or starts/ends with `'.'`;
4. not exactly one `@`-split (`split_once('@')`), or empty local, or empty domain;
5. domain lacks `'.'`, or starts/ends with `'.'`, or starts/ends with `'-'`;
6. local part contains any char outside `[A-Za-z0-9._%+-]`;
7. domain contains any char outside `[A-Za-z0-9.-]`.

Note `split_once('@')` means a second `@` lands in the *domain* and is then rejected by rule 7.

Unit tests pinning this: `src/auth/otp.rs:116-136` (including `"a@exa\nmple.com"`,
`"a@exämple.com"`, `"a@-ex.com"`, `"a@ex.com-"`).

### 6.5 bcrypt and the 72-byte guard

- `hash_password` (`src/auth/password.rs:3-10`): rejects `plain.len() > 72` with
  `BadRequest("password too long (max 72 bytes)")`, then `bcrypt::hash(plain, 12)` — **cost 12**.
  Any bcrypt failure → `Internal("hash: {e}")`.
- `verify_password` (`src/auth/password.rs:12-14`): `bcrypt::verify`, errors map to
  `Internal("verify: {e}")`. **bcrypt errors on malformed hashes** — this is why login uses a real
  dummy hash (§8.6). Pinned by `malformed_hash_is_an_error_not_a_false`
  (`src/auth/password.rs:27-34`).
- Cost 12 is ~250 ms of CPU and is **always** dispatched off the async worker via
  `web::block` (`src/routes/auth.rs:262`, `:692`, `:782`).

### 6.6 The two DIFFERENT 72-byte guard messages — do not normalise

There are three independent length guards, with two different strings and two different casings:

| Site | File:line | Condition | Exact message |
|---|---|---|---|
| `register` | `src/routes/auth.rs:666-670` | `len < 8 \|\| len > 72` | `password must be 8 to 72 bytes` |
| `password_reset_complete` | `src/routes/auth.rs:212-216` | `len < 8 \|\| len > 72` | `Password must be 8 to 72 bytes.` |
| `hash_password` (defence in depth) | `src/auth/password.rs:6-8` | `len > 72` | `password too long (max 72 bytes)` |

The register message is **lowercase and has no full stop**; the reset message is **capitalised and
ends with a full stop**. `len` is Rust `String::len()` = **UTF-8 byte count**, not code points.

---

## 7. The 18 auth routes — complete inventory

Handlers in declaration order, with the group they are registered in. "Auth" = what the handler
itself enforces (`N` = none, `Y` = requires `AuthUser` in extensions).

| # | Method | Wire path | Handler | File:line | Group | Auth | Success |
|---|---|---|---|---|---|---|---|
| 1 | POST | `/api/v1/auth/password-reset-request` | `password_reset_request` | `auth.rs:105-189` | public | N | 200 |
| 2 | POST | `/api/v1/auth/password-reset` | `password_reset_complete` | `auth.rs:191-311` | public | N | 200 |
| 3 | POST | `/api/v1/auth/otp/request` | `request_otp` | `auth.rs:450-534` | public | N | 200 |
| 4 | POST | `/api/v1/auth/otp/verify` | `verify_otp_login` | `auth.rs:536-642` | public | N | 200 |
| 5 | POST | `/api/v1/auth/register` | `register_password` | `auth.rs:644-737` | public | N | **201** |
| 6 | POST | `/api/v1/auth/login` | `login_password` | `auth.rs:739-826` | public | N | 200 |
| 7 | POST | `/api/v1/auth/refresh` | `refresh` | `auth.rs:828-993` | public | N | 200 |
| 8 | GET | `/api/v1/auth/me` | `me` | `auth.rs:995-1017` | protected | Y | 200 |
| 9 | POST | `/api/v1/auth/logout` | `logout` | `auth.rs:1019-1048` | protected | **N** | 200 |
| 10 | POST | `/api/v1/auth/logout_all` | `logout_all` | `auth.rs:1050-1071` | protected | Y | 200 |
| 11 | POST | `/api/v1/auth/export` | `export_data` | `auth.rs:1074-1135` | protected | Y | 200 |
| 12 | POST | `/api/v1/auth/delete_account` | `delete_account` | `auth.rs:1187-1296` | protected | Y | 200 |
| 13 | POST | `/api/v1/auth/clear` | `clear_session` | `auth.rs:1298-1318` | protected | Y | 200 |
| 14 | GET | `/api/v1/auth/oauth/google/start` | `oauth_google_start` | `auth.rs:1414-1458` | public | N | 200 |
| 15 | GET | `/api/v1/auth/oauth/google/callback` | `oauth_google_callback` | `auth.rs:1467-1650` | public | N | 200 (HTML) |
| 16 | GET | `/api/v1/auth/oauth/google/poll` | `oauth_google_poll` | `auth.rs:1653-1682` | public | N | 200 |
| 17 | POST | `/api/v1/auth/oauth/google/exchange` | `oauth_google_exchange` | `auth.rs:1694-1776` | public | N | 200 |
| 18 | GET | `/api/v1/auth/oauth/google/status` | `oauth_google_status` | `auth.rs:1778-1784` | public | N | 200 |

`require_user` failure is always `401 {"error":"unauthorized","message":"unauthorized: not authenticated"}`
(`src/auth/middleware.rs:221-226`).

### 7.1 The shared token-pair response body (`AuthResponse`)

`src/routes/auth.rs:313-319`:

```json
{ "access_token": "<jwt>", "refresh_token": "<jwt>", "expires_in": 900, "user": <UserPublic> }
```

`UserPublic` (`src/models/user.rs:121-133`) is exactly:

```json
{ "id": "...", "email": "...", "display_name": "...", "credit_balance": 0.0,
  "bonus_balance": 100.0, "tier": "free", "product": "livemorph", "plan": "..." }
```

`plan` is `Option<String>` and is **omitted entirely** when `None`
(`#[serde(skip_serializing_if = "Option::is_none")]`). `product` is always present.
`password_hash`, `google_sub`, `device_id`, `token_version`, `is_active`, timestamps,
`referral_*`, `access_key_hash`, `active_sessions` are **never** in `UserPublic`.

---

## 8. Route-by-route behavioural specification

### 8.1 `POST /api/v1/auth/password-reset-request` — `auth.rs:105-189`

No auth. Body type `ResetRequestBody` (`auth.rs:91-94`): `{"email": string}`.

Exact order of operations:

1. `product = ProductId::from_request(&req)` (`:112`), `ip = client_ip(&req)` (`:113`).
2. Rate limit **before** email validation (`:114-124`): key `ip`, action `"password-reset"`,
   `max = cfg.auth_max_attempts`, `window = cfg.auth_lockout_secs.max(1)`.
   On rejection: `429`, message
   `"too many password reset attempts — try again in {n} seconds"` (em-dash U+2014),
   `retry = Some(n)`.
3. `validate_email(&body.email)?` → `400 invalid email` (`:125`).
4. `email = body.email.trim().to_lowercase()` (`:126`).
5. Per-email throttle (`:129-139`): key `"password-reset:{email}"`, action
   `"password-reset-email"`, `max = 5`, `window = 3600`. On rejection: `429`,
   `"too many password reset attempts for this email — try again later"`, `retry = Some(3600)`.
6. If `cfg.is_production() && cfg.smtp_host.is_none()` → `500`
   `"password reset delivery is not configured"` (`:140-142`). *Checked for every address, so it is
   not an existence oracle.*
7. Existence check (`:144-153`). **If the email is not found, returns the identical 200 body as
   success** — no token is created and no mail is sent.
8. Token creation (`:154-166`): `token = Uuid::new_v4().to_string().replace('-', "")`
   → **32 lowercase hex chars**. `token_hash = hash_token(token)`. Insert into the product's
   `password_reset_tokens`:
   ```json
   { "_id": <new_id()>, "email": <lowercased>, "product": <wire id>,
     "token_hash": <64 hex>, "consumed": false,
     "created_at": BSON DateTime, "expires_at": now + 30 minutes }
   ```
   Note `expires_at` is stored as a **`bson::DateTime`** for `created_at` but a **`chrono::DateTime`**
   for `expires_at` (`:163` vs `:164`) — both serialise to BSON UTC datetime, so this is cosmetic.
9. Logging (`:167-170`): the raw token is **never logged**. If `cfg.log_otp_codes` is true it logs
   only `"password reset token issued (log_otp_codes enabled)"` keyed by email. **[DEVIATION]** this
   is why `tests/integration_tests.sh:162` can never find a token (§17.3).
10. Mail send (`:171-184`). On success: nothing. On error:
    - if `cfg.is_production() && cfg.smtp_host.is_some()` → log error, return `500`
      `"email delivery failed"`;
    - else log a warning and continue (dev/no-SMTP keeps the 200).
11. Success `200`:
    ```json
    { "ok": true, "message": "If your email is registered, a reset link has been sent." }
    ```
    Identical for the not-found branch (`:148-153`) and the sent branch (`:185-188`).

Error surface: `400 invalid email`; `429` ×2 as above; `500` ×2 as above.

### 8.2 `POST /api/v1/auth/password-reset` — `auth.rs:191-311`

No auth. Body type `ResetCompleteBody` (`auth.rs:96-103`):
`{"token": string, "password": string, "email"?: string}`. **`email` is accepted and completely
ignored** (the struct is `#[allow(dead_code)]`; the email is re-read from the token row at `:233`).

Order of operations:

1. `product = ProductId::from_request(&req)` (`:197`).
2. Rate limit (`:198-204`): key `ip`, action `"password-reset-complete"`, `max = 30`, `window = 60`.
   On rejection `429 "too many attempts — try again in 60 seconds"` with **`retry = None`**
   → wire `Retry-After: 60`.
3. `token = body.token.trim()`; if `token.len() < 16` → `400 "Reset token is missing."` (`:205-208`).
4. Password byte guard (`:212-216`): `len < 8 || len > 72` → `400 "Password must be 8 to 72 bytes."`
   (capital P, full stop).
5. `th = hash_token(token)`; `find_one_and_update` **CAS consume** (`:221-232`) with filter
   ```json
   { "token_hash": th, "product": <wire id>, "consumed": false,
     "expires_at": { "$gt": <now> } }
   ```
   and update `{ "$set": { "consumed": true, "consumed_at": <now> } }`.
   No match → `400 "Reset token is invalid or expired."`
6. `email = consumed.get_str("email").unwrap_or("").to_string()` (`:233`) — empty string if absent.
7. `token_id = consumed["_id"]`. Load the user by email (`:237-259`):
   - found → continue;
   - `Ok(None)` → **restore** the token (`consumed=false`, `$unset consumed_at` by `_id`) and return
     `404 "user"`;
   - `Err(e)` → restore the token, return the mapped error (500).
8. bcrypt on a blocking thread (`:260-282`). On `Ok(Err(e))` (the 72-byte guard inside
   `hash_password`) or on a join error, **restore** the token and return the error.
9. Password write (`:283-298`): `{"$set": {"password_hash": <hash>, "updated_at": now},
   "$inc": {"token_version": 1}}` on `_id`. On DB error, restore the token and return.
10. `invalidate_user_active(product, user.id)` (`:301`) so revocation is immediate, not after the
    10 s cache TTL.
11. `refresh_store(product).delete_many({"user_id": user.id})` — **all refresh sessions for that
    product are revoked** (`:303-305`).
12. `audit(db, user.id, "password_reset", None)` (`:306`).
13. `200 {"ok": true, "message": "Password reset successfully. Please sign in."}`.

**Consume-on-success-only invariant:** the CAS flag is flipped before the bcrypt work but is rolled
back by an explicit compensating `update_one` on *every* failure path after it. A concurrent second
request between the flip and the rollback sees "invalid or expired". This is intentional and tested.

### 8.3 `POST /api/v1/auth/otp/request` — `auth.rs:450-534`

No auth. Body type `EmailBody` (`auth.rs:44-47`): `{"email": string}`.

Order of operations — **[DEVIATION] differs from password-reset-request**:

1. `validate_email(&body.email)?` runs **first** (`:457`), *before* any rate limit. So an invalid
   email is a 400 even under a flood, and invalid-email floods do not consume the bucket.
2. `email = trim().to_lowercase()` (`:458`); `product`, `ip`.
3. IP rate limit (`:463-465`): key `ip`, action `"otp-request"`, `max = 10`, `window = 60`.
   Rejection: `429 "too many OTP requests"`, `retry = None` → `Retry-After: 60`.
4. Per-email throttle (`:470-473`): key `"otp-request:{email}"`, action `"otp-request-email"`,
   `max = 5`, `window = 3600`. Rejection: `429 "too many OTP requests for this email — try again later"`,
   `retry = Some(3600)`.
5. If `cfg.is_production() && cfg.smtp_host.is_none()` → `500 "OTP delivery is not configured"`
   (`:477-479`). This check **precedes challenge creation**.
6. Invalidate prior challenges (`:481-487`): `update_many({email, product, consumed:false},
   {"$set": {"consumed": true}})`. Errors are swallowed (`let _ =`). **Only the newest code ever works.**
7. Create the challenge (`:489-501`):
   ```json
   OtpChallenge {
     "_id": <new_id()>,               // uuid v4 WITH dashes
     "email": <lowercased>,
     "product": <wire id>,            // serde default "livemorph" if absent
     "code_hash": <hash_otp(code)>,   // 64 hex
     "attempts": 0,
     "max_attempts": cfg.auth_max_attempts,   // default 5
     "expires_at": now + cfg.otp_ttl_secs,    // default 600 s
     "created_at": now,
     "consumed": false
   }
   ```
8. Logging (`:503-510`): if `cfg.log_otp_codes`, logs the plaintext code with
   `"OTP issued (code logged via LOG_OTP_CODES)"`; otherwise logs `"OTP issued (code not logged)"`.
   Boot refuses `LOG_OTP_CODES=true` in production (`src/main.rs:80-82`, `src/config.rs:659-661`).
9. Mail (`:512-525`). Production + SMTP configured + send failure → `500 "OTP delivery failed"`.
   Otherwise non-fatal warning.
10. Success `200`:
    ```json
    { "ok": true, "email": "<lowercased>", "expires_in": 600,
      "code_length": 8, "message": "If the email is valid, a code has been sent" }
    ```
    `expires_in` is `cfg.otp_ttl_secs`; `code_length` is `cfg.otp_length`.

Error surface: `400 invalid email`; `429` ×2; `500` ×2.

### 8.4 `POST /api/v1/auth/otp/verify` — `auth.rs:536-642`

No auth. Body type `VerifyBody` (`auth.rs:49-55`):
`{"email": string, "code": string, "device_id"?: string}`.

1. `product`, `ip` (`:543-544`).
2. IP rate limit **before** email validation (`:545-547`): key `ip`, action `"otp-verify"`,
   `max = 20`, `window = 60`. Rejection: `429 "too many OTP attempts"`, retry `None` → 60.
3. `validate_email` → `400 invalid email` (`:548`).
4. `email = trim().to_lowercase()`, `code = trim()` (`:549-550`).
5. Shape check (`:551-556`): `code.len() != cfg.otp_length` **or** any non-ASCII-digit →
   `400 "enter the full {n}-digit code"` where `n = cfg.otp_length` (e.g. `"enter the full 8-digit code"`).
   `len` here is the Rust string byte length, which for ASCII digits equals the digit count.
6. Challenge lookup (`:558-570`): `find_one({email, product, consumed:false,
   expires_at: {$gt: now}}).sort({"created_at": -1})`. None →
   `400 "code expired or not found — request a new one"`.
7. Wrong code (`:572-587`): atomic
   `update_one({"_id": challenge.id, "attempts": {"$lt": challenge.max_attempts}},
   {"$inc": {"attempts": 1}})`.
   - `matched_count == 0` (already at cap) → `429 "too many invalid attempts"`, retry `None`.
   - else → `400 "invalid code"`.
8. Correct code but already at cap (`:588-590`): `challenge.attempts >= challenge.max_attempts` →
   `429 "too many invalid attempts"`.
9. Atomic consume (`:592-605`): `update_one({"_id", consumed:false, attempts:{$lt:max},
   expires_at:{$gt:now}}, {"$set": {"consumed": true}})`. `matched_count == 0` →
   `400 "code already used — request a new one"`.
10. `upsert_user_by_email(&db, &cfg, &email, None, product)` (`:607`) — **passwordless signup**: an
    unknown email creates a `User` with `signup_bonus_credits`, **no password**, and the
    `signup_bonus` ledger row (§15). A `Conflict` is impossible here; duplicate-key races are
    resolved by re-reading the winner (§8.19).
11. `!user.is_active` → `403 "account deactivated"` (`:608-610`).
12. **Sticky device bind** (`:611-630`): if `body.device_id` trims non-empty **and**
    `user.device_id.is_none()`, then `update_one({"_id": user.id, "$or": [{"device_id":
    {"$exists": false}}, {"device_id": null}]}, {"$set": {"device_id": did,
    "last_login_at": now}})`. If matched, the in-memory user is updated. A later different
    `device_id` **never rebinds**.
13. Issue pair with `product = ProductId::from_request(&req).as_str()` (re-derived, `:631-633`) and
    `ver = user.token_version`; `store_refresh_for` (`:634`).
14. `200` `AuthResponse`.

Error surface: `400 invalid email`, `400 enter the full N-digit code`, `400 code expired or not
found — request a new one`, `400 invalid code`, `400 code already used — request a new one`,
`403 account deactivated`, `429 too many OTP attempts`, `429 too many invalid attempts`.

**[DEVIATION]** the OTP `429 "too many invalid attempts"` is *per account/per challenge*
(`max_attempts`), not per IP — a distinct control from the rate limiter, and it returns 429 rather
than 401. Reproduce both.

### 8.5 `POST /api/v1/auth/register` — `auth.rs:644-737`

No auth. Body type `PasswordRegister` (`auth.rs:57-76`), `#[allow(dead_code)]`:

```
{ "email": string, "password": string,
  "display_name"?: string, "name"?: string, "phone"?: string,
  "referral_code"?: string, "ref_code"?: string,
  "accepted_terms"?: boolean, "device_id"?: string }
```

**[DEVIATION]** `phone` is parsed and then **never used** — it is not stored on `User`.
`display_name` wins over `name` (`body.display_name.clone().or_else(|| body.name.clone())`,
`:687`).

1. `product`, `ip` (`:651-652`).
2. Rate limit (`:653-663`): key `ip`, action `"register"`, `max = cfg.auth_max_attempts`,
   `window = cfg.auth_lockout_secs.max(1)`. Rejection: `429`
   `"too many registration attempts — try again in {n} seconds"`, `retry = Some(n)`.
3. `validate_email` → `400 invalid email` (`:664`).
4. Password guard (`:665-670`): `len < 8 || len > 72` → `400 "password must be 8 to 72 bytes"`
   (**lowercase, no full stop**).
5. Terms (`:671-676`): `body.accepted_terms != Some(true)` →
   `400 "You must accept the Terms & Conditions to continue."` — note the `&`. A missing field is
   **not** consent; `false` and absent are the same rejection.
6. `email = trim().to_lowercase()` (`:677`).
7. Duplicate pre-check (`:678-684`): any existing row with that email → `409 "email already registered"`.
8. `User::new(email, display_name_or_name, cfg.signup_bonus_credits)`; `user.product = product.as_str()`
   (`:685-690`). `User::new` (`src/models/user.rs:57-87`) sets:
   `_id = Uuid::new_v4().to_string()` (**with dashes**), `email` lowercased again,
   `password_hash = None`, `google_sub = None`, `display_name` = name or the email local-part,
   `credit_balance = 0.0`, `bonus_balance = signup_bonus`, `tier = "free"`, `product = "livemorph"`
   (overwritten next line), `referral_code = Some(code_for_email(email))`,
   `is_active = true`, `token_version = 0`, `active_sessions = 0`, timestamps = now.
   `code_for_email` (`src/routes/referral.rs:35-47`) is random, **not** derived from the email:
   prefix `"LM"` + 16 chars from `ABCDEFGHJKLMNPQRSTUVWXYZ23456789` (no `I/O/0/1`).
9. bcrypt via `web::block` (`:691-693`); join error → `500 "blocking: {e}"`.
10. `device_id` (`:694-699`): if provided non-empty → **set unconditionally** (a brand-new user has
    no binding to protect).
11. Referral (`:700-705`): first of `referral_code`, `ref_code`; `trim().to_uppercase()`; if
    non-empty → `user.referred_by = Some(code)`. **[DEVIATION]** the referrer is never looked up,
    validated, or credited here — the value is stored verbatim.
12. Insert (`:706-713`). On `e.to_string().contains("E11000")` → `409 "email already registered"`
    (concurrent duplicate); any other error → `500`.
13. Signup-bonus ledger (`:714-726`) **if `cfg.signup_bonus_credits > 0.0`**:
    ```json
    { "_id": new_id(), "user_id": <id>, "delta": <bonus>,
      "balance_after": user.total_credits(), "kind": "signup_bonus",
      "ref_id": null, "note": "welcome bonus", "created_at": now }
    ```
    `total_credits()` = `credit_balance + bonus_balance` (`src/models/user.rs:89-91`).
14. Issue pair + `store_refresh_for` (`:727-730`).
15. **`201 Created`** with `AuthResponse` (`:731-736`) — the only 201 in the auth surface.

Error surface: `400 invalid email`, `400 password must be 8 to 72 bytes`,
`400 You must accept the Terms & Conditions to continue.`, `409 email already registered` (×2 paths),
`429 too many registration attempts — try again in N seconds`, `500`.

### 8.6 `POST /api/v1/auth/login` — `auth.rs:739-826`

No auth. Body type `PasswordLogin` (`auth.rs:78-84`):
`{"email": string, "password": string, "device_id"?: string}`.

1. `product`, `ip` (`:746-747`).
2. Rate limit (`:748-758`): key `ip`, action `"login"`, `max = cfg.auth_max_attempts`,
   `window = cfg.auth_lockout_secs.max(1)`. Rejection: `429 "too many login attempts — try again in
   {n} seconds"`, `retry = Some(n)`.
3. `validate_email` → `400 invalid email` (`:759`).
4. `email = trim().to_lowercase()` (`:760`).
5. `DUMMY_HASH`: a process-wide `LazyLock<String>` = `bcrypt::hash(Uuid::new_v4().to_string(), 12)`,
   with `.expect("bcrypt dummy hash must build")` (`:767-770`). It **must** be a real bcrypt hash:
   a syntactically invalid dummy makes `bcrypt::verify` return `Err`, which would surface as a 500
   instead of a 401 (`:764-766` comment; pinned by `src/auth/password.rs:27-34`).
6. `find_password_login_user` (`:369-396`): reads the **raw BSON document** from the product's
   `users` collection, backfills only the *missing* fields
   `display_name, credit_balance, bonus_balance, tier, is_active, created_at, updated_at` from a
   `User::new(...)` template, then writes them back with an aggregation-pipeline update using
   `{"$set": {field: {"$ifNull": ["$field", <default>]}}}` — so a concurrently-written value is
   never clobbered by a stale snapshot. A document with no `_id` → `500 "legacy user missing id"`.
7. Hash selection (`:772-779`): for an existing user without a password → `DUMMY_HASH`; for a
   missing user → `DUMMY_HASH`. `exists` and `active` are captured.
8. **bcrypt verify is always paid**, on a blocking thread (`:780-782`); join error →
   `500 "blocking: {e}"`.
9. Single rejection (`:783-785`): `!password_ok || !exists || !active || (user has no
   password_hash)` → `401 "invalid credentials"`. Identical response for unknown user, OTP-only
   account, wrong password, and disabled account.
10. `last_login_at` is updated **unconditionally on every successful login**
    (`{"$set": {"last_login_at": now}}`, `:787-794`) — deliberately a separate write from the
    device bind so a bound device cannot skip it.
11. Sticky device bind (`:795-810`): same `$or`-guarded filter as OTP verify; **no** matched_count
    check and no in-memory update (the user is re-read at step 13).
12. Issue pair + `store_refresh_for` (`:811-814`).
13. Re-read the user (`:815-819`) so `public_view()` reflects a just-bound `device_id`; falls back to
    the pre-write value if the read fails.
14. `200` `AuthResponse`.

Error surface: `400 invalid email`, `401 invalid credentials`,
`429 too many login attempts — try again in N seconds`, `500`.

### 8.7 `POST /api/v1/auth/refresh` — `auth.rs:828-993`

No auth header required; the refresh JWT is the credential. Body type `RefreshBody`
(`auth.rs:86-89`): `{"refresh_token": string}`.

Exact order — **order is load-bearing** for the cross-product contract:

1. IP rate limit (`:835-840`): key `ip`, action `"auth-refresh"`, `max = 30`, `window = 60`.
   Rejection: `429 "too many refresh attempts"`, retry `None` → 60.
2. `claims = decode_refresh(&cfg, &body.refresh_token)?` (`:842`). All decode failures →
   `401 "invalid token"`; `typ != "refresh"` → `401 "expected refresh token"`.
3. `req_product = ProductId::from_request(&req)` (`:843`).
4. **Early explicit-aud mismatch** (`:846-853`): if `claims.aud` is `Some(a)` and
   `a != req_product.as_str()` → `401 "token product mismatch"`. This happens **before any DB
   touch**, so a cross-product attempt cannot trip reuse revocation.
5. `th = hash_token(&body.refresh_token)`; `token_filter = {"token_hash": th}` (`:854-855`).
6. Locate **without consuming** (`:857-872`): probe `livemorph.refresh_tokens` first; only if absent
   probe `secondary.refresh_tokens`. Legacy aud-less tokens are located purely by store.
7. **Neither store has it** (`:873-892`): `delete_many({"user_id": claims.sub})` in the
   **request product's** store, `audit(sub, "refresh_reuse_detected")`, then
   `401 "refresh token revoked — sign in again"`.
   **[DEVIATION]** this is an unauthenticated endpoint that deletes sessions by `sub` taken from an
   attacker-supplied (but signature-valid) token; a forged-but-signed token is not possible, but a
   legitimately-signed *stale* token does trigger a full per-product session wipe for that user.
8. Compute `expected_aud`: `secondary_id()` if the row lived in the secondary store, else the
   literal `"livemorph"` (`:894-898`).
9. Guard (`:899-907`): `req_product.as_str() != expected_aud`
   **or** (`claims.aud` is `Some` and differs from `expected_aud`) → `401 "token product mismatch"`.
   An **aud-less legacy token passes this guard** and is upgraded below.
10. Atomic claim (`:909-936`): `find_one_and_delete(token_filter)` **in the located store only**.
    `None` (lost the race) → same revoke-`sub`-rows + `audit("refresh_reuse_detected")` +
    `401 "refresh token revoked — sign in again"`.
11. Load the user from the store the token came from (`:938-952`): `401 "user gone"` if absent.
12. `!user.is_active` → `403 "account disabled"` (`:953-955`).
    **[DEVIATION]** verbatim mismatch with the OTP/OAuth paths, which say `"account deactivated"`.
13. Revocation (`:956-966`): if `claims.ver != user.token_version`, delete all of that user's refresh
    rows **in the token's product store**, then `401 "token revoked"`.
14. Issue a new pair with `product = expected_aud` and `ver = user.token_version` (`:967-971`) —
    this is where an aud-less legacy token is **upgraded** to a carrying-aud token.
15. Persist the rotated refresh token (`:972-985`):
    - secondary: inline `insert_one({"_id": new_id(), "user_id", "token_hash",
      "created_at"})`;
    - primary: `store_refresh(...)` (§8.19) which inserts `{"user_id", "token_hash", "created_at"}`
      with **no explicit `_id`** (Mongo assigns an `ObjectId`).
16. `audit(user.id, "token_refreshed", None)` (`:986`).
17. `200` `AuthResponse` (fields from the freshly loaded user).

Error surface: `401 invalid token`, `401 expected refresh token`, `401 token product mismatch` (×2),
`401 refresh token revoked — sign in again` (×2), `401 user gone`, `401 token revoked`,
`403 account disabled`, `429 too many refresh attempts`.

### 8.8 `GET /api/v1/auth/me` — `auth.rs:995-1017`

Requires `AuthUser` in extensions; absent → `401 "not authenticated"` (`:997-1001`).
`product = ProductId::from_request(&req)`; loads `_id == auth.user_id` from that product's users
collection; missing → `404 "user"` (`:1015`).

**Success `200` is the bare `UserPublic` object — not wrapped** (`:1016`):

```json
{ "id": "...", "email": "...", "display_name": "...", "credit_balance": 0.0,
  "bonus_balance": 100.0, "tier": "free", "product": "livemorph" }
```

No rate limit. No `Cache-Control` beyond the global `DefaultHeaders`.

### 8.9 `POST /api/v1/auth/logout` — `auth.rs:1019-1048`

**Requires no authentication at all**, despite living in the protected group
(`:1025-1027` comment states this explicitly). Body `RefreshBody`.

1. IP rate limit (`:1028-1031`): key `ip`, action `"logout"`, `max = 30`, `window = 60`.
   Rejection: `429 "too many logout attempts"`, retry `None` → 60.
2. `body.refresh_token.trim().len() < 16` → `400 "invalid refresh token"` (`:1032-1034`).
3. `th = hash_token(&body.refresh_token)`.
4. `delete_one({"token_hash": th})` in **both** refresh stores, primary first then secondary
   (`:1036-1042`). Errors on either delete propagate as 500.
5. `200 {"ok": true}` (`:1047`).

**`logout` deliberately does NOT bump `token_version`** (`:1043-1046`): a single-device logout must
not kill access tokens on the user's other devices. This device's access token simply lives out its
remaining `JWT_ACCESS_TTL_SECS`. `logout_all` is the all-devices kill switch.

No audit row is written.

### 8.10 `POST /api/v1/auth/logout_all` — `auth.rs:1050-1071`

Requires `AuthUser`; absent → `401 "not authenticated"`.

1. `product = ProductId::from_request(&req)` (`:1059`).
2. `refresh_store(product).delete_many({"user_id": auth.user_id})` (`:1060-1062`).
3. `user_store(product).update_one({"_id": auth.user_id}, {"$inc": {"token_version": 1}})` (`:1064-1067`).
4. `invalidate_user_active(product, auth.user_id)` (`:1068`).
5. `audit(auth.user_id, "logout_all", None)` (`:1069`).
6. `200 {"ok": true}`.

Touches **only** the caller's product store — never the sibling product (`:1057-1058` comment).

### 8.11 `POST /api/v1/auth/export` — `auth.rs:1074-1135`

Requires `AuthUser`; absent → `401 "not authenticated"`. No body read.
GDPR-style export, product-scoped.

1. `user = user_store(product).find_one({"_id": auth.user_id})` → missing → `404 "user"` (`:1082-1085`).
2. Ledger: `ledger_store(product).find({"user_id": auth.user_id})`, iterated, **hard cap 500**;
   overflow sets `ledger_truncated = true` and breaks (`:1087-1104`). Each entry:
   ```json
   { "id": ..., "delta": ..., "kind": ..., "note": ..., "created_at": <BSON datetime> }
   ```
   `ref_id` and `balance_after` are **not** exported.
3. Sessions: collection is `sessions_secondary()` for Secondary and the raw
   `"morph_sessions"` collection for LiveMorph (`:1107-1112`); `find({"user_id"})`, **hard cap 200**;
   each entry:
   ```json
   { "id": <_id as str or "">, "status": <str or "">,
     "started_at": <raw>, "ended_at": <raw> }
   ```
   Missing fields degrade to `""` / BSON null rather than erroring.
4. `audit(auth.user_id, "data_export", None)` (`:1126`).
5. `200`:
   ```json
   { "user": <UserPublic>, "ledger": [...], "ledger_truncated": false,
     "sessions": [...], "sessions_truncated": false,
     "exported_at": "<RFC3339 string>" }
   ```

### 8.12 `POST /api/v1/auth/delete_account` — `auth.rs:1187-1296`

Requires `AuthUser`; absent → `401 "not authenticated"`. No body, no confirmation field.
Soft delete: deactivate + anonymise + purge.

1. `user_email = user_store(product).find_one({"_id"}).map(|u| u.email)` (`:1196-1199`) — `None` if
   the row is already gone (the flow still proceeds).
2. **Read OAuth linkage before anonymisation** (`:1201-1216`): query
   `oauth_tickets` in the product store with
   `{"$or": [{"user_id": auth.user_id}, {"email": user_email}]}` and collect every document.
   `oauth_cleanup_links` (`:1168-1185`) extracts, sorts and dedups:
   `ticket_ids` = each ticket `_id`; `state_verifiers` = each ticket `verifier` (non-empty only).
3. `anon = format!("deleted+{}@invalid.local", auth.user_id)` (`:1218`).
4. Apply the tombstone (`:1219-1224`), defined by `account_tombstone_update(anon)`
   (`:1140-1157`):
   ```
   $set:   email = anon
           display_name = "Deleted User"
           password_hash = null
           is_active = false
           active_sessions = 0
           token_version = 999_999
           credit_balance = 0.0
           bonus_balance = 0.0
           updated_at = now
   $unset: google_sub
   ```
   `$unset: {"google_sub": ""}` — removal, not `null`, so the partial unique index
   `{"google_sub": {"$type": "string"}}` is satisfied *and* no OAuth identifier is retained.
   **[DEVIATION]** the tombstone leaves `device_id`, `plan`, `access_key_hash`, `referral_code`,
   `referred_by`, `referral_earned`, `tier` and `phone` untouched.
   Pinned by `deletion_tombstone_clears_google_subject_and_preserves_revocation`
   (`tests/confirmed_defect_regressions.rs:140-155`).
5. `invalidate_user_active(product, auth.user_id)` (`:1228`).
6. OAuth linkage purge (`:1241-1250`):
   `oauth_results.delete_many({"ticket": {"$in": ticket_ids}})` and
   `oauth_states.delete_many({"verifier": {"$in": state_verifiers}})` — both in the caller's product
   store, both best-effort.
7. **Purge macro** (`:1233-1240`): for each collection, `delete_many({"user_id": uid})` then, if the
   email was known, `delete_many({"email": <original email>})`. Both best-effort (`let _ =`).
8. Purge sets — **the branches differ**:

   **Secondary branch** (`:1251-1273`):
   `sessions_secondary`, `otps_secondary`, `password_reset_tokens_secondary`, `ledger_secondary`,
   `refresh_tokens_secondary`, `secondary.user_characters`, `credit_keys_secondary`,
   **`access_keys_secondary`**, `payment_orders_secondary`, `secondary.oauth_states`,
   `secondary.oauth_tickets`, `secondary.oauth_results`, `secondary.support_tickets`,
   `secondary.creator_payouts`, `secondary.background_selections`, and finally
   `secondary.characters` with a **`user_id`-only** `delete_many` (no email variant).

   **LiveMorph branch** (`:1274-1290`):
   `sessions` (= `morph_sessions`), `otps`, `password_reset_tokens`, `ledger`, `refresh_tokens`,
   `user_characters`, `credit_keys`, `livemorph.payment_orders`, `livemorph.oauth_states`,
   `livemorph.oauth_tickets`, `livemorph.oauth_results`, `livemorph.support_tickets`,
   `livemorph.creator_payouts`, `livemorph.background_selections`, and
   `livemorph.characters` with a `user_id`-only delete.

   **[DEVIATION]** **`access_keys` is purged only in the Secondary branch.** This is correct, not a
   bug: there is no `access_keys` accessor or collection in the primary DB at all
   (`src/db/mod.rs:67` is the only `access_keys` accessor and it targets `db_secondary`). Pinned by
   `secondary_account_deletion_purges_only_owned_access_keys`
   (`tests/auth_realtime_remediations.rs:476-535`), which asserts the deleted user's keys are gone
   and an unrelated user's key survives.

9. `audit_log` purge (`:1292-1293`): `delete_many({"user_id": uid})` and (via the macro) also by
   email, **in the primary DB for both products** — the audit log is shared. This runs **before**
   the new audit row.
10. `audit(auth.user_id, "account_deleted", None)` (`:1294`) — written *after* the purge, so it
    survives. **[DEVIATION]** a second deletion attempt therefore leaves exactly one audit row per
    deletion but wipes the history of the first.
11. `200 {"ok": true}`.

There is **no** confirmation token, password re-entry, or grace period. There is **no**
reactivation path — `grep -rn "reactivate|restore_account"` over `src/` returns nothing.

### 8.13 `POST /api/v1/auth/clear` — `auth.rs:1298-1318`

Requires `AuthUser` via `require_user(&req)?` (`:1300`) → `401 "not authenticated"`.

1. `refresh_store(product).delete_many({"user_id": auth.user_id})` (`:1304-1306`).
2. `user_store(product).update_one({"_id"}, {"$inc": {"token_version": 1}})` (`:1310-1315`).
3. `invalidate_user_active(product, auth.user_id)` (`:1316`).
4. `200 {"ok": true}`. No audit row.

Semantic difference from `logout_all`: identical behaviour, but `/clear` is not in the audit log and
takes no body. From a TS port's perspective they differ only by the audit row
(`logout_all`) and the endpoint name.

### 8.14 `GET /api/v1/auth/oauth/google/start` — `auth.rs:1414-1458`

No auth. No body. Query/headers may carry the product.

1. IP rate limit (`:1420-1425`): key `ip`, action `"oauth-start"`, `max = 20`, `window = 60`.
   Rejection: `429 "too many oauth starts"`, retry `None` → 60.
2. `google_oauth::is_configured(&cfg)` false → `400 "Google sign-in is not configured on this server"`
   (`:1427-1431`). `is_configured` = `google_client_id` present **and** non-empty **and**
   `google_client_secret` present and non-empty (`src/services/google_oauth.rs:29-39`).
3. `product = ProductId::from_request(&req)` (`:1434`) — resolved here because the browser callback
   later carries no product header; it is recovered from this state row.
4. `state = google_oauth::new_state()` = `Uuid::new_v4().simple().to_string()` → **32 lowercase hex**
   (`src/services/google_oauth.rs:78-80`).
5. `verifier = google_oauth::new_state()` — a **second** independent 32-hex secret
   (`:1438-1441`). Comment calls it "PKCE-style": returned only to the starting client and required
   again at `/exchange`, so a leaked state/ticket cannot mint tokens.
6. Insert `oauth_states` in the product store (`:1442-1450`):
   ```json
   { "_id": state, "provider": "google", "product": <wire id>,
     "verifier": <32 hex>, "expires_at": now + 15 minutes }
   ```
7. `url = google_oauth::authorization_url(&cfg, &state)?` (`:1451`). The URL is
   `https://accounts.google.com/o/oauth2/v2/auth` with query parameters **in this order**
   (`src/services/google_oauth.rs:63-74`):
   `client_id`, `redirect_uri`, `response_type=code`, `scope=openid email profile`,
   `access_type=offline`, `prompt=select_account`, `state`.
   `redirect_uri` = `cfg.google_redirect_uri` if set, else
   `"{public_base_url trimmed of trailing '/'}/api/v1/auth/oauth/google/callback"`
   (`src/services/google_oauth.rs:41-48`).
8. `200`:
   ```json
   { "authorization_url": "<url>", "state": "<32 hex>",
     "code_verifier": "<32 hex>", "provider": "google" }
   ```
   **[DEVIATION]** the field is named `code_verifier` on the way out but `verifier` on the way in
   at `/exchange`.

### 8.15 `GET /api/v1/auth/oauth/google/callback` — `auth.rs:1467-1650`

No auth. Query type `OAuthCallbackQuery` (`auth.rs:1460-1465`):
`{ code?: string, state?: string, error?: string }`.

1. IP rate limit (`:1476-1481`): key `ip`, action `"oauth-callback"`, `max = 30`, `window = 60`.
   Rejection: `429 "too many oauth callbacks"`, retry `None` → 60.
2. **Error branch** (`:1482-1522`) — `query.error` is present:
   - `state = query.state.unwrap_or("")`. Validity check: non-empty **and** an `oauth_states` row
     matching `{"_id": state, "provider": "google", "expires_at": {"$gt": now}}` exists in
     **either** product store (LiveMorph probed first). The row is **not** consumed.
   - invalid → `400 "invalid or expired OAuth state"`.
   - `safe_err` = `err` filtered to `[A-Za-z0-9_-]`, truncated to **64** chars
     (`:1509-1513`), then percent-encoded by `urlencoding_simple`.
   - Responds `302 Found` with
     `Location: omegarevelation://oauth/callback?error=<safe_err>&state=<state>`
     (`:1514-1521`). The `error` query value is sanitised specifically so the desktop cannot render
     attacker prose.
3. `code` absent → `400 "missing code"` (`:1523-1526`). `state` absent → `400 "missing state"`
   (`:1527-1530`).
4. **Consume the state** (`:1532-1556`): `find_one_and_delete` with
   `{"_id": state, "provider": "google", "expires_at": {"$gt": now}}`, LiveMorph first, then
   Secondary. The product that owned the row becomes the request's product. Neither → `400
   "invalid or expired OAuth state"`.
5. `verifier` is read from the (now deleted) state row, defaulting to `""` (`:1557-1563`).
6. `tokens = google_oauth::exchange_code(&cfg, code).await?` (`:1565`). POST
   `https://oauth2.googleapis.com/token` with a `serde_urlencoded` form
   `code, client_id, client_secret, redirect_uri, grant_type=authorization_code`
   (`src/services/google_oauth.rs:101-115`). Non-2xx → `400 "Google authentication failed"`
   (`:122-125`). Transport/parse errors → `500`.
7. `info = google_oauth::fetch_userinfo(&tokens.access_token).await?` (`:1574`). GET
   `https://www.googleapis.com/oauth2/v2/userinfo` with bearer auth
   (`src/services/google_oauth.rs:129-150`). Non-2xx → `400 "failed to fetch Google user profile"`.
   The response type is `GoogleUserInfo { id, email, verified_email?, name?, picture? }`
   (`src/services/google_oauth.rs:20-27`).
8. Validation, in this order (`:1581-1591`):
   - `info.email.is_empty()` → `400 "Google account has no email"`;
   - `info.id.is_empty()` → `400 "Google account missing subject id"`;
   - `info.verified_email != Some(true)` → `400 "Google email is not verified"`.
     Note: `Some(false)` **and** `None` both reject.
9. `email = info.email.trim().to_lowercase()`.
10. `upsert_google_user(&db, &cfg, product, &email, &info.id, info.name.clone())` (`:1594`,
    §8.20).
11. `!user.is_active` → `403 "account deactivated"` (`:1595-1597`).
12. Create the one-time ticket (`:1598-1611`): `ticket = Uuid::new_v4().simple().to_string()`
    (**32 hex**), `exp = now + 5 minutes`, inserted into `oauth_tickets`:
    ```json
    { "_id": ticket, "user_id": <id>, "email": <user.email>, "product": <wire id>,
      "verifier": <verifier or "">, "expires_at": now + 5 min, "consumed": false }
    ```
    **No JWTs are stored** — they are minted at `/exchange`.
13. Poll linkage (`:1613-1620`): insert into `oauth_results`
    `{ "_id": state, "ticket": ticket, "created_at": now }`. `_id` is the **state**, so the desktop
    polls by the nonce it started with.
14. Deep link (`:1622-1629`):
    `omegarevelation://oauth/callback?ticket=<ticket>&state=<state>` — the state **must** be echoed
    or the desktop's session-fixation check fails.
15. Response (`:1630-1649`): **`200` with `Content-Type: text/html; charset=utf-8`**, header
    `Cache-Control: no-store`, body is a full HTML page containing an `<a href="{deep}">` fallback,
    the raw ticket in a `<code>` block, and `<script>location.href=<deep as JSON string></script>`.
    The deep link is embedded as a JSON string literal (`serde_json::Value::String`) to escape it.

### 8.16 `GET /api/v1/auth/oauth/google/poll` — `auth.rs:1653-1682`

No auth. Query is parsed as a **raw `HashMap<String,String>`** (`:1657`), not a typed struct, so any
extra query parameters are ignored.

1. IP rate limit (`:1659-1664`): key `ip`, action `"oauth-poll"`, `max = 60`, `window = 60`.
   Rejection: `429 "too many oauth-poll attempts"`, retry `None` → 60.
2. `state = query.get("state")` or `400 "missing state"` (`:1666-1668`).
3. Loop `[LiveMorph, Secondary]` (`:1671-1680`): `find_one_and_delete({"_id": state})` — **`_id`
   only**, no expiry predicate. First hit returns
   `200 {"ticket": "<ticket>"}`. Both miss → `200 {"ticket": null}`.

**This is destructive and single-shot**: the first poll deletes the row, every later poll gets
`{"ticket": null}`. A client that polls twice and discards the first answer loses the ticket.
Expiry is enforced only by the 15-minute TTL index on `oauth_results.created_at`
(`src/db/mod.rs:596-607`), i.e. by Mongo's background reaper, not by the query.

### 8.17 `POST /api/v1/auth/oauth/google/exchange` — `auth.rs:1694-1776`

No auth. Body type `OAuthExchangeBody` (`auth.rs:1684-1691`):
`{"ticket": string, "verifier"?: string}`.

1. IP rate limit (`:1701-1706`): key `ip`, action `"oauth-exchange"`, `max = 20`, `window = 60`.
   Rejection: `429 "too many oauth-exchange attempts"`, retry `None` → 60.
2. `ticket = body.ticket.trim()`; empty → `400 "missing ticket"` (`:1708-1711`).
3. `verifier` = trimmed, non-empty `body.verifier`; else `400 "missing code_verifier"`
   (`:1712-1720`).
4. Atomic claim across **both** product stores (`:1721-1743`), LiveMorph first, break on first hit:
   ```json
   find_one_and_update(
     { "_id": ticket, "consumed": false, "expires_at": { "$gt": now }, "verifier": <verifier> },
     { "$set": { "consumed": true } })
   ```
   **[DEVIATION]** because `verifier` is **inside the filter**, a wrong verifier matches 0 rows and
   therefore does **not burn the ticket** — the legitimate client can retry. This is deliberate
   (`:1712-1714` comment) and must be preserved: do not "claim then validate".
5. No hit → `400 "invalid or expired OAuth ticket"` (`:1744-1745`).
6. `user_id = doc["user_id"] as str`, default `""`; empty → `500 "ticket missing user"`
   (`:1747-1750`).
7. Load the user from the product store that owned the ticket (`:1751-1754`); absent → `404 "user"`.
8. `!user.is_active` → `403 "account deactivated"` (`:1755-1757`).
9. `aud` selection (`:1759-1765`): `if user.product.is_empty() { product.as_str() } else
   { user.product }` — i.e. **the ticket's product is used only when the user document has no
   product string**. This keeps the JWT `aud` and the refresh row in the same product DB.
10. `issue_pair_for(&cfg, &user.id, &user.email, &aud, user.token_version)`; `store_refresh_for(...)`
    into the ticket's product store (`:1766-1767`).
11. `200` — note the **extra top-level `email`** key that no other auth response has
    (`:1769-1775`):
    ```json
    { "access_token": "...", "refresh_token": "...", "expires_in": 900,
      "email": "<user.email>", "user": <UserPublic> }
    ```

### 8.18 `GET /api/v1/auth/oauth/google/status` — `auth.rs:1778-1784`

No auth, **no rate limit**, no product resolution, no DB access.

`200 {"enabled": <is_configured>, "provider": "google"}`.

### 8.19 Internal helpers the port must reproduce

- `user_store` / `user_document_store` / `ledger_store` / `refresh_store` / `otp_store` /
  `reset_token_store` / `oauth_store` — the product switch (`auth.rs:321-431`).
- `store_refresh_for(db, user_id, token, product)` (`auth.rs:433-448`): `insert_one({"user_id",
  "token_hash": hash_token(token), "created_at": chrono::Utc::now()})`. **No `_id` field.**
- `store_refresh(db, user_id, token)` (`auth.rs:1387-1397`): identical, primary store only.
- `upsert_user_by_email(db, cfg, email, display_name, product)` (`auth.rs:1320-1373`): used by
  `otp/verify`. Looks up `{"email": email}` in the product store; on a hit updates
  `{"$set": {"last_login_at": now}}` and returns the **existing** user (so a returning OTP user
  keeps their balance, password and device). On a miss builds `User::new(email, display_name,
  cfg.signup_bonus_credits)`, sets `product`, inserts; on `E11000` re-reads the winner by email,
  updates its `last_login_at`, and returns it; if the winner vanished → `500 "user vanished after
  E11000"`. After a successful insert it writes the gated `signup_bonus` ledger row exactly as
  `register` does (§15). **No password is ever set on this path.**
- `audit(db, user_id, action, meta)` (`auth.rs:1399-1410`): best-effort `insert_one` into
  **`db.db.audit_log` always** (primary DB even for Secondary users) with
  `{"user_id", "action", "meta": <bson or Null>, "at": <chrono now>}`. Errors are discarded.
  Actions written by the auth surface: `password_reset`, `refresh_reuse_detected`,
  `token_refreshed`, `logout_all`, `data_export`, `account_deleted`.
- `urlencoding_simple` (`auth.rs:1786-1797`): percent-encodes every byte outside
  `[A-Za-z0-9._~-]` as uppercase `%XX`. **Space becomes `%20`, not `+`.** Implement this directly;
  do not substitute `URLSearchParams` (which emits `+` for a space) or raw `encodeURIComponent`
  (which leaves `!`, `'`, `(`, `)`, `*` unescaped).
- `is_duplicate_key_error` (`auth.rs:1799-1802`): `error.to_string()` contains `"E11000"` **or**
  `"duplicate key"` **or** `"11000"`.

### 8.20 Google user upsert — `upsert_google_user` and friends (`auth.rs:1804-2020`)

`upsert_google_user` → `upsert_google_user_inner(..., before_first_insert: None)`
(`:1923-1932`). `upsert_google_user_with_barrier_for_test` is the deterministic test entry point
with an optional `tokio::sync::Barrier` placed **after both authoritative lookups and before the
first insert** (`:1934-1957`), used by
`concurrent_google_first_login_has_one_winner_without_duplicate_key_500`
(`tests/auth_realtime_remediations.rs:422`).

`upsert_google_user_inner` (`:1959-2020`) — a bounded loop of **4 attempts**:

1. `find_one({"google_sub": google_sub})` → if found, `update_google_subject_user(...)`.
2. `find_one({"email": email})` → if found, `link_google_email_user(...)`.
3. `barrier.wait()` if a barrier was supplied (taken once).
4. Build `User::new(email, display_name, cfg.signup_bonus_credits)`, set
   `google_sub = Some(...)`, `product = product.as_str()`,
   `last_login_at = Some(now)`; `insert_one`.
   - Ok → write the signup-bonus ledger row **(best-effort, `let _ =`)** and return the user.
   - duplicate key → `continue` the loop.
   - other error → propagate.
5. After 4 failures → `409 "Google account is being created concurrently; retry sign-in"`.

`update_google_subject_user` (`:1807-1862`) — **never replaces the whole document**:

- Reads the current owner of `email`; `can_update_email` = no owner **or** owner is this user.
- If an email change would collide, logs a warning and **keeps the subject-bound account's prior
  email** (no account merge).
- `$set` always: `last_login_at`, `updated_at`. `$set` `email` only when `can_update_email`.
- Filter `{"_id": user_id, "google_sub": google_sub}` with `ReturnDocument::After`.
- No match → `409 "Google account link changed concurrently; retry sign-in"`.
- Duplicate-key error **and** `can_update_email` → retry once with `email` removed from the `$set`,
  since the availability check is only an optimisation; still no match → same 409.
- Any other error propagates (→ 500).

`link_google_email_user` (`:1867-1918`):

- If `user.google_sub` is `Some(x)` and `x != google_sub` →
  `409 "email is already linked to a different Google account"`.
- `$set`: `google_sub`, `last_login_at`, `updated_at`, plus `display_name` **only** when the
  incoming name trims non-empty.
- Filter: `{"_id": user.id, "$or": [{"google_sub": {"$exists": false}}, {"google_sub": null},
  {"google_sub": google_sub}]}` — prevents a second Google identity from stealing an
  email-matched account.
- No match → `409 "email was linked to another Google account concurrently"`.
- Duplicate key → `409 "Google account was linked concurrently; retry sign-in"`.

These three 409 strings differ and all must be preserved verbatim.

---

## 9. Rate limits — complete table

`check_rate_limit(ip, action, max_requests, window_secs)` (`src/auth/ratelimit.rs:134-206`).

Implementation facts the port must mirror:

- In-memory `HashMap<(String, String), (Vec<Instant>, Instant)>` behind a `Mutex`
  (`src/auth/ratelimit.rs:9`, `:136`) — **per process**, not shared. The Rust doc comment says so
  and warns that horizontal scaling needs a shared store (`:129-133`).
- Bucket key is the **tuple `(key.to_lowercase(), action.to_string())`** (`:196`). The key is
  lowercased; the **action string is not** normalized (it is already lowercase at every call site).
- Sliding log: on each call the bucket's timestamps are pruned to `now - window`, then
  `if timestamps.len() >= max_requests { return false }` **else** push `now` and return `true`
  (`:198-205`). So the Nth request within the window succeeds and the (N+1)th is rejected.
- `window_secs.max(1)` — zero is coerced to 1 s (`:146`).
- Global sweep each `window`, `MAX_BUCKETS = 65_536` (`:13`), LRU-ish eviction of 10 % of buckets
  under flood (`:162-194`).
- **A poisoned lock returns `false`** — fail closed (`:139-144`).

The 14 call sites, in file order:

| # | Route | `file:line` | Key | `action` | `max` | `window` (s) | `Retry-After` on 429 |
|---|---|---|---|---|---|---|---|
| 1 | `POST /auth/password-reset-request` | `auth.rs:114` | client IP | `password-reset` | `cfg.auth_max_attempts` (5) | `cfg.auth_lockout_secs.max(1)` (60) | `auth_lockout_secs.max(1)` |
| 2 | `POST /auth/password-reset-request` | `auth.rs:129` | `password-reset:{email}` | `password-reset-email` | 5 | 3600 | 3600 |
| 3 | `POST /auth/password-reset` | `auth.rs:201` | client IP | `password-reset-complete` | 30 | 60 | `None` → 60 |
| 4 | `POST /auth/otp/request` | `auth.rs:463` | client IP | `otp-request` | 10 | 60 | `None` → 60 |
| 5 | `POST /auth/otp/request` | `auth.rs:470` | `otp-request:{email}` | `otp-request-email` | 5 | 3600 | 3600 |
| 6 | `POST /auth/otp/verify` | `auth.rs:545` | client IP | `otp-verify` | 20 | 60 | `None` → 60 |
| 7 | `POST /auth/register` | `auth.rs:653` | client IP | `register` | `cfg.auth_max_attempts` (5) | `cfg.auth_lockout_secs.max(1)` (60) | `auth_lockout_secs.max(1)` |
| 8 | `POST /auth/login` | `auth.rs:748` | client IP | `login` | `cfg.auth_max_attempts` (5) | `cfg.auth_lockout_secs.max(1)` (60) | `auth_lockout_secs.max(1)` |
| 9 | `POST /auth/refresh` | `auth.rs:837` | client IP | `auth-refresh` | 30 | 60 | `None` → 60 |
| 10 | `POST /auth/logout` | `auth.rs:1029` | client IP | `logout` | 30 | 60 | `None` → 60 |
| 11 | `GET /auth/oauth/google/start` | `auth.rs:1422` | client IP | `oauth-start` | 20 | 60 | `None` → 60 |
| 12 | `GET /auth/oauth/google/callback` | `auth.rs:1478` | client IP | `oauth-callback` | 30 | 60 | `None` → 60 |
| 13 | `GET /auth/oauth/google/poll` | `auth.rs:1661` | client IP | `oauth-poll` | 60 | 60 | `None` → 60 |
| 14 | `POST /auth/oauth/google/exchange` | `auth.rs:1703` | client IP | `oauth-exchange` | 20 | 60 | `None` → 60 |

**Routes with NO rate limit** (`grep -n "check_rate_limit" src/routes/auth.rs` returns exactly these
14 lines): `GET /auth/me`, `POST /auth/logout_all`, `POST /auth/export`,
`POST /auth/delete_account`, `POST /auth/clear`, `GET /auth/oauth/google/status`.

Defaults: `AUTH_MAX_ATTEMPTS = 5`, `AUTH_LOCKOUT_SECS = 60` (`src/config.rs:246-251`).
Validation: `auth_max_attempts` in `1..=1000`; `auth_lockout_secs > 0` and `<= 86_400`
(`src/config.rs:468-477`, `:500-502`, `:640-642`). `OTP_TTL_SECS > 0` and `<= 3600`.

### 9.1 `client_ip` — how the rate-limit key is derived

`src/auth/ratelimit.rs:21-76`:

1. `peer = req.peer_addr().map(|a| a.ip())`, default `0.0.0.0`. IPv4-mapped IPv6
   (`::ffff:10.0.0.1`) is normalised to plain IPv4.
2. `TRUSTED_PROXY_IPS` (comma-separated, parsed once into a `LazyLock<Vec<IpAddr>>`) — entries that
   are unspecified (`0.0.0.0` / `::`) are dropped, and IPv6 entries are v4-mapped-normalised.
3. **Only if** the trusted list is non-empty **and** the peer is in it: walk `X-Forwarded-For`
   **right-to-left**, skipping trusted hops and unparseable entries; the first untrusted parsed IP
   wins. If the walk finds nothing, fall back to the peer.
4. `X-Real-IP` is deliberately **never** read (comment at `:72-73`).
5. Default (no `TRUSTED_PROXY_IPS`) → the direct peer address; `X-Forwarded-For` is ignored.
   Pinned by `xff_ignored_when_no_trusted_proxies` (`src/auth/ratelimit.rs:256-263`).

---

## 10. OTP lifecycle and lockout

Document shape: `src/models/otp.rs:7-23` (see §8.3 for the field values actually written).

- **One live challenge per (email, product).** Every new request sets `consumed: true` on all prior
  unconsumed rows for that email+product (`auth.rs:481-487`); the error is discarded.
- **Lookup** is `{email, product, consumed:false, expires_at > now}`, sorted `created_at: -1`,
  limit 1 (`auth.rs:558-570`). `product` is in the filter, so a Secondary header can never consume a
  LiveMorph challenge and vice versa.
- **Code format** is exactly `cfg.otp_length` ASCII digits, default 8, clamped `6..=12`
  (`auth.rs:551-556`, `src/auth/otp.rs:28-34`).
- **Wrong-code accounting** is atomic and capped:
  `update_one({_id, attempts: {$lt: max_attempts}}, {$inc: {attempts: 1}})`. When the cap is reached
  the update matches nothing, so the code returns `429 "too many invalid attempts"` instead of
  incrementing (`auth.rs:572-590`).
- **A correct code presented after the cap** is still rejected (`auth.rs:588-590`) — the cap is
  absolute for that challenge, not "reset on success".
- **Consume** re-checks `consumed:false`, `attempts < max`, `expires_at > now` in the update filter,
  so a parallel verify gets `400 "code already used — request a new one"`
  (`auth.rs:592-605`).
- **TTL**: `expires_at = now + cfg.otp_ttl_secs`, default 600 s. A Mongo TTL index
  `{expires_at: 1}` with `expireAfterSeconds: 0` reaps rows (`src/db/mod.rs:326-337`) — delete-on-
  read is *not* implemented; only the query predicate enforces expiry.
- **Passwordless signup**: verifying an OTP for an unknown email creates the account
  (`auth.rs:607`) with the signup bonus and no password. Such an account can log in only via OTP or
  Google until a password is set through the reset flow.
- **Lockout beyond the code**: the per-IP `otp-verify` limiter (20/60) and the per-IP/per-email
  request limiters of §9 are the outer bounds. There is no account-level cooldown.
- **Resend** is a fresh `POST /auth/otp/request`; it invalidates the previous code immediately, and
  the per-email bucket is 5/hour.

---

## 11. Password reset flow — end-to-end

1. `POST /api/v1/auth/password-reset-request {"email"}` → always 200 with
   `{"ok":true,"message":"If your email is registered, a reset link has been sent."}`, whether or
   not the address exists (§8.1).
2. If it exists, a row is written to the product's `password_reset_tokens`:
   `_id = uuid4`, `token_hash = hash_token(32-hex-token)`, `product`, `consumed:false`,
   `created_at`, `expires_at = now + 30 min`.
3. The **raw** 32-hex token is emailed (`send_password_reset_email`,
   `src/services/mail.rs:80-104`). Subject `"LiveMorph — Password reset"`; plain body says
   `"Your LiveMorph password reset code is:"` then the token on its own line, then
   `"It expires in 30 minutes."`. The email is a multipart alternative (plain + HTML) with
   `List-Unsubscribe`, `List-Unsubscribe-Post: List-Unsubscribe=One-Click`, `Precedence: bulk`,
   `X-Mailer: LiveMorph/1.8 (transactional)`, `Feedback-ID: otp:LiveMorph`
   (`src/services/mail.rs:110-193`).
4. The token is **never logged** — only `"password reset token issued (log_otp_codes enabled)"`
   under `LOG_OTP_CODES` (`auth.rs:167-170`).
5. `POST /api/v1/auth/password-reset {"token","password","email"?}` (§8.2):
   token `< 16` bytes → `400 "Reset token is missing."`; password outside `8..=72` **bytes** →
   `400 "Password must be 8 to 72 bytes."`; unknown/expired/consumed token →
   `400 "Reset token is invalid or expired."`; account missing → `404 "user"`.
6. On success: bcrypt-12 rehash, `token_version += 1`, revocation cache invalidated, **all** refresh
   rows for that user in that product deleted, `audit("password_reset")`,
   `200 {"ok":true,"message":"Password reset successfully. Please sign in."}`.
7. Consequences: every existing access token dies immediately (middleware sees a `ver` mismatch);
   every refresh token dies by row deletion; the reset token itself is single-use.
8. Reset tokens are **not** deleted on success — the row stays with `consumed:true`,
   `consumed_at` set, and is eventually removed by the TTL index on `expires_at`
   (`src/db/mod.rs:343-352`).
9. Indexes: `{token_hash: 1, product: 1}` (non-unique) and `{expires_at: 1}` TTL, plus
   `{email: 1}` for lookups — on **both** product DBs (`src/db/mod.rs:338-352`, `:497-500`).

---

## 12. Google OAuth — full sequence, and how product identity survives the browser

```
client ── GET /api/v1/auth/oauth/google/start  (X-Frontend-Id: X)
        ← { authorization_url, state, code_verifier, provider }
             [oauth_states: _id=state, product=X, verifier=code_verifier, exp=+15m]
client opens authorization_url in a browser
browser → accounts.google.com → consent
Google  → GET /api/v1/auth/oauth/google/callback?code=&state=
          (NO X-Frontend-Id header — product recovered from the state row)
        ← 200 text/html containing omegarevelation://oauth/callback?ticket=&state=
             [oauth_states row deleted; oauth_tickets: _id=ticket, user_id, verifier,
              product=X, exp=+5m, consumed=false]
             [oauth_results: _id=state, ticket, created_at]
client  ── GET /api/v1/auth/oauth/google/poll?state=      (optional deep-link fallback)
        ← { ticket }  or  { ticket: null }               [row destroyed on first poll]
client  ── POST /api/v1/auth/oauth/google/exchange { ticket, verifier }
        ← { access_token, refresh_token, expires_in, email, user }
             [oauth_tickets.consumed = true]
```

Key properties:

- **Single-use state**: `find_one_and_delete` in the callback (`auth.rs:1539-1551`); replay →
  `400 "invalid or expired OAuth state"`. The error branch deliberately checks *without* consuming
  (`auth.rs:1487-1501`) so an error callback does not invalidate a retry.
- **Single-use ticket, verifier-gated**: `consumed:false` + `verifier` both in the update filter
  (`auth.rs:1729-1737`). A wrong verifier does **not** burn the ticket.
- **No tokens at rest**: the ticket holds only `user_id`/`email`/`product`/`verifier`; JWTs are
  minted at exchange (`auth.rs:1759-1766`).
- **The verifier never leaves the server except to the starting client** — it is returned in the
  `/start` response body and required at `/exchange`. It is *not* in the deep link, so a ticket in a
  browser history or a log is inert without it.
- **Product binding survives the browser** because it is stored on the state row, then copied to the
  ticket, then used for the user store, the refresh store, and the JWT `aud`.
- `is_configured` gates `/start` (400 if unconfigured) but `/exchange`, `/poll` and `/status` are
  reachable regardless — `/status` is the only way a client can discover availability cheaply.
- Provider endpoints are fixed literals: `https://accounts.google.com/o/oauth2/v2/auth`,
  `https://oauth2.googleapis.com/token`, `https://www.googleapis.com/oauth2/v2/userinfo`
  (`src/services/google_oauth.rs:63`, `:110`, `:132`). There is **no** id_token verification and no
  JWKS fetch — the userinfo endpoint with the access token is the only identity source.

---

## 13. Session, revocation and account state

### 13.1 The optional-auth middleware

`src/auth/middleware.rs:131-218`. It **never short-circuits** and never returns 401 by itself:

1. Read header `Authorization` (exact casing); `parse_bearer_token` (§13.2). If a non-empty token is
   produced, `decode_access(&cfg, &token)`; a decode error is silently ignored (request proceeds
   unauthenticated).
2. `req_product = ProductId::from_headers_query(req.headers(), req.query_string())`.
3. **Strict audience compare** (`:158`): `claims.aud.as_deref() != Some(req_product.as_str())` →
   log `"cross-product/aud-less token rejected"` and **do not** populate `AuthUser`. Tokens with a
   **missing** `aud` are rejected too (an aud-less token would otherwise let a client claim any
   product).
4. `token_product = ProductId::parse(req_product.as_str()).unwrap_or(req_product)`; load the user
   from the **token's** product store.
5. Revocation check with a 10 s cache (§13.3):
   `active = u.is_active && u.token_version == claims.ver`. Only `Some(true)` populates
   `AuthUser { user_id, email }` (`:196-202`). `Some(false)` logs
   `"stale/deactivated token rejected"`; `None` (unknown user, uncached) logs
   `"token for unknown user rejected"`. All three proceed to the handler.

Consequence: **a handler that does not call `require_user` (or read `AuthUser`) is effectively
public.** That is exactly how `logout` is unauthenticated.

### 13.2 `parse_bearer_token`

`src/auth/middleware.rs:74-82`: trim the header; take `h.get(..7)` (a **byte** slice that is safe
for multibyte input because `str::get` returns `None` on a non-boundary); if it
`eq_ignore_ascii_case("bearer ")` then `h.get(7..)`, trim, and require non-empty. Otherwise `None`.
Tests: `bearer_parsing`, `bearer_parsing_never_panics_on_multibyte`
(`src/auth/middleware.rs:232-250`) — pinning that `"Bearer"`, `"Bearer "`, `""` and `"Basic x"` are
all `None` while `"BEARER abc"` is `Some("abc")`.

### 13.3 Revocation cache

`src/auth/middleware.rs:20-63`:

- `HashMap<(String /*product*/, String /*sub*/, i64 /*ver*/), (bool, Instant)>`, `Mutex`-guarded.
- TTL **10 s** (`USER_ACTIVE_TTL`), cap **16 384** entries, evicting the oldest single entry when
  full.
- Key includes `ver`, so a `token_version` bump always misses the cache — no invalidation needed for
  revocation.
- **DB misses are never cached** (`:182-193`): an unknown `sub` yields `None` and is not stored, so a
  user who registers within the TTL is not spuriously rejected.
- `invalidate_user_active(product, sub)` (`:58-63`) drops every entry for that product+user, and is
  called explicitly after: password reset (`auth.rs:301`), `logout_all` (`:1068`),
  `delete_account` (`:1228`), `clear` (`:1316`).

### 13.4 `token_version` — the global revocation counter

Bumped by: `password_reset_complete` (`+1`), `logout_all` (`+1`), `clear` (`+1`), `delete_account`
(set to **999 999**). Read by: the middleware (`u.token_version == claims.ver`) and by `refresh`
(`claims.ver != user.token_version` → revoke). Carried in every JWT as `ver`.

**Not** bumped by `logout` (single-device, deliberate), `login`, `register`, `otp/verify`,
`oauth/exchange`, or `export`.

### 13.5 Refresh-token storage and indexes

- Rows: `{"user_id", "token_hash", "created_at"}`. Primary inserts omit `_id`; secondary rotation
  inserts an explicit `_id = new_id()`.
- Unique `{token_hash: 1}` on **both** stores (`src/db/mod.rs:414-418`, `:471-480`) so the atomic
  `find_one_and_delete` claim is race-free.
- TTL `{created_at: 1}` with `expireAfterSeconds = 366*24*3600` (one year + buffer) on both
  (`src/db/mod.rs:420-458`), created with a `collMod` fallback on `IndexOptionsConflict`.
- `{user_id: 1}` index on both (`:482-486`) for the `delete_many` revocation paths.
- Tokens are **never** expired by the row; expiry is purely the JWT `exp`.

---

## 14. Identity, enumeration and disclosure properties

These are load-bearing; several are the only defence between the API and a user-enumeration oracle.

1. **`password-reset-request` cannot enumerate**: identical 200 body for found and not-found
   (`auth.rs:148-153` vs `:185-188`); rates are fixed per-IP and per-email regardless of existence;
   the production-SMTP check precedes the existence read.
2. **`login` cannot enumerate**: unknown user, OTP-only account, wrong password and disabled account
   all return `401 "invalid credentials"`, and **bcrypt is always executed** against a real dummy
   hash so timing is flat (`auth.rs:761-785`).
3. **`otp/request` cannot enumerate**: same 200 body always, and the comment at `auth.rs:467-469`
   explicitly forbids gating on a DB count.
4. **`register` CAN enumerate**: `409 "email already registered"` is returned for an existing
   address (`auth.rs:678-684`, `:706-712`). This is an accepted trade-off.
5. **Cross-product isolation**: the middleware rejects an aud mismatch; `refresh` rejects an explicit
   aud mismatch *before* touching any row; `delete_account`/`logout_all`/`clear` only touch the
   caller's product stores. Pinned by
   `wrong_product_refresh_preserves_valid_tokens_in_both_directions_with_custom_secondary_id`
   (`tests/product_isolation_loopback.rs:220`), which additionally asserts that the *unrelated*
   sentinel session in the wrong-product store survives the rejected call.
6. **Internal details never leak**: `Internal(_)` always renders `"internal error"`; JWT errors
   always render `"invalid token"` (`src/error.rs:73-76`, `:107-112`).
7. **`oauth` error text is sanitised** to `[A-Za-z0-9_-]{0..64}` before it is put in the deep link
   (`auth.rs:1509-1513`).
8. **`oauth` callback cannot be an open redirect**: the error branch only emits a deep link for a
   state that this server actually issued and has not consumed (`auth.rs:1482-1504`).

---

## 15. Signup-bonus ledger — the asymmetry

Three writers credit `signup_bonus`, and **they do not agree**.

`CreditLedgerEntry` (`src/models/credit_ledger.rs:2-14`):
`{_id, user_id, delta: f64, balance_after: f64, kind, ref_id: Option<String>, note: Option<String>,
created_at}`. `kind` is a free string; the observed values are `signup_bonus`, `purchase`,
`generation`, `adjustment`, `refund`.

| Writer | file:line | `balance_after` | `note` | Gated? | Error handling |
|---|---|---|---|---|---|
| `register_password` (password signup) | `auth.rs:714-726` | `user.total_credits()` = `credit_balance + bonus_balance` | `"welcome bonus"` | `cfg.signup_bonus_credits > 0.0` | `?` — **a ledger failure fails the whole registration after the user row is already inserted** |
| `upsert_user_by_email` (OTP signup) | `auth.rs:1359-1371` | `user.total_credits()` | `"welcome bonus"` | `cfg.signup_bonus_credits > 0.0` | `?` — same |
| `upsert_google_user_inner` (Google signup) | `auth.rs:1997-2011` | **`user.bonus_balance`** only | `"Google signup bonus"` | **none** — written even when `signup_bonus_credits == 0.0` | `let _ =` — best-effort, errors discarded |

**[DEVIATION]** three concrete inconsistencies a TS port must consciously resolve:

1. **`balance_after` semantics differ.** Two writers report total credits; the Google writer reports
   only the bonus component. For a user created with `bonus_balance = 100.0` and
   `credit_balance = 0.0` the values coincide, which is why this has survived — but any config where
   a new user starts with a non-zero `credit_balance` makes Google rows disagree with the others.
2. **The Google writer is ungated.** With `SIGNUP_BONUS_CREDITS=0` the first two writers emit no row
   at all, while Google emits a `delta: 0.0` row. That is a visible row-count difference between
   signup paths.
3. **Failure semantics differ.** A ledger failure aborts password/OTP registration *after* the user
   row and *before* token issuance (leaving a user who cannot log in via that path and who will now
   hit the duplicate-email 409), whereas Google signup proceeds.

Also note the ledger has a **unique partial index on `(ref_id, kind)` where `ref_id` is a string**
(`src/db/mod.rs:537-554`), added for credit-spend idempotency. Signup-bonus rows carry `ref_id: null`
and are therefore **outside** that index — nothing prevents duplicate signup-bonus rows for one user.

`SIGNUP_BONUS_CREDITS` default is `100.0` (`src/config.rs:260-262`); validation requires it
non-negative and `<= 1_000_000` (`src/config.rs:436`, `:530-532`).

---

## 16. What does not exist

### 16.1 There is no magic-link feature

`grep -rli "magic" --include=*.rs` over the whole Rust tree returns **no matches** (exit 1). There is
no magic-link route, no magic-link token collection, no magic-link mail template. What exists is:

- the **OTP code** flow (§8.3/§8.4) — a numeric code, entered into the client; and
- the **Google OAuth one-time ticket** flow (§8.14–8.17) — a 32-hex ticket redeemed for a JWT pair.

The word "link" appears only in the password-reset *email* copy
(`"a reset link has been sent"`, `auth.rs:151`, `:187`) even though the email actually delivers a
**code**, not a URL (`src/services/mail.rs:80-104`). A TS port must decide explicitly whether to
implement a real magic link or omit it; do not assume the Rust side has one.

### 16.2 Other absences verified by search

- **No account reactivation/restore path.** `grep -rn "reactivate|restore_account"` over `src/` and
  `tests/` returns nothing. `delete_account` sets `is_active:false` and `token_version:999_999` and
  never undoes it.
- **No refresh-token fingerprinting by device/IP**, no refresh-token family/lineage table — reuse
  detection is "row missing", and its response is to wipe all of that user's rows in that product.
- **No id_token verification / JWKS** for Google (§12).
- **No per-account login lockout** beyond the OTP challenge `attempts` counter; `login` has only the
  per-IP limiter.
- **No password strength policy** beyond `8..=72` bytes.
- **No 2FA/TOTP.**
- **No session listing endpoint** — `export` is the only place session rows surface.
- **No `access_keys` collection in the primary DB** (§8.12 step 8).

---

## 17. Test inventory the port should mirror, and one false test

### 17.1 Cheapest acceptance gate — unit tests

| Test | file:line | Asserts |
|---|---|---|
| `email_validation` | `src/auth/otp.rs:116-136` | All accept/reject cases of §6.4, incl. control chars and non-ASCII |
| `bearer_parsing` | `src/auth/middleware.rs:232-241` | Case-insensitive `bearer`, trimmed, empty → `None` |
| `bearer_parsing_never_panics_on_multibyte` | `src/auth/middleware.rs:243-250` | Byte-slicing safety; `"Bearer éééééééé"` parses |
| `malformed_hash_is_an_error_not_a_false` | `src/auth/password.rs:27-34` | bcrypt **errors** on malformed hashes — hence the real dummy |
| `password_hash_and_verify` | `src/auth/password.rs:20-25` | cost-12 round-trip |
| `otp_length_bounds`, `otp_hash_roundtrip` | `src/auth/otp.rs:101-114` | 8 digits; hash/verify round-trip |
| `allows_within_window`, `separate_actions_are_independent`, `separate_ips_are_independent`, `expires_after_window` | `src/auth/ratelimit.rs:213-246` | Sliding-window semantics: Nth allowed, N+1 rejected, independent tuples, expiry |
| `xff_ignored_when_no_trusted_proxies`, `no_xff_uses_peer_addr` | `src/auth/ratelimit.rs:256-271` | `client_ip` default behaviour |
| `alg_none_token_is_rejected`, `wrong_alg_rs256_rejected`, `wrong_secret_rejected`, `refresh_token_rejected_by_access_decoder` | `src/auth/jwt.rs:122-157` | HS256 pinning, `typ` separation |
| `deletion_tombstone_clears_google_subject_and_preserves_revocation` | `tests/confirmed_defect_regressions.rs:140-155` | Tombstone `$set`/`$unset` exactness |
| `oauth_ticket_format_is_hex_uuid` | `tests/security_hardening.rs:174-180` | 32-hex ticket format |
| `email_validation_rejects_invalid` | `tests/security_hardening.rs:111` | Duplicate of the OTP unit test at the integration level |

### 17.2 Concurrency contracts (needs a real MongoDB)

| Test | file:line |
|---|---|
| `concurrent_google_first_login_has_one_winner_without_duplicate_key_500` | `tests/auth_realtime_remediations.rs:422` |
| `google_updates_preserve_unowned_fields_and_duplicate_emails_do_not_merge_accounts` | `tests/auth_realtime_remediations.rs:357` |
| `secondary_account_deletion_purges_only_owned_access_keys` | `tests/auth_realtime_remediations.rs:476` |
| `wrong_product_refresh_preserves_valid_tokens_in_both_directions_with_custom_secondary_id` | `tests/product_isolation_loopback.rs:220` |
| `null_device_id_binds_on_password_login` | `tests/product_isolation_loopback.rs:769` |
| `deletion_links_oauth_tickets_to_results_and_grants` | `tests/confirmed_defect_regressions.rs:159` |

All of these are `#[ignore]`d for a Mongo URI (`LIVEMORPH_TEST_MONGODB_URI`) and isolated loopback
databases.

### 17.3 The `integration_tests.sh:162` false WARN — do not copy it

`tests/integration_tests.sh:162`:

```bash
P2_OTP=$(grep -oP 'reset_token=\K[a-f0-9]+' "${BACKEND_LOG:-/tmp/backend.log}" | tail -1 2>/dev/null || echo "")
```

This greps the backend log for the literal `reset_token=<hex>`. **No code path ever logs that.**

- `grep -rn "reset_token" src/` finds only the collection accessors and the purge calls
  (`src/db/mod.rs:91-95`, `:341-352`, `:497-500`, `:689`;
  `src/routes/auth.rs:156`, `:218`, `:417-420`, `:1255`, `:1277`).
- `grep -rn "reset_token=" src/ tests/` matches **only** this one line of the shell script.
- The only reset-related log line is `tracing::info!(%email, "password reset token issued
  (log_otp_codes enabled)")`, and only when `LOG_OTP_CODES=true` — which is refused in production
  (`src/main.rs:80-82`) and prints **no token**
  (`src/routes/auth.rs:167-170`).

So the block always takes the `else` branch (`tests/integration_tests.sh:174-176`), emitting
`"⚠ No reset token found in logs"` and incrementing `WARN` — a *pass* (not a failure) for a test
that never ran. **The password-reset flow cannot be exercised end-to-end by this suite at all.**
A TS port must not treat that WARN as evidence that reset works, and must not implement the same
scrape. Exercise reset by reading the token from the DB (`password_reset_tokens` is keyed by
`token_hash` only, so a test needs to mint the token itself) or by asserting on the mail sink.

---

## 18. Parity hazards

Every trap below is a place where a competent TypeScript implementation will silently diverge.

### 18.1 Strings and casing

1. **Two different 72-byte messages.** `"password must be 8 to 72 bytes"` (register, lowercase, no
   period) vs `"Password must be 8 to 72 bytes."` (reset, capitalised, period). Normalising them
   breaks exact-match tests.
2. **`"account deactivated"` vs `"account disabled"`.** OTP verify
   (`auth.rs:609`) and OAuth callback (`:1596`) and OAuth exchange (`:1756`) use *deactivated*;
   `refresh` uses *disabled* (`:954`).
3. **Em-dashes are U+2014, not hyphens.** `"too many password reset attempts — try again in 5
   seconds"`, `"too many OTP requests for this email — try again later"`,
   `"code expired or not found — request a new one"`, `"code already used — request a new one"`,
   `"refresh token revoked — sign in again"`, `"too many registration attempts — try again in N
   seconds"`, `"too many login attempts — try again in N seconds"`. Copy-paste them from source.
4. **The error `message` field carries a variant prefix.** `"bad request: invalid email"`,
   `"unauthorized: invalid credentials"`, `"rate limited: too many OTP requests"` etc. Emitting the
   bare reason changes every response.
5. **`"invalid email"` is a single message for seven distinct causes** (§6.4). Do not add detail.
6. **Three distinct Google-conflict 409 strings** (`auth.rs:1843`, `:1879`, `:1910`, `:1913`,
   `:2017`) — all different, all 409.
7. **`500 "internal error"` is flat.** `Internal(detail)` never reaches the client; do not surface
   mongo or provider text.
8. **`"You must accept the Terms & Conditions to continue."`** — ampersand, capital Y, full stop.
9. **`"Reset token is missing."` / `"Reset token is invalid or expired."`** — capital R, full stops.
10. **`"enter the full 8-digit code"`** is interpolated from `cfg.otp_length`; with
    `OTP_LENGTH=6` it reads `"enter the full 6-digit code"`.

### 18.2 Status codes

11. **`register` returns 201**, every other success is 200. Including `refresh`.
12. **`429` is used for the OTP attempt cap**, not 401/403 (`auth.rs:584`, `:589`).
13. **`403` on disabled accounts** in three paths; `refresh` also 403 for `!is_active`.
14. **`404 "user"`** from `me`, `password-reset` (user vanished), and `oauth/exchange` — not 401.
15. **`delete_account` and `logout` and `clear` return `{"ok": true}`**, not 204.

### 18.3 JWT details

16. **`aud` is mandatory for middleware auth** even though it is `Option` in the struct. A token
    without `aud` is treated as unauthenticated (`middleware.rs:158`), *except* in `refresh`, where
    an aud-less legacy token is explicitly accepted and upgraded (`auth.rs:899-907`, `:967-971`).
17. **`validate_aud` must be disabled** and audience compared manually, or `jsonwebtoken`'s own aud
    validation will reject every token.
18. **`iss` IS validated**; `leeway` is **0**. No clock skew allowance at all.
19. **`typ` must be enforced on both decoders** — a refresh token must not work as a bearer, and vice
    versa.
20. **`expires_in` is always the access TTL** (`jwt.rs:40`), never the refresh TTL, and never a
    computed remainder.
21. **`jti` is a uuid *with* dashes**; OAuth state/ticket/verifier and reset tokens are uuid4
    *without* dashes (`.simple()` / `.replace('-', "")`). Don't unify.
22. **`ver` defaults to 0 when absent** (`#[serde(default)]`), which makes a hand-rolled token without
    `ver` valid for any user whose `token_version` is still 0.
23. **`hash_token` is HMAC-SHA256 keyed by the OTP pepper, hex-lowercase** — not SHA-256, not bcrypt.
    Reusing the events' key material must match byte-for-byte or every stored token becomes
    unredeemable.

### 18.4 Refresh-rotation ordering

24. **Do not delete-then-validate.** The Rust path locates the row *without consuming*, validates
    request product + aud + store, and only then claims with `find_one_and_delete`
    (`auth.rs:857-936`). A naive delete-first implementation turns a cross-product request into a
    session wipe and breaks
    `wrong_product_refresh_preserves_valid_tokens_in_both_directions_with_custom_secondary_id`.
25. **The reuse response is a full per-product session wipe**, not just a 401
    (`auth.rs:873-892`, `:920-936`) plus an `audit("refresh_reuse_detected")` row.
26. **The store the row lives in determines `expected_aud`** (`"livemorph"` literal vs
    `secondary_id()`), and the new tokens are minted with that value — not with the request's product
    and not with the old token's `aud`.
27. **`claims.ver != user.token_version` deletes all that user's refresh rows before returning 401
    "token revoked"** (`auth.rs:959-966`). A plain 401 without the delete leaves replayable rows.
28. **`refresh` never checks `AuthUser`** — an `Authorization` header is irrelevant to it.

### 18.5 Product identity

29. **The header list is four names, in order, and only the first that *parses* wins** — an
    unparseable `X-Frontend-Id` falls through to `X-Client-Product`, then to query, then to
    LiveMorph.
30. **Query keys are raw-string matched** (`product`, `frontend_id`), not URL-decoded-per-cent
    before the key compare. `ProductId::from_headers_query` splits the **raw** `query_string()`.
31. **The secondary wire id is configurable** and can be any string. Never hard-code `"secondary"`
    in comparisons — use `secondary_id()`. Note `parse()` *also* accepts the aliases `sec`,
    `second`, `product2`, `p2` **even when a custom id is configured**, while the wire id emitted in
    `aud`/`product`/`as_str()` is the configured one. That asymmetry is observable: a client can send
    `X-Frontend-Id: p2`, receive `aud: "myclient"`, and then fail if it echoes `p2` back.
32. **The JSON body never selects the product.** A `{"product": "secondary"}` field is ignored.
33. **Two different DBs on one client, and `sessions` is `morph_sessions` in the primary only.**
34. **`audit_log` is always in the primary DB**, for both products (`auth.rs:1399-1410`).
35. **`delete_account` purges by BOTH `user_id` and `email`** in most collections, but
    `characters` only by `user_id`, and `access_keys` only in the Secondary branch.

### 18.6 Attempt-enumeration and timing

36. **`login` must always run bcrypt**, against a real cost-12 dummy hash for the miss path. A
    literal `dummy` string makes `bcrypt.compare` throw → 500 instead of 401 (pinned by
    `malformed_hash_is_an_error_not_a_false`).
37. **The dummy hash should be generated once per process**, not per request (a per-request cost-12
    hash doubles the latency and leaks existence by timing).
38. **`password-reset-request` rate-limits before validating the email; `otp/request` validates
    first.** Different order ⇒ different behaviour under flood. Pick per-route, deliberately.
39. **`register` is an enumeration oracle by design** (409 on existing email). Do not "fix" it
    silently; it is a product decision.
40. **The reset flow must not reveal existence** in body, status, headers, or latency shape.

### 18.7 OTP specifics

41. **The per-email/per-product challenge invalidation happens before insert**, so only the newest
    code works — a resend instantly kills the previous code.
42. **The attempt cap is in the update filter**, so hitting the cap yields 429 rather than a 5th
    `invalid code`.
43. **A correct code after the cap is still rejected.**
44. **`product` is in the challenge lookup filter** — a cross-product OTP verify must miss.
45. **OTP verify creates users.** A TS port that assumes "OTP verify = login only" will 500 or 401 on
    a first-time address instead of creating the account with the signup bonus.
46. **Code comparison is via `hash_otp` + constant-time compare**, not a plaintext compare and not a
    stored plaintext code.
47. **Absent `LOG_OTP_CODES`, the code is never retrievable** — integration tests must read it from
    the mail sink or the DB.

### 18.8 Device binding

48. **Device binding is sticky and conditional**: `$or: [{device_id: {$exists:false}}, {device_id:
    null}]` in the update filter. `register` is the exception — it sets the device unconditionally
    for a brand-new user.
49. **`login` updates `last_login_at` in a separate, unconditional write** before the device bind;
    merging them into one `update_one` re-introduces the historical bug where a bound device silently
    skipped `last_login_at`.
50. **A different `device_id` on a later login must not rebind** and must not error.

### 18.9 OAuth specifics

51. **`verifier` must be inside the ticket claim filter**, not read-then-compared, or a wrong
    verifier burns the ticket.
52. **`oauth_results` poll deletes by `_id` only** — no expiry predicate — and is destructive and
    single-shot. Two polls = one ticket retrieval.
53. **The state row is consumed by the success path but NOT by the error path.**
54. **The callback has no product header.** Product comes from the state row. Any implementation
    that resolves the product from the request there will write to the wrong DB.
55. **The callback now returns HTML (200), not a 302**, when a code is present; only the *error*
    branch returns 302. Historical clients may expect otherwise.
56. **The deep link must echo `state`**, or the desktop's fixation check fails silently.
57. **`/start` returns `code_verifier`; `/exchange` accepts `verifier`.** Different key names.
58. **`/exchange` has an extra top-level `email`** that `AuthResponse` lacks.
59. **`/exchange` derives `aud` from `user.product`, falling back to the ticket's product only when
    that string is empty** — so a user whose `product` field says `"livemorph"` will get
    `aud: "livemorph"` even from a secondary ticket.
60. **`verified_email != Some(true)` rejects**, so a `userinfo` response with the field absent fails.
61. **`error` query sanitisation is `[A-Za-z0-9_-]` capped at 64**, then percent-encoded with the
    custom encoder (`%20`, not `+`).
62. **`exchange_code` maps any non-2xx to 400 `"Google authentication failed"`** while transport
    errors become 500 — same for `userinfo` (`"failed to fetch Google user profile"`).
63. **The five OAuth routes are public** and rate-limited by IP only; `/status` is unmetered and
    touches no DB.

### 18.10 Hash-collision and race behaviour

64. **`E11000` must map to a product-level outcome, never a 500.** Register → 409; OTP upsert →
    re-read the winner; Google upsert → retry up to 4 times then 409.
65. **The Google upsert must not replace documents.** It uses targeted `$set`s so extension fields,
    concurrent balances and referrals survive. Pinned by
    `google_updates_preserve_unowned_fields_and_duplicate_emails_do_not_merge_accounts`.
66. **A changed Google email that belongs to another account must NOT merge accounts** — the
    subject-bound account keeps its old email (`auth.rs:1814-1824`).
67. **The reset-token consume must be rolled back on every post-consume failure** (`auth.rs:239-298`),
    or a transient DB error permanently strands a valid token.

### 18.11 Ledger

68. **`balance_after` differs by writer**: `total_credits()` for password/OTP,
    `bonus_balance` for Google (§15). Pick one and record the choice.
69. **The Google ledger write is ungated and best-effort**; the other two are gated on
    `> 0.0` and fail hard. Decide explicitly.
70. **A ledger failure after `register` inserts the user leaves a half-created account** — the user
    exists, has a `password_hash`, and the client got a 500. A TS port using a transaction would
    change observable behaviour; a TS port reproducing it must be aware of the orphan.

### 18.12 Middleware and revocation

71. **`JwtAuth` is optional-auth.** It must never 401. Copying it from a "require auth" template will
    break `logout` and every public route that tolerates a bad token.
72. **A cross-product or aud-less access token is silently ignored**, so a protected route returns
    `401 "not authenticated"` — not `"token product mismatch"`. That message only exists in `refresh`.
73. **The revocation cache must key on `(product, sub, ver)`** and must not cache DB misses. Caching
    `false` for an unknown user 401s a user who registers within the TTL.
74. **`token_version` is an `i64` and `delete_account` sets 999 999** — a TS number is fine, but a
    schema that types it as int32 overflows conceptually and any `+1` after deletion would exceed
    999 999 (harmless, but note the sentinel is not a max).
75. **Bumping `token_version` does not need cache invalidation** (the key changes), but flipping
    `is_active` does — hence the explicit `invalidate_user_active` calls.
76. **`logout` must not bump `token_version`.** Adding it "for safety" logs the user out of every
    device, which is `logout_all`'s job.

### 18.13 Rate limiter

77. **The bucket key is `(key.toLowerCase(), action)`; `action` is not lowercased.**
78. **The window is a sliding log, not a fixed window.** Fixed-window counters allow a 2× burst at
    the boundary and will fail the four limiter unit tests.
79. **The Nth request in the window is allowed**; rejection starts at N+1 (`len >= max` before push).
80. **`Retry-After` is `None` → 60 on almost every site**, and the actual configured lockout on
    login/register/password-reset-request. `X-RateLimit-Reset` mirrors it. Do not emit
    `Retry-After: 0`.
81. **`client_ip` must ignore `X-Forwarded-For` unless the peer is a configured trusted proxy**, and
    walk the header right-to-left. Trusting the leftmost entry lets any client rotate IPs.
82. **`X-Real-IP` is never used.**
83. **The limiter is per-process.** A multi-instance deployment needs a shared store; the Rust code
    documents this and does not implement it.

### 18.14 Misc

84. **`me` returns a bare `UserPublic`**, not `{user: ...}`. Every other route wraps.
85. **`export` truncates at 500 ledger rows / 200 sessions** and reports the flags.
86. **`export` renames session fields** (`_id`→`id`, omits `model`, `generation_seconds`,
    `credits_charged`, `end_reason`, `prompt`, `character_id`, `tier`).
87. **`export` omits `ref_id` and `balance_after`** from ledger rows.
88. **`delete_account` purges `audit_log` before writing its own row**, so previous history is lost;
    reproducing this matters for any audit-based test.
89. **`delete_account` leaves `device_id`, `plan`, `access_key_hash`, `referral_code`,
    `referred_by`, `tier` and `phone` intact** on the tombstone.
90. **`phone` is parsed on register and dropped.** Confirm with product before persisting it.
91. **The register path stores `referred_by` without validating the code** — no referrer lookup, no
    credit. If commerce expects otherwise, that is a separate spec.
92. **`is_production()` is fail-closed**: only `RUST_ENV ∈ {development, dev, local, test}`
    (case-insensitive, trimmed) is non-production. **An unset `RUST_ENV` is production.** A TS port
    that treats unset as dev will silently skip every production guard.
93. **Production guards that change auth behaviour**: `LOG_OTP_CODES` must be false (boot bail);
    `OTP_PEPPER` must be set, ≥16 chars and not the shipped value; `SMTP_HOST` unset turns OTP and
    reset requests into 500s; `PUBLIC_BASE_URL` must be `https://`; `CORS_ORIGINS` entries must be
    `https://`; Mongo must negotiate TLS without `tlsInsecure`.
94. **`JWT_SECRET` must be ≥32 chars in every environment**, must differ from `ADMIN_SECRET` and from
    `OTP_PEPPER`, and the shipped test secret is refused everywhere.
95. **`OAUTH` redirect URI default is derived from `PUBLIC_BASE_URL`** with trailing slashes trimmed;
    a wrong base URL silently breaks Google sign-in for real users.
96. **The `Retry-After` `None` → 60 default is a real behavioural choice**, not an accident of the
    error type — decide whether to reproduce it.
97. **Tombstone `$unset: {"google_sub": ""}`** must be an actual field removal (or `$unset` in Mongo
    terms). Writing `null` also satisfies the partial index but retains the field, and the test
    asserts `!set.contains_key("google_sub")` **and** `unset.contains_key("google_sub")`.
98. **`morph_sessions` vs `sessions` naming** must be honoured per product, including in `export` and
    in `delete_account`.
99. **`password_reset_tokens` rows are never deleted on success** — only TTL-reaped. A test that
    asserts `count == 0` after a reset will fail.
100. **`oauth_results` `_id` is the OAuth `state`**, not a fresh id. That is what makes poll-by-state
     work; changing it breaks the desktop fallback entirely.
