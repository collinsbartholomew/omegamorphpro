# PARITY-SPEC — the frozen contract

> **Status:** FROZEN. Every implementer codes against this document.
> **Source of truth:** `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/` (Rust, 22,832 lines)
> **Target:** `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend-ts/` (TypeScript)
> **Gate:** `bun run verify` = `typecheck && lint && test && build`, all zero-warning.

This file is the cross-cutting contract. Domain detail lives in `docs/specs/*.md`
(one per analyst). Where this file and a domain spec disagree, **this file wins**;
where this file is silent, the Rust source wins; where the Rust source is silent,
ask the owner — never guess.

---

## 1. The one rule that outranks everything

**Behaviour is transcribed, not reinterpreted.** A "cleaner modern rewrite" of this
Rust code silently drops the deliberate race defences (slot CAS, stop barriers,
billing watermarks, exactly-once markers) that are the only reason the payment and
streaming paths are safe. If the Rust code does something that looks redundant,
stupid, or fragile, port it exactly and put a comment naming the Rust line that
explains why. Report anything that looks like a genuine Rust bug to the owner
instead of fixing it.

The Rust oracle is a **running service on `http://127.0.0.1:3874`** (Mongo may not be
up). `GET /api/v1/catalog` works unauthenticated and is the definitive field-naming
check. Never assume a field name or a message string — measure it.

---

## 2. Field naming: two different rules, both verified

There is **one rule for struct serialization and another for hand-built JSON
bodies**. Getting this wrong silently changes the API.

### 2a. Serialized Rust structs → `snake_case`

The Rust model structs carry no `#[serde(rename_all)]`, so serde emits the exact
Rust identifier. This covers JSON responses *and* BSON documents.

- Rust field `credit_balance` → TS `credit_balance`.
- Only `_id` is renamed: Rust `pub id: String` with `#[serde(rename = "_id")]`
  becomes `_id: string` on the document interfaces, and `id` again on the
  `*Public` projections that Rust renames back in `From` impls.
- **camelCase on a struct field is a defect.** If you find yourself writing
  `creditBalance`, stop.

### 2b. `serde_json::json!` macro bodies → the literal keys, verbatim

`json!({ "timeLabel": ... })` writes the key `timeLabel`. There is no rename
pass, so whatever the macro literal says is the wire key. Known camelCase keys
built this way:

| Endpoint | Keys |
|---|---|
| `GET /settings/plans` (Secondary) | `id, name, dollars, credits, popular,` **`timeLabel`**`, features` |
| `GET /settings/activation-plans` | `id, name, dollars, credits, popular,` **`timeLabel`**`, features` |
| `GET /app/update` | see below — this one is deliberately dual-keyed |
| `GET /webrtc/ice-servers` | **`iceServers`** |

`GET /app/update` emits **both** spellings on purpose, so old and new clients
both work. Port every key, including the duplicates:

```
update_available, artifact_ready, force, forceUpdate,
current_version, latest_version, latest,
download_url, url, sha256, notes, products
```

### 2c. `ProductId::as_str()` inside a `json!` body

A `json!` body's `"product": p.as_str()` renders the configured wire id, not the
literal `secondary`. Use `productAsStr(product)`, never a string literal.

`src/models/*.ts` already follows §2a and exports `*Document` /
`*FromDocument` pairs that reproduce `skip_serializing_if` (an absent key means
"field absent", which is not the same as `null`).

---

## 3. Error table

`src/lib/errors.ts` is complete and frozen. Nine codes, one `AppError` class.

| TS `ErrorCode` | HTTP | `#[error]` prefix → wire message |
|---|---|---|
| `bad_request` | 400 | `bad request: <detail>` |
| `unauthorized` | 401 | `unauthorized: <detail>` |
| `payment_required` | 402 | `payment required: <detail>` |
| `forbidden` | 403 | `forbidden: <detail>` |
| `not_found` | 404 | `not found: <detail>` |
| `conflict` | 409 | `conflict: <detail>` |
| `rate_limited` | 429 | `too many requests: <detail>` |
| `internal` | 500 | logs `<detail>`, returns literal `internal error` |
| `insufficient_credits` | 402 | literal `insufficient credits` (no prefix, no detail) |

Rules:
- `internal` never leaks its detail to the client.
- Every response carries `Cache-Control: no-store`.
- 429 additionally carries `Retry-After` and `X-RateLimit-Reset`, both
  `String(retryAfterSecs ?? 60)`.
- Mapped converter errors must not echo the underlying reason:
  `From<mongodb::error::Error>` → `internal("database error")` after logging;
  `From<jsonwebtoken::errors::Error>` → `unauthorized("invalid token")` silently.

---

## 4. Header table

Response headers on **every** response, applied in this order by the middleware
chain (`logger → HtmlCsp → DefaultHeaders → Cors → JwtAuth → routes`):

| Header | Value |
|---|---|
| `content-security-policy` | `default-src 'none'; frame-ancestors 'none'` for API responses (content-type-aware: the two `text/html` fallback pages allow inline script/style) |
| `x-content-type-options` | `nosniff` |
| `x-frame-options` | `DENY` |
| `referrer-policy` | `no-referrer` |
| `permissions-policy` | `camera=(), microphone=(), geolocation=()` |
| `strict-transport-security` | `max-age=31536000; includeSubDomains; preload` |
| `cache-control` | overridden per-handler; `no-store` is the default from `AppError::headers()` |
| `vary` | `X-Frontend-Id, X-Client-Product, Origin, ...` |

Product identity travels **only** in `X-Frontend-Id` / `X-Client-Product`
headers, or `?product=` / `?frontend_id=` query, or a body field. There is **no
path-based product routing** and no route scopes named after a product. An
unknown product id falls back to `livemorph`.

`src/lib/product.ts` implements resolution: header order
`X-Frontend-Id` → `x-frontend-id` → `X-Client-Product` → `x-client-product`, then
the raw (undecoded) query, then `livemorph`.

---

## 5. Rate limiting

`src/lib/ratelimit.ts` is complete and frozen: 65,536-bucket cap, LRU sweep on
window elapse, then a 10 % batch eviction, key = lowercase IP + action, and a
poisoned-lock fail-closed equivalent (Node has no mutex, so this is a note not a
port).

**Every rate-limit tuple must be ported verbatim, and the action string is the
SOURCE string, not the label in this table.** The Action column below is
documentation only. Spot-checked against the source, the real strings are
hyphenated — `otp-request`, `otp-verify`, `otp-request-email`,
`password-reset`, `password-reset-email`, `password-reset-complete`,
`auth-refresh`, `oauth-start`, `oauth-callback`, `oauth-poll`,
`oauth-exchange`, `login`, `register`, `logout`. The underscored forms
(`otp_request`, `password_reset_request`, `google_oauth`, `session_start`,
`account_export`, `account_delete`) **appear nowhere in `auth.rs` as
`check_rate_limit` action arguments** and must not be used as bucket keys.

Known tuples, every one grep-verified against the Rust source this turn
(`grep -n check_rate_limit backend/src/routes/auth.rs` → 14 call sites):

| Action (source string) | Key | Max | Window | Rust line |
|---|---|---|---|---|
| `password-reset` | ip | `AUTH_MAX_ATTEMPTS` (5) | `AUTH_LOCKOUT_SECS.max(1)` (60) | `auth.rs:114` |
| `password-reset-email` | `password-reset:{email}` | 5 | 3600 | `auth.rs:129` |
| `password-reset-complete` | ip | 30 | 60 | `auth.rs:201` |
| `otp-request` | ip | 10 | 60 | `auth.rs:463` |
| `otp-request-email` | `otp-request:{email}` | 5 | 3600 | `auth.rs:470` |
| `otp-verify` | ip | 20 | 60 | `auth.rs:545` |
| `register` | ip | `AUTH_MAX_ATTEMPTS` (5) | `AUTH_LOCKOUT_SECS.max(1)` (60) | `auth.rs:653` |
| `login` | ip | `AUTH_MAX_ATTEMPTS` (5) | `AUTH_LOCKOUT_SECS.max(1)` (60) | `auth.rs:748` |
| `auth-refresh` | ip | 30 | 60 | `auth.rs:837` |
| `logout` | ip | 30 | 60 | `auth.rs:1029` |
| `oauth-start` | ip | 20 | 60 | `auth.rs:1422` |
| `oauth-callback` | ip | 30 | 60 | `auth.rs:1478` |
| `oauth-poll` | ip | 60 | 60 | `auth.rs:1661` |
| `oauth-exchange` | ip | 20 | 60 | `auth.rs:1703` |

No rate limit on `GET /auth/me`, `POST /auth/logout_all`, `POST /auth/export`,
`POST /auth/delete_account`, `POST /auth/clear`, `GET /auth/oauth/google/status`.

Route-specific ordering differs and is part of the contract:
`password-reset-request` rate-limits **before** email validation, while
`otp/request` validates **first**.

Commerce/streaming tuples are ported by their owners against the source in the
same way; verify each against `backend/src/routes/*.rs` before trusting a number
in any earlier table.

The lockout message is
`too many login attempts — try again in {auth_lockout_secs.max(1)} seconds`
and is a 429 with `Retry-After: {auth_lockout_secs}`. The OTP lockout is
per-IP, which is why `verify.sh` boots with `AUTH_MAX_ATTEMPTS=500`.

`client_ip` is frozen in `src/lib/net.ts`: X-Forwarded-For is walked **from the
right**, trusted proxies are `TRUSTED_PROXY_IPS`, wildcard proxies are refused,
IPv4-mapped IPv6 is folded, and an empty list means *trust nobody*.

`ws_origin_ok` is frozen: no `Origin` → allow; scheme+host+port vs
`public_base_url` (ws→http, wss→https); then the CORS list case-insensitively;
**the `Host` header is never trusted**.

---

## 6. Config

`src/lib/config.ts` is complete and frozen: 58 fields, `CONFIG_DEFAULTS`,
`defaultConfig()`, `fromEnv()`, `load()`, `validate()` (53 rules in Rust order),
`resolveModel()`, `isProductionConfig()`.

Traps already handled — do not "fix" them:

- `decart_default_model()` is **`lucy-2.1`** while `.env.example` ships
  `lucy-2.6`.
- `RUST_ENV` defaults to **`production`** (fail-closed). `is_production_config()`
  is true for anything that is not `development`/`dev`/`local`/`test`. A typo
  like `prod` silently enables every production guard.
- `config_revision()` falls back to the package version `1.8.0`.
- Rule 49c (`PUBLIC_BASE_URL must be https:// in production`) is unreachable
  through `validate()` because `http_url` (rule 35c) rejects a non-https URL
  first with `PUBLIC_BASE_URL must use https:// in production`. Both strings are
  ported; the branch is intentional.
- `http_url` order matters: parse → scheme/host → production scheme → credentials
  → query/fragment. Do not reorder.
- JWT-secret length is `Buffer.byteLength(..., 'utf8')`, matching Rust
  `String::len()` (bytes, not code points).

`select * from` error strings come from the Rust binary's `--check-config` and
must be measured, never guessed.

---

## 6a. `.env` precedence — measured, not assumed

`load()` walks CWD ancestors for `.env`, then `fromEnv()` reads the process
environment. dotenv **never overwrites a variable that is already set**, so:

```
already-exported shell/CI value   >   .env file value   >   CONFIG_DEFAULTS
```

Verified against the live binary. The repo's `backend/.env` ships
`CREDITS_PER_SECOND=2.0`, which overrides the Rust default of `6.0` and
therefore **fails** the production economics gate even though the default itself
is valid. With the documented valid example
(`CREDITS_PER_SECOND=6.0 DECART_USD_PER_SECOND=0.02 PLATFORM_MARGIN_RATIO=0.35
USD_NGN_RATE=1600`) the same config prints:

```
configuration valid: environment=production, secondary_product=secondary
```

(`RUST_ENV=production` must also be passed on the command line, because `.env`
ships `development` and a pre-set variable wins.)

---

### 6b. Verified traps in the `Config` layer (found by the parity harness)

- **`defaultConfig()` must populate every `Option<String>` field.** Omitting one
  makes `validate()` pass `undefined` to `http_url()` and throw a TypeError
  instead of returning a rule string. The Rust↔TS field diff that caught this is
  cheap and repeatable:
  ```bash
  grep -oP '^  pub \K[a-z_0-9]+(?=:)' backend/src/config.rs | sort   # 58
  ```
  The two lists must match one-for-one, in any casing.
- **`OTP_PEPPER` is a bare environment variable, not a `Config` field.** Rust
  reads it with `std::env::var` (`auth/otp.rs:17`), so a production fixture must
  set it in the process environment; it cannot be passed through
  `defaultConfig`.
- **A production test fixture must be valid except for the rule under test.**
  `http_url` (rule 35c) rejects a non-https `PUBLIC_BASE_URL` and the Mongo
  scheme rule rejects a non-TLS URI *before* the production block (rule 49)
  runs. A fixture that omits either silently tests a different rule.
- **Missing required fields print snake_case.** envy prints the serde field
  name, so `config error: missing value for field decart_api_key` — never
  camelCase and never the uppercase env key.

### 6c. The parity harness

`test/parity/config-surface.test.ts` runs the Rust binary and the TS process
with the same environment and asserts identical output, exit code and text. It
currently covers the `--check-config` success line, three refusal paths, the
shipped-secret exit code 101, and `load()`'s dotenv precedence. Extend it — do
not duplicate its mechanism elsewhere.

---

## 7. Database

`src/lib/db.ts` is complete and frozen. Supplies `Db`, both product handles, every
collection accessor, `ensureIndexes()` (38 index groups, 3 legacy migrations), the
production TLS assertion, `seedCatalogIfEmpty()` and `newId()`.

Collection names that are easy to get wrong:

| Accessor | Collection |
|---|---|
| `sessions()` | **`morph_sessions`** (primary only) |
| `sessionsSecondary()` | `sessions` (secondary) |
| `otps()` / `otpsSecondary()` | `otp_challenges` |
| `creditKeys()` | `credit_keys` |
| `ledger()` / `ledgerSecondary()` | `credit_ledger` |
| `paymentOrdersSecondary()` | `payment_orders` |

Fatal vs non-fatal index creation is preserved: uniqueness guards abort boot,
lookup indexes only warn.

Documents are read as raw BSON. Use `src/lib/document.ts` accessors
(`readString`, `readBool`, `readNumber`, `readDate`, `hasField`) — they reproduce
Rust's `Document::get_*` behaviour, where a wrong-typed field reads as absent
rather than throwing.

---

## 8. Auth

`src/auth/*` is complete and frozen.

- JWT: HS256 pinned on decode, `validate_aud=false` semantics (product binding is
  compared manually in the middleware), `leeway` 0, `typ` checked after signature
  validation with the messages `expected access token` / `expected refresh token`.
  Claims order is `sub, email, typ, iss, exp, iat, jti, aud, ver`.
- Access TTL 15 min, refresh 30 days (config-driven).
- Passwords: bcrypt cost 12, off the event loop, >72 bytes is a client error, a
  malformed hash **throws** rather than returning false (Rust depends on this),
  and a real dummy hash is generated once per process for the miss-path.
- OTP: HMAC-SHA256 with the OTP pepper, `verify_otp` is constant-time with a
  length-mismatch dummy comparison, codes are `len.clamp(6, 12)` digits.
- Middleware is **optional** auth. A token that decodes but fails any check is
  dropped (request continues as anonymous) — never rejected. Handlers enforce
  with `requireUser()`.
- The token's `aud` must exactly equal the request product. Aud-less tokens are
  rejected. A cross-product token is a 401, not a silent switch.
- The user-active cache is keyed by `(product, user_id, token_version)`, 10 s TTL,
  16,384 cap, and **never caches a miss** (the user may register within the TTL).

---

## 8a. Realtime: verified non-facts (do not port them)

Each of these was claimed during the port, checked against the Rust source, and
**does not exist**. They are listed so a future reader does not reintroduce them.

| Claim | Reality | Verified by |
|---|---|---|
| A 35 s first-frame watchdog | no such constant, no such test, anywhere in `backend/src/realtime/` | `grep -rn 'first.*frame\|FIRST_FRAME\|first_frame' backend/src/realtime backend/src/routes/streaming.rs` → no hits |
| Jitter on the reconnect backoff | `proxy.rs:803` and `proxy.rs:2363` are a plain `Duration::from_millis(50u64 << attempt)`; no `rand` in the file | `grep -rn 'jitter\|rand::' backend/src/realtime/proxy.rs` → no hits |
| `api_key` is 64 hex chars | `db/mod.rs:883-885` is `Uuid::new_v4().to_string()`, and `streaming.rs:1015` concatenates two of them, so the handshake token is **72 characters** (two dashed UUID4s) | read both lines |

`server_time` and `handshake_expires_at` are rendered by chrono's `to_rfc3339`,
which emits **nanosecond** precision and a `+00:00` offset. JavaScript has
millisecond precision, so the TS form emits six fewer sub-second digits: the same
instant, a different digit count. This divergence is unavoidable and is left
documented rather than "fixed" by padding zeros.

Integral f64s render without `.0` on the wire: the live oracle prints
`credits_per_second: 2`, `hd_multiplier: 1.5`, `usd_ngn_rate: 1600`, so a plain JS
number matches and no custom float formatter is needed.

## 7a. Documents are `DocumentRow`, not the driver's default schema

`src/lib/document.ts` provides the single definition every module must use:

```ts
import { idFilter, upd, readString, readBool, readNumber, readDate, hasField,
         type DocumentRow } from '../lib/document.js';
```

The driver types `_id` as `ObjectId` by default, but every id in this service is a
uuid4 **string** (`new_id()` is `Uuid::new_v4().to_string()`, `db/mod.rs:883-885`).
`DocumentRow extends Document { _id: string; [key: string]: unknown }` removes that
narrowing at the type level, and `src/lib/db.ts` types every accessor as
`Collection<DocumentRow>`, so a `_id` lookup or write needs no `as unknown as` cast
at any call site.

Do NOT declare a local `RowDoc`/`upd` per module — that was the first (correct but
duplicated) pattern eight route modules invented, and it has been consolidated into
the foundation. Declaring it again re-fragments the document shape.

## 7b. Route paths are declared WITHOUT the `/api/v1` prefix

`src/lib/http.ts::registerRoute` mounts `url: `/api/v1${def.path}`` because
`main.rs:488-490` keeps the whole service under one unified `/api/v1` scope. A route
module therefore declares `/payments/orders`, **not** `/api/v1/payments/orders` —
the latter produces `/api/v1/api/v1/...`. Both impl-payments and impl-commerce
independently landed this convention; it is now contract.

---

## 8b. Module ownership for the realtime surface

The Rust layout is unambiguous and is the ownership map:

| Rust file | Owns | TS file |
|---|---|---|
| `routes/streaming.rs` | the session state machine: `claim_session_slot`, `commitConnectingSlot`, `endSessionRowAndRelease`, `finishPendingSessionStop`, `reapStaleSessions`, `cleanupStartupOrphans`, `reconcile*`, billing watermark | `src/routes/streaming.ts` |
| `realtime/proxy.rs` | the WS surface: `realtime_ws`, `ProxyTasks`, `charge_user`, `claim_livekit_handshake`, `note_upstream_generation` | `src/realtime/proxy.ts` |
| `realtime/balance_ws.rs` | the balance push socket | `src/realtime/balance-ws.ts` |
| `routes/realtime.rs` (**10 lines**) | three `cfg.route(...)` registrations, nothing else | `src/routes/realtime.ts` — a thin upgrade adapter that imports from the module above |

`src/routes/realtime.ts` must contain no session, claim, billing or proxy logic
of its own; it wires `server.on('upgrade')` to the exported handlers.

---

## 8c. Float serialisation: `serde_json` is not Rust `Display`, and neither is JS

Three different renderings of the same value:

| Source | `f64` 2 | `f64` 100 | `u32` 750000 |
|---|---|---|---|
| Rust `Display` | `2` | `100` | `750000` |
| `serde_json` (the wire) | `2.0` | `100.0` | `750000` |
| `JSON.stringify` (this port) | `2` | `100` | `750000` |

Verified against the live oracle: `GET /api/v1/settings/credit-burn-rate` returns
`{"credits_per_second":2.0,"product":"livemorph"}`.

The difference is **presentational, not semantic**: both renderings parse to the
same number. It cannot be removed globally, because a single response body mixes
Rust `f64` fields (`amount_usd` → `2.0`) with `u32`/`i64` fields
(`amount_subunit` → `750000`) and a JS `number` carries no such distinction.

`src/lib/format.ts` exports `serdeJsonF64(value)` for the cases where byte parity
matters — it always keeps the decimal point and drops ryu's exponent `+`
(`1e+21` → `1e21`). Use it for a known `f64` field rather than blanket-applying
it, which would corrupt integer fields.

Two further unavoidable divergences of the same class (same instant, different
bytes):

- `chrono::to_rfc3339()` emits nanosecond precision; JS `Date` has milliseconds,
  so `server_time` loses the last six sub-second digits.
- `bson::DateTime` on a JSON surface renders as `{"$date":{"$numberLong":"<ms>"}}`
  in Rust and as a JS `Date`/ISO string here.

---

## 8d. Float fields are wrapped, not blanket-formatted

`src/lib/http.ts` now serialises every response body through `jsonSerialize()`,
which reproduces `serde_json` for the cases TypeScript cannot express. A handler
that returns a known Rust `f64` field wraps it:

```ts
jsonOk({ credits_per_second: jsonFloat(cfg.creditsPerSecond) })
// → {"credits_per_second":6.0,"product":"livemorph"}   byte-identical to the oracle
```

`jsonFloat()` / `JsonFloat` come from `src/lib/format.ts`; `serdeJsonF64()` is the
underlying renderer. The wrapping is **per-field and deliberate**, because the
same body mixes `f64` (`amount_usd` → `2.0`) with `u32`/`i64`
(`amount_subunit` → `750000`) and a JS `number` does not carry the distinction.
Blanket-formatting every number would corrupt the integer fields, which is a worse
divergence than the one it fixes. Rules:
- wrap a known Rust `f64` field;
- leave an `i64`/`u32`/`u64` field a plain number;
- never `String()` a `jsonFloat` and interpolate it into a template.

`jsonSerialize` also omits `undefined` members (matching
`skip_serializing_if`), emits explicit `null`, renders a `Date` as an ISO string,
and throws on a circular body instead of a `RangeError`.

---

## 9. Routes and startup

The route registration order in `main.rs` is part of the contract, and `payments
webhooks` is registered **before** `payments`. The route table itself (111 routes,
with per-route auth and rate limits) is in the domain specs.

Startup is a 20-step cascade in `index.ts`: dotenv → `Config::load()` →
`validate()` (hard fail with the exact message) → `init_secondary_id` → JWT
crypto provider → shipped-secret panics → Mongo connect (5 attempts, 5 s backoff)
→ `ensure_indexes` → orphan cleanup → reaper (60 s) → `--check-config` output
`configuration valid: environment={rustEnv}, secondary_product={secondaryId}`
→ listen → graceful shutdown.

`--check-config` is the config oracle and prints that exact line on success.

---

## 10. Tests

`bun test` is the runner (Jest-compatible). Black-box parity lives in
`test/parity/` and always compares against the running Rust oracle or its
`--check-config` binary; a parity test that does not run the oracle is a unit
test, not a parity test. Every Rust `#[cfg(test)] mod` must be
ported: in-file unit tests, the ignored Mongo tests, `tests/security_hardening.rs`,
the integration shell scripts, and the endpoint smoke script. Counts are recorded
in `docs/PRODUCTION_READINESS_EVIDENCE.md`, not hard-coded here.

**Never "fix" a passing Rust behaviour to match a test you wrote.** Three times in
one session the oracle disagreed with an expectation and the *test* was wrong.
When the oracle looks like a bug, document it in `PORT_JOURNAL.md` and move on.

Test helpers live in `test/helpers/`. `test/helpers/config.ts` exposes
`testConfig()` / `jwtTestConfig()` built on `defaultConfig()`.

---

## 11. Rules that are not negotiable

1. **No `any`.** `@typescript-eslint/no-explicit-any` is an error, and so are all
   five `no-unsafe-*` rules.
2. **No suppressions.** Not one `eslint-disable` comment exists in the tree and
   none may be added. `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`
   and `noUnusedLocals` are on because they map Rust's `Option` and
   panic-on-index semantics.
3. **No warnings.** `eslint . --max-warnings 0` and `tsc --noEmit` must both be
   silent. `console.info/debug` are banned; use `src/lib/logger.ts`, which is the
   `tracing` replacement.
4. **No production `bun:*` imports.** `start:dist` runs under Node; only
   `start`/`dev` run Bun.
5. **Bun, not npm.** `bun add`, `bun test`, `bun run`. Never `npm`.
6. **Everything goes to disk.** Decisions, traps and corrections live in
   `docs/PORT_JOURNAL.md` or `docs/PRODUCTION_READINESS_EVIDENCE.md`, never only
   in a conversation.
7. **Scratch probes live in the project root** (Bun cannot resolve a relative
   import from `/tmp`) **and are deleted** before a gate run.
8. **Ownership is exclusive.** No agent edits another agent's file. The
   foundation is read-only to everybody but the owner.