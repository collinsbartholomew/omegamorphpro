# Platform, plumbing, configuration and acceptance-gate specification

Status: **accepted after spot-verification** (owner verified 10 classes of claim directly against
`backend/src` on 2026-12-08; see §0).

Scope: `config.rs`, `main.rs`, `db/mod.rs`, `lib.rs`, `runtime_env.rs`, `error.rs`, `product.rs`,
`auth/{ratelimit,middleware,jwt,otp}.rs`, `services/{http_client,tokens,mail}.rs`,
`routes/health.rs`, plus the whole test/deployment harness in `backend/tests/`,
`backend/scripts/`, `verify.sh`, `Dockerfile`, `docker-compose.yml`, `.env.example`,
`.env.production.template`.

Audience: implementers of `backend-ts/` (Fastify 5.12.8, `mongodb` 7.10.0, `jsonwebtoken` 9.0.3,
`bcryptjs` 3, `nodemailer` 10, `ws` 8; `type: module`, Node >= 22, `noUncheckedIndexedAccess` and
`exactOptionalPropertyTypes` on).

---

## 0. Owner verification log (what was re-read to accept this document)

| Claim | Verified at | Result |
|---|---|---|
| `config_revision()` is `CONFIG_REVISION` env else `env!("CARGO_PKG_VERSION")`, cached | `src/config.rs:210-215` | confirmed |
| `default_model()` is `"lucy-2.1"` (NOT `lucy-2.6`) | `src/config.rs:278-280` | confirmed |
| `SHIPPED_TEST_JWT_SECRET` value + panic text | `src/main.rs:170-174` | confirmed |
| `SHIPPED_TEST_SECRETS[1]` ADMIN_SECRET value | `src/main.rs:177-180` | confirmed |
| `looks_like_placeholder` exact substring set | `src/main.rs:190-200` | confirmed |
| `INSTANCE_ID` = `simple().to_string()` (32 hex, no hyphens) | `src/lib.rs:24-25` | confirmed |
| `MAX_PROXY_SESSIONS = 1024`; `close_all` 250 ms per socket, code `Away`, reason `server shutdown` | `src/realtime/proxy.rs:1037,1098-1118` | confirmed |
| `USER_ACTIVE_TTL = 10s`, `USER_ACTIVE_CAP = 16_384` | `src/auth/middleware.rs:26-27` | confirmed |
| `credit_ledger` `{user_id,created_at}` fatal-ness varies by DB | `src/db/mod.rs:527-533` (both warn) and `:722-724` (secondary **fatal**) | confirmed |
| `MAX_BUCKETS = 65_536`; poisoned lock returns `false` | `src/auth/ratelimit.rs:13,139-143` | confirmed |

Everything else in this document comes from the platform analyst's full read of the same files.
Two items remain explicitly unverified and are flagged in §6.9.

---

## 1. `src/config.rs` (901 lines)

### 1.1 Module-level statics

```rust
pub static DOTENV_LOADED_PATH: OnceLock<Option<PathBuf>>;   // path only, never values
```

```rust
pub fn config_revision() -> &'static str {
    static R: LazyLock<String> = LazyLock::new(|| {
        std::env::var("CONFIG_REVISION").unwrap_or_else(|_| env!("CARGO_PKG_VERSION").into())
    });
    R.as_str()
}
```

`Config` is `#[derive(Debug, Clone, Deserialize)]` only: no `FromStr`, no custom serde impls, **no**
`deny_unknown_fields`. Env key = uppercase field name. Unknown env keys are silently ignored (which
is why `PAYSTACK_WEBHOOK_URL` in `backend/.env` is inert).

### 1.2 Field inventory (58 fields)

| # | Field | Type | default fn | Default |
|---|---|---|---|---|
| 1 | `host` | String | `default_host` | `"127.0.0.1"` |
| 2 | `port` | u16 | `default_port` | `3874` |
| 3 | `public_base_url` | String | `default_public_base` | `"http://127.0.0.1:3874"` |
| 4 | `mongodb_uri` | String | **required** | — |
| 5 | `mongodb_db` | String | `default_db` | `"livemorph"` |
| 6 | `secondary_product_id` | String | `default_secondary_product_id` | `"secondary"` |
| 7 | `mongodb_db_secondary` | String | `default_db_secondary` | `"secondary"` |
| 8 | `jwt_secret` | String | **required** | — |
| 9 | `jwt_access_ttl_secs` | i64 | `default_access_ttl` | `900` |
| 10 | `jwt_refresh_ttl_secs` | i64 | `default_refresh_ttl` | `2592000` |
| 11 | `otp_length` | u8 | `default_otp_len` | `8` |
| 12 | `otp_ttl_secs` | i64 | `default_otp_ttl` | `600` |
| 13 | `auth_max_attempts` | u32 | `default_max_attempts` | `5` |
| 14 | `auth_lockout_secs` | i64 | `default_lockout` | `60` |
| 15 | `jwt_issuer` | String | `default_issuer` | `"livemorph"` |
| 16 | `credits_per_second` | f64 | `default_cps` | `6.0` |
| 17 | `decart_usd_per_second` | f64 | `default_decart_usd_per_sec` | `0.02` |
| 18 | `platform_margin_ratio` | f64 | `default_platform_margin` | `0.35` |
| 19 | `signup_bonus_credits` | f64 | `default_signup_bonus` | `100.0` |
| 20 | `referral_credits` | `Option<f64>` | bare `#[serde(default)]` | `None` |
| 21 | `min_credits_to_start` | f64 | `default_min_start` | `5.0` |
| 22 | `hd_credit_multiplier` | f64 | `default_hd_mult` | `1.5` |
| 23 | `decart_api_key` | String | **required** | — |
| 24 | `decart_signaling_url` | String | `default_decart_url` | `"wss://api.decart.ai/v1/stream"` |
| 25 | `decart_default_model` | String | `default_model` | **`"lucy-2.1"`** |
| 26 | `decart_allowed_models` | `Option<String>` | bare | `None` |
| 27 | `stream_default_port` | u16 | `default_stream_port` | `4789` |
| 28 | `seed_starter_catalog` | bool | `default_true` | `true` |
| 29 | `paystack_secret_key` | `Option<String>` | bare | `None` |
| 30 | `paystack_public_key` | `Option<String>` | bare | `None` |
| 31 | `paystack_callback_url` | `Option<String>` | bare | `None` |
| 32 | `paystack_currency` | String | `default_pay_currency` | `"NGN"` |
| 33 | `nowpayments_api_key` | `Option<String>` | bare | `None` |
| 34 | `nowpayments_ipn_callback_url` | `Option<String>` | bare | `None` |
| 35 | `nowpayments_ipn_secret` | `Option<String>` | bare | `None` |
| 36 | `nowpayments_default_pay_currency` | String | `default_crypto_pay_currency` | `"usdttrc20"` |
| 37 | `google_client_id` | `Option<String>` | bare | `None` |
| 38 | `google_client_secret` | `Option<String>` | bare | `None` |
| 39 | `google_redirect_uri` | `Option<String>` | bare | `None` |
| 40 | `rust_env` | String | `default_rust_env` | **`"production"`** (fail closed) |
| 41 | `cors_origins` | `Option<String>` | bare | `None` |
| 42 | `allow_manual_payments` | bool | bare | `false` |
| 43 | `allow_credits_adjust` | bool | bare | `false` |
| 44 | `log_otp_codes` | bool | bare | `false` |
| 45 | `max_body_bytes` | usize | `default_max_body` | `8388608` (8 MiB) |
| 46 | `paystack_webhook_secret` | `Option<String>` | bare | `None` |
| 47 | `admin_secret` | `Option<String>` | bare | `None` |
| 48 | `usd_ngn_rate` | f64 | `default_usd_ngn` | `1600.0` |
| 49 | `flutterwave_secret_key` | `Option<String>` | bare | `None` |
| 50 | `flutterwave_public_key` | `Option<String>` | bare | `None` |
| 51 | `smtp_host` | `Option<String>` | bare | `None` |
| 52 | `smtp_port` | u16 | `default_smtp_port` | `587` |
| 53 | `smtp_username` | `Option<String>` | bare | `None` |
| 54 | `smtp_password` | `Option<String>` | bare | `None` |
| 55 | `smtp_from` | String | `default_smtp_from` | `"LiveMorph <noreply@livemorph.local>"` |
| 56 | `smtp_starttls` | bool | `default_true` | `true` |
| 57 | `ice_servers_json` | `Option<String>` | bare | `None` |
| 58 | `max_concurrent_sessions` | u32 | `default_max_sessions` | `1` |

Two defaults differ from `.env.example`: `decart_default_model` is `"lucy-2.1"` (the example ships
`lucy-2.6`) and `rust_env` is `"production"` (the example ships `development`).

### 1.3 `from_env()`

1. If `LIVEMORPH_ENV_FILE` is set:
   - `path.trim().is_empty()` => `Err("LIVEMORPH_ENV_FILE must not be empty")`.
   - `dotenvy::from_filename(&path)` uses the **raw untrimmed** `path`; error =>
     `format!("failed to load LIVEMORPH_ENV_FILE '{path}': {e}")`.
   - record `DOTENV_LOADED_PATH = Some(PathBuf::from(path))`, `env_loaded = true`.
2. Else `dotenvy::dotenv()` (walks CWD ancestors); `env_loaded = is_some()`.
3. If not loaded and `ALLOW_TEST_ENV == "1"` => load `.test.env`; on success record it.
4. `envy::from_env::<Config>()`.

**envy 0.4.2 semantics the port must reproduce:**

- Keys are lowercased before matching field names => env matching is case-insensitive.
- `deserialize_option` calls `visit_some` => a **present-but-empty** env var yields `Some("")`,
  never `None`. This is exactly why `load()` runs `norm()`.
- Numbers/bools use `str::parse::<T>()`: `bool` accepts only `"true"` / `"false"`
  (case-sensitive), so `ALLOW_MANUAL_PAYMENTS=1` is a **boot error** with message
  `provided string was not `true` or `false` while parsing value '1' provided by ALLOW_MANUAL_PAYMENTS`.
  `f64` accepts `NaN`, `inf`, `-inf` (hence the `is_finite` guards). Integer types reject signs,
  decimals and overflow.
- Missing required field => `missing value for field mongodb_uri`.
- Unknown keys ignored.

### 1.4 `load()` normalisation, in order

1. `public_base_url = public_base_url.trim()`; if empty => `format!("http://{}:{}", host, port)`.
2. `norm()` (trim; empty => `None`; else `Some(trimmed)`) applied to exactly these 19 optionals in
   this order: `decart_allowed_models`, `paystack_secret_key`, `paystack_public_key`,
   `paystack_callback_url`, `nowpayments_api_key`, `nowpayments_ipn_callback_url`,
   `nowpayments_ipn_secret`, `google_client_id`, `google_client_secret`, `google_redirect_uri`,
   `cors_origins`, `paystack_webhook_secret`, `admin_secret`, `flutterwave_secret_key`,
   `flutterwave_public_key`, `smtp_host`, `smtp_username`, `smtp_password`, `ice_servers_json`.
3. `jwt_secret = jwt_secret.trim()`; `decart_api_key = decart_api_key.trim()`.
4. If `MONGODB_DB_SECONDARY` env is absent **and** `secondary_product_id.trim()` is non-empty =>
   `mongodb_db_secondary = secondary_product_id.trim()`.
5. If not production and `jwt_secret == "change-me-to-a-long-random-string-at-least-32-chars"` =>
   replace with 64 lowercase hex chars (32 random bytes) and warn
   `JWT_SECRET is the shipped .env.example placeholder — generated a random per-boot dev secret; set a real JWT_SECRET`.

### 1.5 `bind_addr()` / `is_production()`

- `bind_addr() = format!("{}:{}", host, port)` (host untrimmed).
- `is_production()` = `!(rust_env.trim().to_ascii_lowercase() in {"development","dev","local","test"})`.
  Fail-closed: `staging`, typos and empty all mean production.

### 1.6 `validate()` rules in exact evaluation order (first failure wins)

Helpers (message text is asserted by tests):

```
pos(name, v)    -> "{name} must be a finite number > 0, got {v}"
nonneg(name, v) -> "{name} must be a finite number >= 0, got {v}"
```

`{v}` is Rust `f64` `Display`: `6.0` prints `6`, `6.5` prints `6.5`, `NaN` prints `NaN`.

| # | Condition | Exact error string |
|---|---|---|
| 1 | `pos(CREDITS_PER_SECOND)` | `CREDITS_PER_SECOND must be a finite number > 0, got {v}` |
| 2 | `pos(DECART_USD_PER_SECOND)` | `DECART_USD_PER_SECOND must be a finite number > 0, got {v}` |
| 3 | `pos(USD_NGN_RATE)` | `USD_NGN_RATE must be a finite number > 0, got {v}` |
| 4 | `paystack_currency.trim().to_uppercase()` not in {`NGN`,`USD`} | `PAYSTACK_CURRENCY must be NGN or USD, got '{paystack_currency}'` |
| 5 | `pos(HD_CREDIT_MULTIPLIER)` | `HD_CREDIT_MULTIPLIER must be a finite number > 0, got {v}` |
| 6 | `hd_credit_multiplier < 1.0` | `HD_CREDIT_MULTIPLIER must be >= 1.0` |
| 7 | `nonneg(SIGNUP_BONUS_CREDITS)` | `SIGNUP_BONUS_CREDITS must be a finite number >= 0, got {v}` |
| 8 | `nonneg(MIN_CREDITS_TO_START)` | `MIN_CREDITS_TO_START must be a finite number >= 0, got {v}` |
| 9 | `referral_credits == Some(r)` and `nonneg(r)` fails | `REFERRAL_CREDITS must be a finite number >= 0, got {v}` |
| 10 | `!platform_margin_ratio.is_finite()` or outside `[0.0, 0.9]` | `PLATFORM_MARGIN_RATIO must be in [0, 0.9], got {v}` |
| 11 | `services::billing::validate_production_economics(self)` errs (always `Ok` in dev) | `unsustainable catalog economics: {detail}; Require credits / CREDITS_PER_SECOND <= revenue_usd * (1 - PLATFORM_MARGIN_RATIO) / DECART_USD_PER_SECOND for every pack (token packs use the lower of their USD and NGN revenue). Adjust CREDITS_PER_SECOND, DECART_USD_PER_SECOND, PLATFORM_MARGIN_RATIO, USD_NGN_RATE, or catalog pricing; see backend/docs/ECONOMICS.md for a valid example` — see commerce spec for the full body |
| 12 | `otp_length` outside `6..=12` | `OTP_LENGTH must be 6..=12, got {otp_length}` |
| 13 | `max_concurrent_sessions < 1` | `MAX_CONCURRENT_SESSIONS must be >= 1, got {n}` |
| 14 | `max_body_bytes == 0` | `MAX_BODY_BYTES must be > 0` |
| 15 | `max_body_bytes > 64 * 1024 * 1024` | `MAX_BODY_BYTES must be <= 64 MiB, got {n}` |
| 16 | `otp_ttl_secs <= 0` or `auth_lockout_secs <= 0` | `OTP_TTL_SECS and AUTH_LOCKOUT_SECS must be > 0` |
| 17 | `otp_ttl_secs > 3600` | `OTP_TTL_SECS must be <= 3600 (1h), got {n}` |
| 18 | `auth_lockout_secs > 86400` | `AUTH_LOCKOUT_SECS must be <= 86400 (1d), got {n}` |
| 19 | `JWT_ACCESS_TTL_SECS` then `JWT_REFRESH_TTL_SECS` outside `1..=31_536_000` | `{name} must be in 1..=31536000 (1y), got {v}` |
| 20 | `jwt_access_ttl_secs > 86400` | `JWT_ACCESS_TTL_SECS must be <= 86400 (1d), got {v}` |
| 21 | `jwt_refresh_ttl_secs <= jwt_access_ttl_secs` | `JWT_REFRESH_TTL_SECS must be > JWT_ACCESS_TTL_SECS` |
| 22 | `auth_max_attempts < 1` | `AUTH_MAX_ATTEMPTS must be >= 1, got {v}` |
| 23 | `port == 0` | `PORT must be >= 1` |
| 24 | `host.trim().is_empty()` | `HOST must not be empty (use 127.0.0.1 for localhost-only)` |
| 25 | `mongodb_db == mongodb_db_secondary` | `MONGODB_DB and MONGODB_DB_SECONDARY must differ — they would merge both products' data` |
| 26 | `secondary_product_id.trim().is_empty()` | `SECONDARY_PRODUCT_ID must not be empty` |
| 27 | `secondary_product_id.trim().eq_ignore_ascii_case("livemorph")` | `SECONDARY_PRODUCT_ID must differ from the primary product id` |
| 28 | `secondary_product_id.trim().to_ascii_lowercase()` in {`lm`,`morph`,`live-morph`} | `SECONDARY_PRODUCT_ID must not be a livemorph alias (lm/morph/live-morph)` |
| 29 | `signup_bonus_credits > 1_000_000.0` | `SIGNUP_BONUS_CREDITS unreasonably large: {v}` |
| 30 | `valid_db_name(mongodb_db, "MONGODB_DB")` fails | see 30a-c |
| 31 | `valid_db_name(mongodb_db_secondary, "MONGODB_DB_SECONDARY")` fails | see 30a-c |
| 32 | `valid_db_name(secondary_product_id, "SECONDARY_PRODUCT_ID")` fails | see 30a-c |

`valid_db_name(name, field)` operates on `name.trim()`:

- 30a empty => `{field} must not be empty`
- 30b length `> 63` => `{field} too long (max 63 bytes), got {n} bytes`
- 30c first char in `['/','\\','.','"',' ','$','*','<','>',':','|','?']` =>
  `{field} contains invalid character {c:?}` (Rust char Debug => single-quoted, e.g. `'/'`)

| # | Condition | Exact error string |
|---|---|---|
| 33 | `decart_default_model.trim().is_empty()` | `DECART_DEFAULT_MODEL must not be empty` |
| 34 | `resolve_model(None)` errs | `DECART_DEFAULT_MODEL '{m}' is invalid for the configured model allowlist — every session would 400: {e}` |
| 35 | `http_url("PUBLIC_BASE_URL", public_base_url, is_production())` fails | see 35a-e |
| 36 | URL path not empty and not `/` | `PUBLIC_BASE_URL must be origin-only (no path) so REST and WebSocket routes cannot diverge` |
| 37 | URI not prefixed `mongodb://`/`mongodb+srv://`, or contains whitespace | `MONGODB_URI must be a valid mongodb:// or mongodb+srv:// URI without whitespace` |
| 38 | `ConnectionString::parse` fails | `MONGODB_URI is invalid: {e}` |
| 39 | `Url::parse(decart_signaling_url)` fails | `DECART_SIGNALING_URL must be an absolute ws(s) URL: {e}` |
| 40 | scheme not `ws`/`wss` or no host | `DECART_SIGNALING_URL must be an absolute ws(s) URL with a host` |
| 41 | `http_url` for `PAYSTACK_CALLBACK_URL`, `NOWPAYMENTS_IPN_CALLBACK_URL`, `GOOGLE_REDIRECT_URI` (each only when `Some`) | see 35a-e |
| 42 | Google fields partially set | `GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET and GOOGLE_REDIRECT_URI must be set together` |
| 43 | any trimmed non-empty CORS entry `== "*"` | `CORS_ORIGINS must not contain a wildcard '*'; list explicit origins` |
| 44 | CORS entry not `http(s)://` or unparseable / no host | `CORS_ORIGINS entry '{origin}' must be an absolute http(s):// URI with a host` |
| 45 | `auth_max_attempts > 1000` | `AUTH_MAX_ATTEMPTS must be <= 1000, got {v}` |
| 46 | `jwt_secret.len() < 32` | `JWT_SECRET must be >= 32 chars, got {n}` |
| 47 | `admin_secret` non-empty and equals `jwt_secret` | `JWT_SECRET must differ from ADMIN_SECRET` |
| 48 | `OTP_PEPPER` env non-empty and equals `jwt_secret` | `JWT_SECRET must differ from OTP_PEPPER` |

`http_url(name, value, production)` on the trimmed value:

- 35a parse fails => `{name} must be an absolute http(s) URL: {e}`
- 35b scheme not http/https or no host => `{name} must be an absolute http(s) URL with a host`
- 35c `production` and scheme != https => `{name} must use https:// in production`
- 35d username non-empty or password present => `{name} must not contain URL credentials`
- 35e query or fragment present => `{name} must not contain a query string or fragment`

Production-only block (runs only when `is_production()`), in order:

| # | Condition | Exact error string |
|---|---|---|
| 49a | `allow_credits_adjust \|\| allow_manual_payments` | `ALLOW_CREDITS_ADJUST / ALLOW_MANUAL_PAYMENTS must be false in production` |
| 49b | `!decart_signaling_url.starts_with("wss://")` | `DECART_SIGNALING_URL must be wss:// in production (a ws:// URL leaks DECART_API_KEY)` |
| 49c | `!public_base_url.starts_with("https://")` | `PUBLIC_BASE_URL must be https:// in production` |
| 49d | Mongo TLS: `tls_on = uri.starts_with("mongodb+srv://")`; each `&`-pair split on first `=` lowercased: `tls`/`ssl` => `tls_on = (v == "true")`; `tlsinsecure`/`tlsallowinvalidcertificates`/`tlsallowinvalidhostnames` with `v == "true"` => `insecure = true`; then `!tls_on` | `MONGODB_URI must enable TLS in production (mongodb+srv:// or ?tls=true / ?ssl=true)` |
| 49e | `insecure` | `MONGODB_URI must not set tlsInsecure/tlsAllowInvalidCertificates/tlsAllowInvalidHostnames in production` |
| 49f | any non-empty CORS entry not starting `https://` | `CORS_ORIGINS entries must be https:// in production` |
| 49g | `smtp_host.is_some()` and (`smtp_username` or `smtp_password` is `None`) | `SMTP_HOST requires SMTP_USERNAME and SMTP_PASSWORD` |
| 49h | `OTP_PEPPER` env absent or `len() < 16` | `OTP_PEPPER (>= 16 chars) is required in production` |
| 49i | `OTP_PEPPER == "livemorph-dev-otp-pepper-not-for-production"` | `OTP_PEPPER must not be the shipped dev fallback in production` |
| 49j | `admin_secret` absent or `len() < 16` | `ADMIN_SECRET (>= 16 chars) is required in production` |

| # | Condition | Exact error string |
|---|---|---|
| 50 | `smtp_host.is_some() && !smtp_starttls && smtp_port == 587` | `SMTP_STARTTLS must be true on port 587 (set SMTP_STARTTLS=true)` |
| 51 | `stream_default_port == 0` | `STREAM_DEFAULT_PORT must be >= 1` |
| 52 | `ice_servers_json` is `Some` and is not valid JSON | `ICE_SERVERS_JSON is not valid JSON: {e}` |
| 53 | parsed value is neither an array nor an object with an array `iceServers` | `ICE_SERVERS_JSON must be a JSON array or an object with an iceServers array` |

### 1.7 `resolve_model(requested?)`

```
requested = trim(requested) filtered for non-empty
selected  = requested ?? trim(decart_default_model)
model     = selected == "lucy-latest" ? "lucy-2.6" : selected
if model is empty                       -> Err("model must not be empty")
if decart_allowed_models is Some(s) and trim(s) is non-empty:
    if model in s.split(',').map(trim)  -> Ok(model)
    else                                -> Err("model '{model}' is not allowed")   // returns, never falls through
else:
    DEFAULTS = ["lucy-2.1", "lucy-2.5", "lucy-2.6", "lucy-restyle-2"]
    if model in DEFAULTS                -> Ok(model)
    else                                -> Err("model '{model}' is not allowed")
```

The `lucy-latest` alias applies to the configured default value too.

### 1.8 In-file unit tests (`mod tests`)

Fixture `cfg_with(allowlist, default_model)` builds a full `Config` literal
(`decart_signaling_url = "wss://api3.decart.ai/v1/stream"`, `port: 3001`,
`public_base_url: "http://127.0.0.1:3001"`, `jwt_secret: "x".repeat(64)`,
`decart_api_key: "your-key"`, `smtp_from: "noreply@x"`).

| Test | Assertion |
|---|---|
| `resolve_model_default_when_none_requested` | allowlist `lucy-2.1,lucy-2.5`, default `lucy-2.1` => `None` resolves to `lucy-2.1` |
| `resolve_model_rejects_unknown` | `Some("evil-model")` errors |
| `resolve_model_falls_back_to_default_set` | allowlist `None`, default `lucy-2.5`; `lucy-2.1` ok, `unknown` errors |
| `deployment_urls_are_validated` | bad `public_base_url` mentions `PUBLIC_BASE_URL`; `mongodb_uri = "http://127.0.0.1:27017"` mentions `MONGODB_URI`; `https://` signaling mentions `DECART_SIGNALING_URL` |
| `oauth_requires_a_complete_configuration` | only `google_client_id` set errors mentioning `GOOGLE_CLIENT_ID`; all three set validates |

---

## 2. `src/main.rs` (718 lines)

### 2.1 Startup sequence, exact order

1. `Config::load()`; on error print `config error: {e}` and
   `Copy .env.example → .env and fill required values.` to stderr, return `anyhow!(e)` (exit 1).
2. `product::init_secondary_id(&cfg.secondary_product_id)` (empty ignored).
3. `cfg.validate()`; error => `anyhow::bail!("invalid config: {e}")`.
4. `rustls::crypto::aws_lc_rs::default_provider().install_default()` result ignored.
5. tracing init: `EnvFilter::try_from_default_env()` else warn
   `invalid RUST_LOG — falling back to 'info'` and use `"info"`; `.with_target(true)`.
6. dotenv log: `Some(Some(path))` => `config: loaded dotenv file` with `path`; else
   `config: no dotenv file loaded (process environment only)`.
7. Startup safety block (§2.2), lines 58-168.
8. Shipped-secret / placeholder refusals (§2.3), lines 170-231, **before any DB contact**.
9. `--check-config` short-circuit (§2.4).
10. Economics gate (§2.5).
11. Mongo connect retry loop (§2.6).
12. `instance_id = INSTANCE_ID.as_str()`.
13. `cfg = Arc::new(cfg)`, `bind = cfg.bind_addr()`, `max_body = cfg.max_body_bytes`.
14. `proxy_tasks = web::Data::new(realtime::ProxyTasks::default())` plus a clone for the closure.
15. Startup session-claim reset (§2.8), before `HttpServer::run()`.
16. `billing::reconcile_orphaned_provisions(&db, &cfg)`: `Ok(n)` with `n > 0` =>
    `startup: reconciled orphaned provisions`; `Err(e)` => `startup: provision reconciler failed`.
17. Spawn the reaper (§2.9).
18. Start banner (§2.10).
19. `HttpServer::new(...)` (§2.11), `.shutdown_timeout(30)`,
    `.client_request_timeout(30s)`, `.bind(&bind)?`.
20. `let server = http.run(); let handle = server.handle();` spawn the shutdown task (§2.12);
    `server.await?`.

### 2.2 Startup warning / hard-fail block (lines 58-168)

| # | Condition | Effect | Message |
|---|---|---|---|
| 1 | `jwt_secret.len() < 32` | prod bail / dev warn | `JWT_SECRET must be at least 32 characters in production` / `JWT_SECRET is shorter than 32 characters — use a stronger secret in production` |
| 2 | `decart_api_key.starts_with("your-") \|\| is_empty()` | prod bail / dev warn | `DECART_API_KEY must be set in production` / `DECART_API_KEY is not set to a real key — realtime sessions will fail upstream` |
| 3 | prod and `allow_manual_payments` | bail | `ALLOW_MANUAL_PAYMENTS must be false in production` |
| 4 | prod and `allow_credits_adjust` | bail | `ALLOW_CREDITS_ADJUST must be false in production` |
| 5 | prod and `log_otp_codes` | bail | `LOG_OTP_CODES must be false in production` |
| 6 | prod and `public_base_url` empty or contains `127.0.0.1` or `localhost` | warn | `PUBLIC_BASE_URL looks local — OAuth redirects and payment callbacks will fail for real users` |
| 7 | prod and no `paystack_secret_key` | warn | `PAYSTACK_SECRET_KEY unset — paid checkout will fail` |
| 8 | `nowpayments_api_key` absent or empty | info | `NOWPAYMENTS_API_KEY unset — USDT/crypto checkout disabled` |
| 9 | exactly one of google id/secret non-empty | warn | `Google OAuth partially configured — set both GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET` |
| 10 | else both non-empty | info | `Google OAuth enabled` |
| 11 | prod and no `smtp_host` | warn | `SMTP_HOST unset — OTP email delivery will fail in production` |
| 12 | prod and both paystack secret and webhook secret absent/empty | warn | `Paystack secrets unset in production — card checkout and webhooks will fail` |
| 13 | prod and `nowpayments_api_key` non-empty and `nowpayments_ipn_secret` absent/empty | **bail** | `NOWPAYMENTS_IPN_SECRET required when NOWPAYMENTS_API_KEY is set in production` |
| 14 | prod and `admin_secret` absent or `< 16` | warn | `ADMIN_SECRET unset or short — Secondary admin APIs stay locked` |

### 2.3 Shipped-secret and placeholder refusals (all `panic!`: non-zero exit, no DB contact)

```rust
const SHIPPED_TEST_JWT_SECRET: &str =
    "gl8a/9Sf4LCg5aYL54ZZuyvv0IzPKvsGySi0aO7TjXzt2KFwaHe5RDgyi2RnQrHz";
const SHIPPED_TEST_SECRETS: &[&str] = &[
    "gl8a/9Sf4LCg5aYL54ZZuyvv0IzPKvsGySi0aO7TjXzt2KFwaHe5RDgyi2RnQrHz", // JWT_SECRET
    "DzdIHOMlGgcnTUGaUbsR+Ln0dO54fnOnhnStGdl6fyE=",                   // ADMIN_SECRET
];
fn looks_like_placeholder(value: &str) -> bool {
    let low = value.trim().to_ascii_lowercase();
    low.is_empty()
        || low.contains("change-me") || low.contains("changeme") || low.contains("your-")
        || low.contains("placeholder")
        || low.contains("replace_with") || low.contains("replace-with") || low.contains("replace with")
}
```

| Condition | Panic message |
|---|---|
| `jwt_secret == SHIPPED_TEST_JWT_SECRET` (**any** env) | `refusing to boot with the shipped .test.env JWT_SECRET — set a real JWT_SECRET` |
| prod and `admin_secret` in `SHIPPED_TEST_SECRETS` | `refusing to boot with the shipped .test.env ADMIN_SECRET in production — set a real ADMIN_SECRET` |
| prod and placeholder `JWT_SECRET` | `refusing to boot with a placeholder JWT_SECRET in production — set a real JWT_SECRET` |
| prod and placeholder `DECART_API_KEY` | `refusing to boot with a placeholder DECART_API_KEY in production — set a real key` |
| prod and placeholder in any of `PAYSTACK_SECRET_KEY`, `PAYSTACK_PUBLIC_KEY`, `PAYSTACK_WEBHOOK_SECRET`, `NOWPAYMENTS_API_KEY`, `NOWPAYMENTS_IPN_SECRET`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `ADMIN_SECRET` (only when `Some(v)` and `v` non-empty) | `refusing to boot with a placeholder {name} in production — set a real value` |
| prod and placeholder `OTP_PEPPER` (env read) | `refusing to boot with a placeholder OTP_PEPPER in production — set a real random pepper` |
| prod and `public_base_url.contains("yourdomain.com")` | `refusing to boot with the template PUBLIC_BASE_URL in production — set the real public API origin` |

### 2.4 `--check-config`

If any argv equals `--check-config`:

```
configuration valid: environment={rust_env}, secondary_product={secondary_id}
```

then return `Ok(())`. No DB contact, no reaper, exit 0. It runs **after** the panic block, so a
placeholder still refuses. `scripts/check-config.sh` execs exactly this.

### 2.5 Economics gate

`billing::validate_production_economics(&cfg).map_err(anyhow!)?` is repeated at the startup
boundary even though `validate()` already ran it. Then, when not production, each
`(name, funded, sold)` from `billing::underfunded_packs(&cfg)` logs:

```
warn!(pack = %name, funded_seconds = "{funded:.1}", sold_seconds = "{sold:.1}",
      "development pack sells more compute than it funds — production startup will reject this configuration")
```

### 2.6 Mongo connect retry

```rust
let mut attempt = 0u32;
loop {
    attempt += 1;
    match timeout(60s, Db::connect(&cfg)).await {
        Ok(Ok(db)) => break db,
        Ok(Err(e)) if attempt < 5 => warn!(error = %e, attempt, "mongo connect/init failed — retrying"),
        Err(_)     if attempt < 5 => warn!(attempt, "mongo connect/init timed out — retrying"),
        Ok(Err(e)) => return Err(e),
        Err(_)     => bail!("mongo connect/init timed out after 5 attempts"),
    }
    sleep(Duration::from_secs(1 << (attempt - 1))).await;
}
```

=> 5 attempts, 60 s each, sleeps **1, 2, 4, 8** s after attempts 1-4.

### 2.7 `INSTANCE_ID`

`src/lib.rs:24-25`: `pub static INSTANCE_ID: LazyLock<String> = LazyLock::new(|| Uuid::new_v4().simple().to_string());`
=> **32 lowercase hex chars, no hyphens**, one per process. Distinct from `db::new_id()` which is
the dashed uuid4 (36 chars).

### 2.8 Startup session-claim reset (inline, before the server runs)

Collections: primary `morph_sessions` (as `morph_sessions`), secondary `sessions`.
`single_instance = SINGLE_INSTANCE env == "1" || eq_ignore_ascii_case("true")`.

For each `(collection, users)` pair, in this order:

1. `cleanup_startup_orphans(coll, users, Some(tasks), now, instance_id, single_instance)`
   - `Ok(n)` with `n > 0` => `startup: marked orphaned sessions ended with durable stop barriers`
   - `Err(e)` => `startup session cleanup failed`
2. If `single_instance`: `acknowledge_single_instance_startup_stops(coll, users)`
   - `startup: acknowledged stopped upstreams from the previous single-instance process`
   - error => `startup: dead-owner stop acknowledgement failed`
3. `reconcile_stopping_session_ids_with_tasks(coll, users, Some(tasks), now)`
   - error => `startup: stopping-session reconciliation failed`
4. `reconcile_session_slot_claims(coll, users)`
   - error => `startup: safe active_sessions reconciliation failed`

Then `startup: replica-safe orphan session cleanup complete` at info.

Predicates used by `cleanup_startup_orphans` (see the streaming spec for full detail):
`ws_inactive = now - 90s`, `intent_stale = now - 300s`. Startup `end_reason` is
`"server_restart"`; reaper `end_reason` is `"reaper_timeout"`.

### 2.9 Reaper task (`actix_web::rt::spawn`, infinite loop)

Each tick sleeps **60 s first**, then `cutoff = now - 10 minutes`, then:

| # | Call | Success log | Failure log |
|---|---|---|---|
| 1 | `reap_stale_sessions(morph_sessions, users, Some(tasks), cutoff)` | `reaper: marked stale morph sessions as ended` (`count`) | `reaper: morph cleanup failed` |
| 2 | `reap_stale_sessions(sessions_secondary, users_secondary, Some(tasks), cutoff)` | `reaper: marked stale secondary sessions as ended` | `reaper: secondary cleanup failed` |
| 3 | both pairs: `reconcile_stopping_session_ids_with_tasks` | — | `reaper: stopping-session reconciliation failed` |
| 4 | both pairs: `reconcile_session_slot_claims` | `reaper: safely healed active_sessions claims` (`count > 0`) | `reaper: safe slot reconciliation failed` |
| 5 | `billing::reconcile_orphaned_provisions(&db, &cfg)` | — | `reaper: provision reconciler failed` (error) |
| 6 | `payments::sweep_pending_orders(&db, &cfg)` | `sweeper: provisioned paid orders` (`count > 0`) | `sweeper: pending-order sweep failed` (error) |

### 2.10 Start banner

```
info!(%bind, env = %cfg.rust_env, production = cfg.is_production(),
      secondary_product = product::secondary_id(),
      "Platform backend starting (LiveMorph + secondary product slot)")
```

### 2.11 App factory

Inside `HttpServer::new(move || { ... })`: clone `proxy_tasks`, `let cors = build_cors(&cfg);`

Scope `/api/v1` with `.configure(...)` in **this exact order (22 calls over 21 modules)**:

1. `routes::health`  2. `routes::bootstrap`  3. `routes::auth::configure_public`
4. `routes::auth::configure_protected`  5. `routes::catalog`  6. `routes::webrtc`
7. `routes::payments::configure_webhooks`  8. `routes::payments`  9. `routes::credits`
10. `routes::stream`  11. `routes::recording`  12. `routes::app`  13. `routes::realtime`
14. `routes::keys`  15. `routes::settings`  16. `routes::streaming`  17. `routes::referral`
18. `routes::creator`  19. `routes::activation`  20. `routes::public`
21. `routes::user_characters`  22. `routes::downloads`

`routes/mod.rs` declares 21 modules; no product-named scopes and no root aliases.

App wiring, in order:

```rust
App::new()
  .app_data(web::Data::new(cfg.clone()))
  .app_data(web::Data::new(db.clone()))
  .app_data(web::JsonConfig::default().limit(max_body))
  .app_data(web::PayloadConfig::default().limit(max_body))
  .wrap(auth::JwtAuth { config: cfg.clone(), db: db.clone() })
  .wrap(cors)
  .wrap(DefaultHeaders::new()
      .add(("X-Content-Type-Options", "nosniff"))
      .add(("X-Frame-Options", "DENY"))
      .add(("Referrer-Policy", "no-referrer"))
      .add(("Cache-Control", "no-store"))
      .add(("Permissions-Policy", "camera=(), microphone=(), geolocation=()"))
      .add(("Strict-Transport-Security", "max-age=31536000; includeSubDomains; preload")))
  .wrap(HtmlCsp)
  .wrap(Logger::new(r#"%a "%m %U" %s %b "%{User-Agent}i" %T"#))
  .app_data(proxy_tasks.clone())
  .service(api_v1)
```

**Middleware execution order is the reverse of registration:**
`Logger → HtmlCsp → DefaultHeaders → Cors → JwtAuth → routes`.

On the response path: handler / `AppError` → JwtAuth → Cors (adds the `Access-Control-*` headers)
→ DefaultHeaders (`insert_header` **overwrites**, so `Cache-Control: no-store` is always
present and identical) → HtmlCsp (inserts `Content-Security-Policy` last, seeing the handler's
final `Content-Type`) → Logger.

The source comment inside `main.rs` omits `HtmlCsp` from the list; the actual order includes it.
Reproduce the `wrap` calls, not the comment.

`HtmlCsp`:

```rust
let is_html = res.headers().get(CONTENT_TYPE).and_then(|v| v.to_str().ok())
    .map(|ct| ct.starts_with("text/html")).unwrap_or(false);
let csp = if is_html {
    "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'"
} else {
    "default-src 'none'; frame-ancestors 'none'"
};
res.headers_mut().insert(CONTENT_SECURITY_POLICY, HeaderValue::from_static(csp));
```

There is **no** `default_service` and no `/` route anywhere in `src/`, so unknown paths return
actix's default **404 with an empty body** while still carrying the security headers, CSP, CORS
and the access log line. Asserted: `/api/v1/this/does/not/exist` and `/legacy/root/path` are both
404.

### 2.12 Server options and graceful shutdown

```
.shutdown_timeout(30)
.client_request_timeout(Duration::from_secs(30))
.bind(&bind)?
```

Shutdown task: `shutdown_signal().await` => log
`shutdown signal received — closing realtime sessions gracefully` =>
`timeout(5s, tasks.close_all())` (result ignored) => `server_handle.stop(true).await` => `sleep(3s)`.

`shutdown_signal()`: unix registers `SignalKind::terminate()`; if registration fails, warn
`SIGTERM handler registration failed — falling back to ctrl_c only` and select on ctrl_c only;
otherwise select on ctrl_c or term. Non-unix: ctrl_c only.

`ProxyTasks::close_all()` (`src/realtime/proxy.rs:1098`): `mem::take` the registry under the mutex
(poisoned => return), `entry.stop.send(true)` for every entry, then for each entry with a socket
`timeout(250ms, session.close(CloseReason{ code: CloseCode::Away, description: Some("server shutdown") }))`.
Registry hard cap `MAX_PROXY_SESSIONS = 1024` (`proxy.rs:1037`); register returns `false` at cap.

### 2.13 `build_cors(cfg)`

Production:

- `origins = cors_origins.unwrap_or_default().split(',').map(trim).filter(non-empty)`
- empty => info `CORS: production with empty CORS_ORIGINS — denying browser cross-origin`,
  return `Cors::default()` (deny-all)
- else `Cors::default()`
  `.allowed_methods(["GET","POST","PUT","DELETE","OPTIONS"])`
  `.allowed_headers([AUTHORIZATION, ACCEPT, CONTENT_TYPE])`
  `.allowed_header("x-frontend-id")`, `"x-client-product"`, `"x-device-id"`, `"x-app-version"`
  `.max_age(3600)` then `.allowed_origin(origin)` per entry

Development: `Cors::default().allow_any_origin().allow_any_method().allow_any_header().max_age(3600)`.

`.supports_credentials()` is **never** called anywhere in `backend/src` (grep-verified), so
`Access-Control-Allow-Credentials` is never emitted. Preflights answer 200 with
`Access-Control-Allow-Origin`, `-Allow-Methods`, `-Allow-Headers`, `Access-Control-Max-Age`, plus
actix-cors default `Vary` headers.

### 2.14 `web::JsonConfig::default()` consequences

- Requires `Content-Type: application/json` (else 400).
- Malformed body => 400 (asserted: `not json` => 400).
- Body over `max_body_bytes` => 413.
- `web::PayloadConfig` limit applies to raw payload extractors.

---

## 3. `src/db/mod.rs` (885 lines)

### 3.1 `Db` struct and `connect()`

```rust
#[derive(Clone)]
pub struct Db {
    client: Client,          // keep-alive only (#[allow(dead_code)])
    pub db: Database,        // primary
    pub db_secondary: Database,
}
```

`connect(cfg)`:

1. `ClientOptions::parse(&cfg.mongodb_uri)?`
2. Production asserts: `None` or `Some(Tls::Disabled)` =>
   `bail!("MONGODB_URI must negotiate TLS in production (mongodb+srv:// or ?tls=true)")`;
   `Some(Tls::Enabled(t))` with `t.allow_invalid_certificates == Some(true)` =>
   `bail!("MONGODB_URI must not disable certificate/hostname verification in production")`.
3. `app_name = "livemorph-backend"`, `connect_timeout = 5s`, `server_selection_timeout = 10s`.
4. `Client::with_options(opts)?`
5. `client.database("admin").run_command({ping:1})?`
6. `db = client.database(mongodb_db)`, `db_secondary = client.database(mongodb_db_secondary)`.
7. `ensure_indexes().await?` (a `?` index failure aborts boot).
8. If `seed_starter_catalog` => `seed_catalog_if_empty().await?`.

### 3.2 Collection accessors

| Accessor | Collection | DB |
|---|---|---|
| `users()` | `users` | primary |
| `users_secondary()` | `users` | secondary |
| `access_keys_secondary()` | `access_keys` | secondary |
| `ledger_secondary()` | `credit_ledger` | secondary |
| `sessions_secondary()` | `sessions` | secondary |
| `payment_orders_secondary()` / `_typed()` | `payment_orders` | secondary |
| `refresh_tokens_secondary()` | `refresh_tokens` | secondary |
| `otps()` / `otps_secondary()` | `otp_challenges` | primary / secondary |
| `password_reset_tokens()` / `_secondary()` | `password_reset_tokens` | primary / secondary |
| `credit_keys()` / `credit_keys_secondary()` | `credit_keys` | primary / secondary |
| `characters()` / `characters_secondary()` | `characters` | primary / secondary |
| `user_characters()` / `_secondary()` | `user_characters` | primary / secondary |
| `sessions()` | **`morph_sessions`** | primary |
| `ledger()` | `credit_ledger` | primary |
| `refresh_tokens()` | `refresh_tokens` | primary |

Inline `db.collection::<Document>(...)` only: `payment_orders`, `background_selections`,
`creator_payouts`, `oauth_states`, `oauth_tickets`, `oauth_results`, `audit_log`,
`admin_directives`, `support_tickets`, `morph_sessions`.

### 3.3 `ensure_indexes()` complete inventory (execution order)

`Fatal` means `await?` and aborts boot. Non-fatal means `warn!` or `let _ =`.

| # | Collection | DB | Keys | Options | Fatal |
|---|---|---|---|---|---|
| 1 | users | primary | `{email:1}` | unique | **yes** |
| 2 | users | secondary | `{email:1}` | unique | **yes** |
| 3 | access_keys | sec | legacy migration 3.4a | — | **yes** (cursor errors) |
| 4 | access_keys | sec | `{key_hash:1}` | `name:"key_hash_uq_sparse"`, unique, sparse | **yes** |
| 5 | access_keys | sec | drop `key_1`, `key_hash_1` | ignore `IndexNotFound` | no (`failed to drop legacy access_keys index`) |
| 6 | users x2, payment_orders x2 | both | migration 3.4b | — | no (per-row `access_key hash migration failed for one row`) |
| 7 | access_keys | sec | `{device_id:1}` | — | no (`access_keys device_id index create failed (non-fatal lookup index)`) |
| 8 | otp_challenges | primary | `{email:1, product:1, created_at:-1}` | — | no (`otps email lookup index create failed (non-fatal)`) |
| 9 | credit_keys x2 | both | `{key_hash:1}` | `name:"key_hash_uq_sparse"`, unique, sparse | **yes** |
| 10 | credit_keys x2 | both | drop `key_hash_1`, `key_1` | ignore `IndexNotFound` | no |
| 11 | access_keys | sec | `{user_id:1}` | — | no |
| 12 | access_keys | sec | migration 3.4c then `{user_id:1}` | `name:"one_active_key_per_user"`, unique, partial `{active:true, user_id:{$type:"string",$gt:""}}` | **yes** |
| 13 | otp_challenges | primary | `{expires_at:1}` | TTL 0 | no |
| 14 | otp_challenges | sec | `{email:1,product:1,created_at:-1}` + `{expires_at:1}` TTL 0 | — | no |
| 15 | password_reset_tokens x2 | both | `{token_hash:1, product:1}` | — | no |
| 16 | password_reset_tokens x2 | both | `{expires_at:1}` | TTL 0 | no |
| 17 | morph_sessions | primary | `{user_id:1, started_at:-1}` | — | no (`sessions user lookup index create failed (non-fatal)`) |
| 18 | payment_orders | primary | `{provider_ref:1}` | unique, partial `{provider_ref:{$type:"string"}}` | **yes** |
| 19 | payment_orders | primary | `{user_id:1, created_at:-1}` | — | no |
| 20 | payment_orders | primary | `{status:1, created_at:-1}` | — | no |
| 21 | payment_orders | sec | `{status:1, created_at:-1}` | — | no |
| 22 | user_characters x2 | both | `{user_id:1, created_at:-1}` | — | no |
| 23 | refresh_tokens | primary | `{token_hash:1}` | unique | **yes** |
| 24 | refresh_tokens | primary | `{created_at:1}` | TTL `31_622_400` (366 d) | no; on error `collMod` fallback |
| 25 | refresh_tokens | sec | `{created_at:1}` | TTL same | no; `collMod` on `db_secondary` |
| 26 | refresh_tokens | sec | `{token_hash:1}` | `name:"uniq_token_hash_secondary"`, unique | **yes** |
| 27 | refresh_tokens x2 | both | `{user_id:1}` | — | no |
| 28 | background_selections x2 | both | `{user_id:1}` | unique | no |
| 29 | password_reset_tokens x2 | both | `{email:1}` | — | no |
| 30 | creator_payouts x2 | both | `{user_id:1}` | unique | no |
| 31 | payment_orders | sec | `{provider_ref:1}` | unique, partial `{provider_ref:{$type:"string"}}` | **yes** |
| 32 | credit_ledger | primary | `{user_id:1, created_at:-1}` | — | no (`ledger user lookup index create failed (non-fatal)`) |
| 33 | credit_ledger | sec | `{user_id:1, created_at:-1}` | — | no (`secondary ledger user lookup index create failed (non-fatal)`) |
| 34 | credit_ledger x2 | both | `{ref_id:1, kind:1}` | unique, partial `{ref_id:{$type:"string"}}` | **yes** |
| 35 | users x2 | both | `{google_sub:1}` | unique, partial `{google_sub:{$type:"string"}}` | **yes** |
| 36 | oauth_states | primary | `{expires_at:1}` | TTL 0 | no |
| 37 | oauth_tickets | primary | `{expires_at:1}` | TTL 0 | no |
| 38 | oauth_results | primary | `{created_at:1}` | TTL 900 | no |
| 39 | oauth_states / oauth_tickets / oauth_results | sec | same three (TTL 0 / 0 / 900) | — | no |
| 40 | morph_sessions | primary | `{user_id:1, status:1}` | — | no |
| 41 | morph_sessions | primary | `{ended_at:1}` | TTL `2_592_000` (30 d) | no |
| 42 | sessions | sec | `{ended_at:1}` | same TTL | no |
| 43 | sessions | sec | `{user_id:1, started_at:-1}` | — | no |
| 44 | sessions | sec | `{user_id:1, status:1}` | — | no |
| 45 | audit_log | **primary only** | `{user_id:1, at:-1}` | — | no |
| 46 | password_reset_tokens | sec | `{expires_at:1}` | TTL 0 (duplicate of 16) | no |
| 47 | characters | primary | `{id:1}` | unique, partial `{id:{$type:"string"}}` | **yes** |
| 48 | characters | sec | `{id:1}` | same | **yes** |
| 49 | users x2 | both | `{referral_code:1}` | unique, partial `{referral_code:{$type:"string"}}` | **yes** |
| 50 | credit_ledger | sec | `{user_id:1, created_at:-1}` | — | **yes** (third occurrence of this pattern on the secondary ledger) |
| 51 | payment_orders | sec | `{user_id:1, created_at:-1}` | — | no |
| 52 | morph_sessions | primary | `{status:1, last_activity_at:1}` | — | no |
| 53 | `sessions()` (= `morph_sessions`) | primary | `{status:1, last_activity_at:1}` | — | no (same as 52) |
| 54 | sessions | sec | `{status:1, last_activity_at:1}` | — | no |
| 55 | admin_directives x2 | both | `{kind:1, product:1, consumed:1, expires_at:1}` | — | no |
| 56 | admin_directives x2 | both | `{expires_at:1}` | TTL 0 | no |
| 57 | creator_payouts x2 | both | `{user_id:1}` (non-unique; duplicate of 30) | — | no |
| 58 | support_tickets x2 | both | `{product:1, created_at:-1}` | — | no |

Named indexes that must keep their exact names: `key_hash_uq_sparse` (access_keys **and**
credit_keys), `one_active_key_per_user`, `uniq_token_hash_secondary`.

Duplicate key patterns are intentional in the original and must be reproduced, including the case
where the same key pattern is non-fatal in one place and **fatal** in another (rows 32/33 vs 50).

### 3.4 Legacy migrations (run inside `ensure_indexes`, before dependent indexes)

**(a) access_keys plaintext -> hash (secondary only)**

```js
find({ key: { $exists: true }, key_hash: { $exists: false } })
// per row where both _id and key are strings:
updateOne({_id: id}, { $set: { key_hash: hash_token(key) }, $unset: { key: "" } })
```

Per-row error => `access_keys legacy key_hash migration failed for one row`.
`hash_token(t) = hex(HMAC-SHA256(key = OTP_PEPPER, msg = t))`, lowercase.

**(b) `access_key` -> `access_key_hash`** on `users` (primary), `users` (secondary),
`payment_orders` (primary), `payment_orders` (secondary):

```js
find({ access_key: { $exists: true }, access_key_hash: { $exists: false } })
updateOne({_id: id}, { $set: { access_key_hash: hash_token(access_key) }, $unset: { access_key: "" } })
```

Per-row error => `access_key hash migration failed for one row`.

**(c) active-license normalisation (secondary `access_keys`), before index 12**

```js
updateMany({ active: true, expires_at: { $lte: now } },
           { $set: { active: false, deactivated_reason: "expired", updated_at: now } })

aggregate([
  { $match: { active: true, user_id: { $type: "string", $ne: "" } } },
  { $sort: { user_id: 1, created_at: -1, _id: 1 } },
  { $group: { _id: "$user_id", key_ids: { $push: "$_id" } } },
])
// when ids.length > 1:
updateMany({ _id: { $in: ids.slice(1) }, active: true },
           { $set: { active: false, deactivated_reason: "superseded_license", updated_at: now } })
```

`expires_at` / `updated_at` are written as BSON `DateTime` from `Utc::now()`.

### 3.5 `seed_catalog_if_empty()`

`count_documents({})` on primary `characters`; if `> 0` return. One `now` reused for all five
documents, `insert_many`, then info `seeded starter character catalog`. `_id` equals `id`.

| `_id`/`id` | name | category | image | prompt | is_premium | is_starter | sort_order |
|---|---|---|---|---|---|---|---|
| `crimson-knight` | `Crimson Knight` | `Fantasy` | `qrc:/assets/starters/crimson-knight.webp` | `Armored knight in deep crimson plate, heroic stance` | `false` | `true` | 1 |
| `vampire-lord` | `Vampire Lord` | `Horror` | `qrc:/assets/starters/vampire-lord.webp` | `Elegant and deadly vampire noble in gothic attire` | `false` | `true` | 2 |
| `cyber-ronin` | `Cyber Ronin` | `Sci-Fi` | `""` | `Futuristic samurai with neon accents and chrome armor` | `true` | `true` | 3 |
| `forest-spirit` | `Forest Spirit` | `Fantasy` | `""` | `Ethereal guardian of the ancient woods, glowing runes` | `true` | `true` | 4 |
| `noir-detective` | `Noir Detective` | `Realistic` | `""` | `Hard-boiled private eye from the 1940s, trench coat, fedora` | `false` | `true` | 5 |

### 3.6 `new_id()`

`Uuid::new_v4().to_string()` => **dashed** uuid4 (36 chars). Do not conflate with `INSTANCE_ID`.

---

## 4. Compressed modules: every constant and literal

### 4.1 `src/lib.rs` (25 lines)

`pub mod auth, config, db, error, models, product, realtime, routes, runtime_env, services;` plus
`INSTANCE_ID` (§2.7).

### 4.2 `src/runtime_env.rs` (104 lines)

Cached once per process in a `LazyLock<HashMap<&'static str, String>>` over exactly:
`SUPPORT_EMAIL`, `APP_LATEST_VERSION`, `APP_DOWNLOAD_URL`, `APP_UPDATE_NOTES`,
`APP_UPDATE_SHA256`, `APP_FORCE_UPDATE`, `APP_MAINTENANCE`, `DASHBOARD_NOTIFICATION_TITLE`,
`DASHBOARD_NOTIFICATION_MESSAGE`, `DOWNLOAD_URLS` (missing => `""`).

`fn flag(raw) = raw == "1" || raw.eq_ignore_ascii_case("true")` (`"TRUE"`/`"True"` accepted;
`"yes"`/`"0"` are not).

| Fn | Behaviour |
|---|---|
| `support_email()` | empty => `"support@platform.local"` |
| `app_latest_version()` | empty => `env!("CARGO_PKG_VERSION")` = `"1.8.0"` |
| `app_download_url()`, `app_update_notes()`, `app_update_sha256()` | raw (may be `""`) |
| `app_force_update()`, `app_maintenance()` | `flag()` of the cached value |
| `dashboard_notification_title()`, `_message()` | empty => `None`, else `Some` |
| `download_items()` | `LazyLock<Vec<DownloadItem>>` |

`DownloadItem { id, name, url, mime }`. `download_items()`: `DOWNLOAD_URLS` split on `,`, keep
entries whose trim is non-empty, `enumerate()`:

- `id = "dl-{i+1}"` (1-based)
- `name = DOWNLOAD_NAME_{i+1}` else `"Tutorial {i+1}"`
- `url = v.trim()`
- `mime = DOWNLOAD_TYPE_{i+1}` else `"video/mp4"`

### 4.3 `src/error.rs` (114 lines)

Body: `{"error": <code>, "message": <msg>}`, always `Cache-Control: no-store`.

| Variant | Status | `error` | `message` |
|---|---|---|---|
| `Unauthorized(m)` | 401 | `unauthorized` | `unauthorized: {m}` |
| `PaymentRequired(m)` | 402 | `payment_required` | `payment required: {m}` |
| `Forbidden(m)` | 403 | `forbidden` | `forbidden: {m}` |
| `NotFound(m)` | 404 | `not_found` | `not found: {m}` |
| `BadRequest(m)` | 400 | `bad_request` | `bad request: {m}` |
| `Conflict(m)` | 409 | `conflict` | `conflict: {m}` |
| `RateLimited(m, retry)` | 429 | `rate_limited` | `rate limited: {m}` + `Retry-After` and `X-RateLimit-Reset` = `retry.unwrap_or(60)` |
| `InsufficientCredits` | 402 | `insufficient_credits` | `insufficient credits` |
| `Internal(detail)` | 500 | `internal` | always `internal error` + `tracing::error!(error = %detail, "internal error")` |

Conversions:

- `reqwest::Error` => `Internal("upstream request failed")`, logs `upstream http error`
- `serde_json::Error` => `Internal("invalid json")`, logs `serde error`
- `mongodb::error::Error` => `Internal("database error")`, logs `mongodb error`
- `jsonwebtoken::errors::Error` => `Unauthorized("invalid token")` (no log; never echoes the JWT
  error kind)

`pub type AppResult<T> = Result<T, AppError>;`

### 4.4 `src/product.rs` (124 lines)

- `pub const DEFAULT_SECONDARY_ID: &str = "secondary";`
- `static SECONDARY_ID: OnceLock<String>`; `init_secondary_id(id)` trims, ignores empty and
  ignores later calls; `secondary_id()` falls back to `"secondary"`.
- `enum ProductId { LiveMorph, Secondary }` (`Copy`, `PartialEq`, `Eq`).
- `as_str()`: `"livemorph"` / `secondary_id()` (dynamic, cannot be a TS `const`).
- `parse(raw)`: trim, then ASCII-lowercase match: `livemorph|lm|morph|live-morph` => LiveMorph;
  `secondary|sec|second|product2|p2` => Secondary; else `eq_ignore_ascii_case(secondary_id())`
  => Secondary; else `None`.
- `from_headers_query(headers, query)`: first of `X-Frontend-Id`, `x-frontend-id`,
  `X-Client-Product`, `x-client-product` whose value parses wins; else for each `&`-pair split on
  the first `=`, key exactly `product` or `frontend_id` (case-sensitive) whose value parses; else
  `LiveMorph`. Query values are **raw, not percent-decoded**.
- `from_request(req) = from_headers_query(req.headers(), req.query_string())`.
- `Display = as_str()`.

### 4.5 `src/auth/ratelimit.rs` (338 lines)

```rust
type RateMap = HashMap<(String, String), (Vec<Instant>, Instant)>;  // (timestamps, last_seen)
const MAX_BUCKETS: usize = 65_536;
```

`check_rate_limit(ip, action, max_requests: u32, window_secs: u64) -> bool`:

1. poisoned `MAP` lock => **return `false`** (fail closed).
2. `window = Duration::from_secs(window_secs.max(1))`; `now = Instant::now()`.
3. Global sweep is due when `LAST_SWEEP` is `None` or `now - last >= window`; on due set
   `last = now`. If `LAST_SWEEP` is poisoned, skip the sweep this round. When due and the map is
   non-empty: retain buckets dropping timestamps with `now - t >= window`, drop empty buckets,
   then while `len > MAX_BUCKETS` evict the bucket with the smallest `last_seen`.
4. If `len >= MAX_BUCKETS`: retain only buckets holding a live timestamp.
5. If still `>= MAX_BUCKETS`: collect `(key, last_seen)`, sort ascending by `last_seen`,
   `evict = (len / 10).max(1)`, remove the first `evict`.
6. `key = (ip.to_lowercase(), action.to_string())`; `entry.or_insert_with(|| (vec![], now))`;
   `timestamps.retain(inside window)`; `*last_seen = now`.
7. `timestamps.len() >= max_requests as usize` => `false` (no push); else push `now` => `true`.

`client_ip(req) -> String`:

- `static TRUSTED: LazyLock<Vec<IpAddr>>` from `TRUSTED_PROXY_IPS` split on `,`, `trim().parse()`
  (bad entries dropped), drop `is_unspecified()`, IPv4-mapped IPv6 => IPv4.
- `peer = req.peer_addr().map(|a| a.ip()).unwrap_or(IpAddr::from([0,0,0,0]))`, same v4-mapped
  normalisation.
- If trusted list is non-empty and contains `peer`: read `x-forwarded-for`, split on `,`, trim,
  drop empty, **reverse**, first entry that parses and is not trusted => return it; unparseable
  entries are skipped; trusted hops continue.
- `X-Real-IP` is never used. Fallback `peer.to_string()`.

`ws_origin_ok(req, cfg) -> bool`:

- No `origin` header => `true`.
- Parse fails or no host => `false`.
- `origin_scheme = ws => http, wss => https, s => s`; matches `public_base_url` when scheme equal,
  host equal ignoring ASCII case, and `port_or_known_default()` equal => `true`.
- Else any non-empty `cors_origins` entry `eq_ignore_ascii_case(origin)` => `true`.
- Else `false`. The `Host` header is never consulted.

Unit tests: `allows_within_window`, `separate_actions_are_independent`, `separate_ips_are_independent`,
`expires_after_window` (1100 ms sleep, `window_secs = 1`), `xff_ignored_when_no_trusted_proxies`,
`no_xff_uses_peer_addr`, `ws_origin_matches_base_url_exact`,
`ws_origin_allows_cors_list_and_no_origin`, `ws_origin_accepts_native_websocket_scheme`.

### 4.6 `src/auth/middleware.rs` (251 lines)

```rust
static USER_ACTIVE_CACHE: LazyLock<Mutex<HashMap<(String, String, i64), (bool, Instant)>>>; // (product, sub, ver)
const USER_ACTIVE_TTL: Duration = Duration::from_secs(10);
const USER_ACTIVE_CAP: usize = 16_384;
```

- `cached_user_active(product, sub, ver)` => `Some(active)` when entry age `< 10s`.
- `put_user_active(...)`: when `len >= CAP`, evict the single oldest entry before inserting; then
  insert `(active, now)`.
- `invalidate_user_active(product, sub)`: retain keys where **not**
  (`cp == product.as_str() && cs == sub`), dropping all `ver` variants for that user.
- `AuthUser { user_id, email }` is inserted into request extensions.
- `parse_bearer_token(header)`: `h = header.trim()`; `h.get(..7)` must exist and
  `eq_ignore_ascii_case("bearer ")`; then `h.get(7..)?.trim()` filtered non-empty. Byte-safe
  (`str::get`) so multibyte input never panics. Tests: `bearer_parsing` (`"Bearer abc.def"` and
  `"bearer  abc.def "` => `"abc.def"`, `"BEARER abc"` ok, `"Basic abc"` => None, `"Bearer"` =>
  None, `"Bearer "` => None, `""` => None), `bearer_parsing_never_panics_on_multibyte`.

`JwtAuth` is **optional auth and never rejects**. When an `Authorization` header is present and
parseable:

1. `decode_access(cfg, token)`; on error silently continue unauthenticated (no log).
2. `req_product = ProductId::from_headers_query(...)`.
3. `claims.aud.as_deref() != Some(req_product.as_str())` => warn
   `cross-product/aud-less token rejected` (aud-less tokens are rejected).
4. Else `token_product = ProductId::parse(req_product.as_str()).unwrap_or(req_product)`; store =
   secondary users collection for Secondary, primary for LiveMorph.
5. `cached_user_active(...)`; on miss `find_one({_id: claims.sub})` (`.ok().flatten()`, so a DB
   **error** behaves like a miss): `Some(u)` => `a = u.is_active && u.token_version == claims.ver`,
   `put_user_active`, `Some(a)`; `None` => `None` (never cached, no negative caching).
6. `Some(true)` => insert `AuthUser`; `Some(false)` => warn `stale/deactivated token rejected`;
   `None` => warn `token for unknown user rejected`.

`require_user(req)` => `Unauthorized("not authenticated")`.

### 4.7 `src/services/http_client.rs` (26 lines)

`shared()` returns a cloned `reqwest::Client` built once in an `OnceLock`: `timeout(30s)`,
`pool_max_idle_per_host(8)`, `redirect(Policy::none())`. On builder failure rebuild with only
`timeout(30s)` + `Policy::none()` and `.expect("reqwest client with fixed options must build")`.

### 4.8 `src/services/tokens.rs` (27 lines)

`provision_order(db, cfg, order)` => `billing::settle_and_provision(...)`;
`provision_order_in(db, cfg, order, storage)` => `billing::settle_and_provision_in(...)`.

### 4.9 Supporting modules the plumbing depends on

`src/auth/jwt.rs`: `Claims { sub, email, typ, iss, exp, iat, jti, aud: Option<String> (#[serde(default)]), ver: i64 (#[serde(default)]) }`.
`issue_pair_for(cfg, user_id, email, product, ver) -> TokenPair { access_token, refresh_token, expires_in }`
where `expires_in = cfg.jwt_access_ttl_secs`; both tokens carry `aud = Some(product)`,
`jti = uuid4 dashed`, `iss = cfg.jwt_issuer`, HS256. Decoders: `Validation { leeway: 0, ..Default::default() }`,
`algorithms = [HS256]`, `validate_aud = false`, `set_issuer([cfg.jwt_issuer])`; then
`typ != "access"` => `Unauthorized("expected access token")`, `typ != "refresh"` =>
`Unauthorized("expected refresh token")`. Tests: `alg_none_token_is_rejected`,
`wrong_alg_rs256_rejected`, `wrong_secret_rejected`, `refresh_token_rejected_by_access_decoder`.

`src/auth/otp.rs`: pepper `LazyLock` accepts `OTP_PEPPER` only when `len >= 16`, else warns
`OTP_PEPPER unset/short — using dev-only pepper; set a >=16-char OTP_PEPPER in production` and
uses `b"livemorph-dev-otp-pepper-not-for-production"`. `generate_otp(len)` clamps to `6..=12`,
digits `0-9`. `hash_otp` = lowercase hex HMAC-SHA256. `verify_otp` is constant-time.
`validate_email` error is `BadRequest("invalid email")`.

`src/services/streaming.rs`: `streaming_disabled_by_operator()` =
`STREAMING_UNAVAILABLE == "1" || eq_ignore_ascii_case("true")`. `streaming_available(cfg)` =>
`(false, Some("Streaming is unavailable at the moment. Please try again later."))` when the flag
is set; `(false, Some("AI engine is not configured yet. Please try again later."))` when
`decart_api_key` is empty or starts with `your-`; else `(true, None)`.

`src/services/mail.rs`: `const BRAND: &str = "LiveMorph";` `const MAILER_ID: &str = "LiveMorph/1.8 (transactional)";`
`unsubscribe_email()` cached: `SMTP_UNSUBSCRIBE_EMAIL` when it validates as an email, else (only
when non-empty) warn `SMTP_UNSUBSCRIBE_EMAIL is not a valid address — using fallback` and
`"support@livemorph.com"`. Missing `smtp_host` (including `Some("")`): production =>
`Err(Internal("SMTP_HOST is not configured"))`; dev => info `SMTP_HOST unset — OTP email skipped (dev mode)`
and `Ok(())`. `ttl_minutes = ((otp_ttl_secs + 59) / 60).max(1)`.

`src/routes/health.rs`:

- `GET /api/v1/health` (public): 5 s `LazyLock` ping cache over both DBs; body
  `{"status": "ok"|"degraded", "version": "1.8.0", "mongo_secondary": bool}`; 200 only when both
  pings succeed, else 503.
- `GET /health/live` => `{"status":"ok"}` 200.
- `GET /app/version` => `{"version":"1.8.0","name":"platform-backend","products":["livemorph","<secondary>"]}`.
- `GET /metrics` => `require_user` (401), IP rate limit `("metrics", 10, 60)` =>
  `RateLimited("too many metrics requests", None)`, constant-time `x-admin-secret` compare
  (empty expected => `Forbidden("admin secret required")`), body
  `{users, live_sessions, credits_per_second, version}` where `live_sessions` counts
  `morph_sessions` with `status` in `["connecting","live","generating"]`.

Model shapes needed for BSON parity:

- `User { _id, email, password_hash?, google_sub?, display_name, phone?, credit_balance f64, bonus_balance f64, tier, product (default "livemorph"), access_key_hash?, plan?, device_id?, referral_code?, referred_by?, referral_earned? f64, is_active bool, token_version i64, created_at DateTime, updated_at DateTime, last_login_at? DateTime, active_sessions i32 }`.
  `User::new` lowercases the email, falls back to the local part before `@` for `display_name`,
  `tier "free"`, `bonus_balance = signup_bonus`, `referral_code = Some(code_for_email(email))`,
  `id = uuid4 dashed`.
- `MorphSession { _id, user_id, model, decart_session_id?, status, started_at DateTime, ended_at? DateTime, generation_seconds f64, credits_charged f64, end_reason?, prompt?, character_id?, tier }`.
- `Character { _id, name, category, image, prompt, is_premium, is_starter, sort_order i32, created_at DateTime<Utc> }`;
  `CharacterPublic` renames `_id` to `id` and omits `sort_order` and `created_at`.

`Cargo.toml`: `livemorph-backend 1.8.0`, edition 2021, `rust-version = "1.88"`; `actix-web 4`,
`actix-cors 0.7`, `actix-ws 0.4`, `mongodb 3`, `bson 2` (`chrono-0_4`), `jsonwebtoken 11`
(`rust_crypto`), `bcrypt 0.19`, `rand 0.10`, `sha2 0.11`, `hmac 0.13`, `uuid 1`, `dotenvy 0.15`,
`envy 0.4`, `tracing-subscriber 0.3`, `reqwest 0.13` (rustls), `lettre 0.11`, `rustls 0.23`
(aws-lc-rs + ring), `subtle 2`. Release profile: `lto = true`, `codegen-units = 1`, `strip = true`.

---

## 5. Test and deployment harness (the acceptance gate)

### 5.1 `backend/tests/integration_tests.sh` (535 lines)

`BASE=${BASE:-http://127.0.0.1:3874}`, `P2_ID=${P2_ID:-secondary}`, `TIMEOUT="--max-time 60"`.
Counters `PASS`/`FAIL`/`WARN`. `check(name, regex, body)` greps the body; `check_code(name, expected, actual)`
compares strings; `curl_code` retries once after `sleep 2` when the code is `000`.
`TEST_ID="test_$(date +%s)_$$"`, `LM_EMAIL="lm_${TEST_ID}@test.local"`, `LM_PASS="TestPass123!"`,
`P2_EMAIL="p2_${TEST_ID}@test.local"`, `P2_PASS="P2TestPass123!"`,
`P2_HDR=(-H "X-Frontend-Id: $P2_ID")`, `LM_HDR=(-H "X-Frontend-Id: LiveMorph")`.
`ADMIN_SECRET` precedence: env, then parsed from `backend/.env`, then
`DzdIHOMlGgcnTUGaUbsR+Ln0dO54fnOnhnStGdl6fyE=`. Exit code is `FAIL`.

| § | Check | Request | Assertion |
|---|---|---|---|
| 1 | `GET /api/v1/health returns ok` | `GET /health` | `"status":"ok"` |
| 1 | `Health: mongo secondary up` | same | `"mongo_secondary":true` |
| 1 | `GET /api/v1/bootstrap (P2)` | `GET /bootstrap` + P2 | `credits_per_second\|product` |
| 1 | `P2 bootstrap advertises /api/v1 keys` | same | `api/v1/keys/validate` |
| 1 | `GET /api/v1/bootstrap (LM)` | `GET /bootstrap` + LM | `credits_per_second` |
| 2 | `POST /auth/register (P2) returns access_token` | `{email,password,name:"Test P2 User",accepted_terms:true}` | `"access_token"` |
| 2 | token presence (not a `check`) | — | increments PASS when non-empty |
| 2 | `POST /auth/login (P2) returns access_token` | `{email,password}` | `"access_token"`; overwrites `P2_TOKEN`/`P2_REFRESH` |
| 2 | `POST /auth/login wrong password → 401` | `wrongpassword` | code `401` |
| 3 | `POST /auth/refresh (P2)` | `{refresh_token}` when non-empty | `"access_token"`, else WARN |
| 4 | `POST /auth/password-reset-request` | `{email}` | `ok\|message` |
| 4 | token scrape | `grep -oP 'reset_token=\K[a-f0-9]+' "${BACKEND_LOG:-/tmp/backend.log}" \| tail -1` | non-empty => PASS else WARN |
| 4 | `POST /auth/password-reset success` | `{token,password:"NewTestPass456!",email}` | `ok\|success` |
| 4 | `P2 login with new password` | `NewTestPass456!` | `"access_token"` |
| 5 | `POST /keys/dev-issue (P2)` | no product header, `{plan:"creator",admin_secret}` | `key\|access_key` |
| 5 | `POST /keys/validate (P2)` | P2 + Bearer, `x-device-id: test-device-001`, `{key,device_id}` | `"valid":true` |
| 5 | `GET /keys/status (P2)` | P2 + Bearer | `"valid":true\|"valid":false\|access_key` |
| 5 | `POST /keys/validate without product header → 401` | Bearer P2 token, `{}`, **no** product header | `401` |
| 6 | `GET /credits/balance (P2)` x2 | P2 + Bearer | `credit_balance` |
| 6 | `POST /streaming/session-start (P2)` | `{model:"lucy-2.1"}` | `session_id` |
| 6 | `POST /streaming/end (P2)` | `{session_id,reason:"test"}` | `ok` |
| 6 | 11 unauth GETs | `settings/{plans,credit-burn-rate,platform-settings,payment-gateway,crypto,streaming-availability,api-endpoint,dashboard-maintenance,dashboard-notification}`, `streaming/background-presets`, `public/feature-flags` | non-empty body |
| 7 | `GET /starter-pack/status (authed)` then no-auth | P2 + Bearer / none | `200` / `401` |
| 7 | `POST /activation/pay (P2)` | `{plan_id:"creator",email}` | `order_id` |
| 7 | `POST /starter-pack/pay (P2)` | `{plan_id:"starter"}` | `order_id` |
| 8 | `GET /referral/my-code (P2)` | P2 + Bearer | `code` |
| 8 | `POST /creator/payout-details (P2)` | `{account_name,bank_name,account_number}` | `ok\|details` |
| 8 | `POST /support/tickets (P2)` | `{subject,message}` | `ticket_id` |
| 8 | `GET /referral/my-code without token → 401` | none | `401` |
| 9 | `POST /credits/add (P2 admin)` | `{amount:1000,admin_secret}` | `balance\|ok\|total` |
| 9b | `POST /credits/keys/issue` | no product header, `{admin_secret,credits:250,product}` | `keys` |
| 9b | `POST /credits/add redeem key` | `{credit_key}` | `"total"\|"ok"` |
| 9b | reuse key → 409 | same body again | `409` |
| 9c | dev-issue `starter` then `keys/validate` with `x-device-id: upgrade-test-device` | result ignored (`\|\| true`) | prerequisite |
| 9c | `POST /upgrade/pay starter→creator order` | `{plan_id:"creator",email}` | `order_id` |
| 9c | upgrade discount | same body | `"amount_usd":50` |
| 10 | `POST /credits/burn (P2)` | `{amount:1.0,reason:"integration_test"}` | `total\|ok` |
| 11 | `POST /update/check` | `{version:"1.8.0",platform:"linux"}` | `latest\|force\|update` |
| 12 | `POST /auth/register (LM)` | `{email,password,display_name:"Test LM",accepted_terms:true}` | `access_token\|conflict\|success` |
| 12 | `POST /auth/login (LM)` / `GET /credits/balance (LM)` | LM | `access_token` / `total\|credit_balance` |
| 12 | `GET /catalog` / `GET /payments/packages` | LM | `characters\|id` / `packages\|paystack` |
| 12 | `POST /credits/purchase (LM legacy) → 403` | `{plan_id:"starter",method:"manual"}` | `403` |
| 12b | `POST /auth/register (P2 signup)` | new `le2_<id>` email, `{email,password,phone:"08012345678",name:"Signup User",accepted_terms:true}` | `"access_token"` |
| 12b | `POST /auth/logout_all` then re-login with the **original** password | P2 + Bearer | `200`, replace `P2_TOKEN` |
| 12b | `POST /payments/orders/verify (no body) → 400` / `GET /payments/orders/nonexistent-order → 404` | — | `400` / `404` |
| 12b | `POST /characters/mine` `{name,prompt}` / `GET /characters/mine` / `DELETE /characters/mine/{id}` | LM + Bearer | `"character"\|"id"` / `characters` / `ok\|deleted` |
| 12b | `GET /downloads/list (P2)` / `POST /streaming/background-select (P2)` | `{preset_id:"cyber"}` | `downloads` / `ok\|prompt` |
| 13 | 401 sweep | `credits/balance`, `credits/ledger`, `metrics`, `POST stream/start`, `POST streaming/session-start`, `POST keys/validate`, `POST auth/clear` | `401` each |
| 14 | Paystack webhook invalid sig | `X-Paystack-Signature: invalid_signature`, `{event:"charge.success",data:{reference:"test_ref"}}` | `403` |
| 14 | NOWPayments webhook invalid sig | `X-Nowpayments-Signature: invalid`, `{payment_id:123,order_id:"test",payment_status:"finished"}` | `403` or `401` |
| 15 | invalid JSON → 4xx | `POST /auth/login` body `not json` | `400` |
| 15 | nonexistent endpoint | `GET /api/v1/this/does/not/exist` | `404` |
| 15 | root legacy path | `GET /legacy/root/path` | `404` |

Ordering dependencies that must be preserved:

(a) §4 scrapes `reset_token=<hex>` from the backend log, so the TS backend must log the reset
link/token in dev at that exact shape.
(b) §12b `logout_all` must run **before** the re-login and invalidates all earlier P2 access tokens
(token_version bump); the re-login uses the original password.
(c) §9c requires a prior `starter` key validated against the same user/device to get the $50
upgrade price.
(d) §5's cross-product 401 requires the P2 token from §2/§3.
(e) §12b P2 character/download checks depend on the P2 token refreshed after `logout_all`.

### 5.2 `backend/scripts/endpoint_smoke.sh`

`set -euo pipefail`; `BASE` default `http://127.0.0.1:3874`; `HDR_LM`/`HDR_P2` set
`X-Frontend-Id`, `Content-Type: application/json`, `Accept: application/json`. `check name curl…`
passes only on `200|201|204`; body saved to `/tmp/ep_body.json`.

Unauthenticated (18): LM bootstrap, P2 bootstrap, health, LM `app/version`, P2 `public/feature-flags`,
P2 `settings/{plans,activation-plans,platform-settings,payment-gateway,crypto,streaming-availability,credit-burn-rate}`,
P2 `streaming/background-presets`, LM `payments/packages`, LM `catalog`, LM `auth/oauth/google/status`,
P2 and LM `POST update/check {version:"1.8.0",platform:"linux"}`.

Then LM register (`display_name:"Smoke"`, `accepted_terms:true`, accepting 200/201) and authed:
`webrtc/ice-servers`, `auth/me`, `credits/balance`, `credits/ledger`, `stream/status`, `vc/status`,
`POST support/tickets {subject:"smoke",message:"test"}`, and `POST auth/refresh` when a refresh
token was returned.

Then P2 register (`name:"P2 Smoke"`) and authed: `credits/balance`,
`settings/credit-burn-rate`, `settings/streaming-availability`, `streaming/background-presets`,
`downloads/list`, `referral/my-code`, `POST support/tickets {subject:"s",message:"m"}`,
`POST auth/logout_all`. Exit 0 only when `FAIL=0`.

### 5.3 `backend/scripts/check-config.sh`

`PROFILE="${1:-release}"`; `ENV_FILE="${ENV_FILE:-${LIVEMORPH_ENV_FILE:-}}"`. When non-empty it is
made absolute against `pwd` if relative, must exist (`environment file not found: …`, exit 1) and
is exported as `LIVEMORPH_ENV_FILE`. Then `cd "$(dirname "$0")/.."`; `release` =>
`target/release/livemorph-backend` + `cargo build --release --locked`; `debug` =>
`target/debug/livemorph-backend` + `cargo build --locked`; anything else => `usage: $0 [release|debug]`,
exit 2; finally `exec "$BIN" --check-config`. It therefore verifies the locked build, dotenv file
resolution, and full config load+validate+placeholder refusals **without DB contact**.

### 5.4 `backend/tests/config_validation.rs` (6 tests)

`base_cfg()` is `serde_json::from_value({mongodb_uri:"mongodb://127.0.0.1:27017", jwt_secret:"config-validation-secret-not-for-production-0123456789", decart_api_key:"not-used", rust_env:"test"})`
so **serde defaults must equal the `default_*` fns**. `prod_cfg()` sets
`OTP_PEPPER=unit-test-pepper-0123456789`, `rust_env="production"`, flags false,
`decart_signaling_url="wss://api3.decart.ai/v1/stream"`, `public_base_url="https://api.example.com"`,
`admin_secret="unit-test-admin-secret-0123456789"`, no cors/smtp/ice,
`mongodb_uri="mongodb+srv://user:pass@cluster.mongodb.net/?retryWrites=true"`.

| Test | Asserts |
|---|---|
| `mongodb_uri_is_validated_by_the_driver_offline` | prod cfg validates; rejects `mongodb://`, `mongodb://db.internal:27017/?tls=notabool&tls=true`, `mongodb://user:bad%zz@db.internal:27017/livemorph`; accepts `mongodb://db.internal:27017/livemorph?tls=true` |
| `shipped_default_economics_cover_every_catalog_entry` | `credits_per_second == 6.0`; `TokenPackage::catalog().len() == 4`; `ACTIVATION_PLANS.len() == 3`; `CREDIT_PLANS.len() == 5`; `underfunded_packs` empty; pack `pro` sells ≈ `1_333.333_333_333` s (±1e-6) |
| `production_rejects_underfunded_economics_before_any_db_work` | `cps = 2.0` => error contains `unsustainable catalog economics`, `token-pack:pro`, `credit-plan:elite`, `CREDITS_PER_SECOND`, `DECART_USD_PER_SECOND`, `backend/docs/ECONOMICS.md` |
| `documented_production_example_is_valid` | 6.0 / 0.02 / 0.35 / 1600.0 validates |
| `fixed_ngn_revenue_is_part_of_the_production_guard` | `cps = 5.7` => exactly one underfunded pack named `token-pack:pro` |
| `unsafe_development_values_remain_diagnostic_not_a_production_bypass` | `cps = 2.0` is only diagnostic in `rust_env="test"`, fails when switched to `"production"` |

### 5.5 `backend/tests/startup_reaper_remediations.rs` (5 tests, all `#[ignore]`)

`TEST_TIMEOUT = 30s`. DB name `startup_reaper_{label}_{uuid.simple}`; helpers `insert_user`,
`insert_session` (activity fields `started_at` / `last_activity_at` = now − age), `integer()`
accepting Int32/Int64, `stopping_ids()`, `assert_admission_blocked`
(`claim_session_slot(&users, user_id, 1).matched_count == 0`).

| Test | Asserts |
|---|---|
| `startup_uses_credential_and_intent_timeouts_and_preserves_heartbeats` | 9 seeded rows => `transitioned == 5`; survivors: intent-valid, legacy-intent-valid, connected-intent-quiet, ws-other-fresh, ws-legacy-fresh; ended: intent-expired, legacy-intent-expired, connected-intent-stale, ws-other-stale, ws-owned-fresh, all `end_reason == "server_restart"`; stop signals only to stale + owned; user `active_sessions == 0`; no `stopping_session_ids` |
| `reaper_stop_ack_blocks_replacement_until_old_upstream_ack` | reap => `status "ended"`, `end_reason "reaper_timeout"`, `stop_pending true`, `stop_pending_at` set, user `active_sessions 0`, `stopping_session_ids == ["reaper-old-ws"]`, admission blocked; then `finish_pending_session_stop` clears `stop_pending`, sets `stopped_at`, unsets `stop_pending_at`, empties the list |
| `startup_bulk_path_releases_each_slot_once_behind_stop_barriers` | 4 transitioned; each slot released once; second pass returns 0; a claim then matches |
| `interrupted_stop_tail_signals_and_recovers_without_opening_unacknowledged_upstream` | injected user-write failure => ended + `stop_pending`; "age alone is not proof" recovery; CAS healer after a real ACK |
| `single_instance_restart_acknowledges_dead_owner_and_admits_replacement` | dead-owner ACK clears `stop_pending` and admits a replacement claim |

### 5.6 Complete `#[test]` inventory, grouped by file

`tests/auth_realtime_remediations.rs` (21, all `#[ignore]`):
`google_updates_preserve_unowned_fields_and_duplicate_emails_do_not_merge_accounts`,
`concurrent_google_first_login_has_one_winner_without_duplicate_key_500`,
`secondary_account_deletion_purges_only_owned_access_keys`,
`concurrent_background_first_upserts_all_succeed_and_leave_one_row`,
`operator_and_rate_limit_preflights_do_not_create_or_consume_credentials`,
`decart_033_query_and_subprotocol_complete_real_websocket_upgrades`,
`realtime_operator_and_ip_throttle_leave_one_time_credential_reusable`,
`production_accepts_decart_033_query_and_subprotocol_without_logging_secrets`,
`linked_activity_keeps_intent_and_ws_alive_beyond_ten_minutes`,
`ending_parent_intent_stops_every_linked_ws_and_preserves_legacy_end_paths`,
`stalled_client_cannot_block_proxy_cleanup_or_slot_release`,
`streaming_end_stops_ws_owner_even_when_row_was_already_ended`,
`rest_read_commit_transition_uses_actual_owner_and_admission_waits_for_stop_ack`,
`direct_ws_end_covers_stale_active_status_and_late_provider_events_cannot_resurrect`,
`ack_before_rest_user_update_converges_and_admits`,
`ack_first_write_before_rest_late_add_cannot_strand_stopping_id`,
`ack_user_mutation_failure_keeps_durable_id_and_retry_admits`,
`credit_and_capacity_gate_retries_reuse_the_same_credential`,
`replica_b_direct_w_end_stops_replica_a_linked_and_legacy_proxies`,
`rest_end_before_registration_blocks_commit_and_proxy_start`,
`slot_healer_preserves_pending_claims_and_repairs_quiescent_counters`.

`tests/billing_regressions.rs` (5, `#[ignore]`):
`starter_pack_crash_retry_resumes_same_order_without_refund_or_double_credit`,
`concurrent_different_starter_orders_have_one_winner_and_one_refund`,
`refund_uses_settlement_snapshot_across_fx_margin_changes_and_repeated_reversal`,
`legacy_refund_without_snapshot_uses_explicit_current_config_fallback`,
`reconciliation_records_labeled_current_balance_and_never_recredits`.

`tests/commerce_followup_remediations.rs` (16, `#[ignore]`):
`refund_required_orders_recover_without_credits_or_entitlements`,
`production_recovery_self_heals_entitlements_and_recovers_activation_secret`,
`concurrent_activation_and_validation_cannot_diverge_or_downgrade`,
`concurrent_plain_pack_tier_updates_are_atomic_and_do_not_downgrade`,
`ambiguous_legacy_wallet_markers_fail_closed_per_product`,
`credit_key_and_burn_replays_survive_ten_thousand_marker_boundary`,
`identical_burn_sessions_have_per_user_audit_and_replay_repair`,
`legacy_same_order_activation_and_renewal_backfill_without_expiry_extension`,
`legacy_same_order_activation_without_key_sort_never_extends_expiry`,
`forced_license_interleavings_converge_activation_and_upgrade`,
`paid_upgrade_source_validation_is_independent_of_completion_order`,
`order_status_and_sweeper_recover_upgrade_renewal_and_starter_entitlements`,
`credit_free_legacy_refunds_never_reverse_unrelated_wallet_funds`,
`first_insert_barrier_converges_then_status_and_sweeper_recover`,
`newer_lower_first_insert_converges_to_older_higher_plan`,
`secondary_activation_starter_upgrade_lifecycle_has_one_active_license`.

`tests/commerce_remediations.rs` (14): `provider_refund_requires_terminal_success` (`#[test]`),
`entitlement_order_and_rank_guards_reject_regressions` (`#[test]`),
`financial_operation_ids_include_product_namespace` (`#[test]`),
`committed_audit_failure_is_not_rethrown_as_a_mutation_failure` (`#[tokio::test]`), then
`#[ignore]`: `active_license_uniqueness_and_zero_grant_race_have_one_device_winner`,
`renewal_replay_does_not_extend_twice_and_upgrade_cannot_downgrade`,
`production_admin_refund_targets_order_owner_preserves_split_and_revokes_once`,
`refund_marker_is_not_evicted_at_former_ten_thousand_entry_limit`,
`ledger_outage_returns_committed_admin_set_and_no_session_burn_success`,
`concurrent_positive_adjustments_record_real_post_images`,
`unsupported_crypto_refund_rolls_back_without_local_revocation`,
`cross_account_same_key_race_restores_the_losers_previous_license`,
`stale_prior_read_cannot_retire_a_newer_same_account_replacement`,
`partial_legacy_order_metadata_cannot_downgrade_a_newer_plan`.

`tests/config_validation.rs` (6): see §5.4.

`tests/confirmed_defect_regressions.rs` (7, one `#[tokio::test]`):
`legacy_secondary_order_balance_uses_authoritative_lookup_location` (`#[tokio::test]`),
`burn_request_hash_binds_amount_and_reason`, `exact_burn_retry_returns_original_response`,
`changed_burn_retry_is_409_and_does_not_mutate_receipt`,
`deletion_tombstone_clears_google_subject_and_preserves_revocation`,
`deletion_links_oauth_tickets_to_results_and_grants`,
`empty_default_model_is_rejected_in_every_allowlist_mode`,
`default_model_validation_uses_session_resolution_in_every_mode`.

`tests/flutterwave_provider.rs` (4): `failed_and_pending_attempts_never_hide_a_success`,
`successful_status_matching_is_case_insensitive`, `duplicate_successes_are_rejected_regardless_of_order`,
`matching_reference_without_success_is_not_verified`.

`tests/livekit_handshake.rs` (1, `#[ignore]`): `livekit_handshake_is_single_use_scoped_and_expiring`.

`tests/logic_regressions.rs` (10): `flutterwave_never_rounds_underpayment_up`,
`funding_analysis_exposes_underfunded_custom_configuration`,
`referral_codes_have_80_bits_and_unambiguous_alphabet`,
`referrals_only_enabled_for_secondary`, `mongo_tls_must_be_a_real_option_not_a_substring`,
`public_base_url_root_slash_accepted`, `public_base_url_must_be_origin_only`,
`ice_servers_json_validated_at_boot`, `production_cors_must_be_https`,
`empty_option_strings_are_normalized_to_unset`.

`tests/nowpayments_provider.rs` (4): `create_response_accepts_numeric_and_string_payment_ids`,
`status_response_uses_the_same_canonical_decimal_payment_id`,
`integer_payment_ids_do_not_lose_precision`,
`fractional_negative_and_non_decimal_payment_ids_are_rejected`.

`tests/product_isolation_loopback.rs` (3, `#[ignore]`):
`wrong_product_refresh_preserves_valid_tokens_in_both_directions_with_custom_secondary_id`,
`verify_status_and_cancel_never_cross_stores_when_user_and_order_ids_collide`,
`null_device_id_binds_on_password_login`.

`tests/rtc_proxy_defects.rs` (4): `shared_admission_threshold_is_max_of_minimum_and_effective_first_tick`
(`#[test]`); `#[ignore]`: `rest_and_ws_enforce_standard_and_hd_first_tick_boundaries`,
`mongo_failcommand_lookup_errors_do_not_revoke_healthy_realtime_sessions`,
`decart_033_prompt_validation_failures_are_nonfatal_wire_acks`.

`tests/security_hardening.rs` (16, all `#[test]`): `paystack_webhook_signature_accepts_valid`,
`paystack_webhook_signature_rejects_tampered`, `paystack_webhook_signature_rejects_wrong_secret`,
`nowpayments_ipn_signature_roundtrip`, `token_package_catalog_nonempty_and_positive`,
`jwt_secret_length_policy`, `credit_spend_math`, `production_flags_must_block_dangerous_defaults`,
`email_validation_rejects_invalid`, `concurrent_session_default_is_one`,
`credit_gate_requires_positive_balance`, `nowpayments_status_classification`,
`provider_normalize_aliases`, `oauth_ticket_format_is_hex_uuid`,
`webhook_paths_are_public_contract`, `credits_per_second_positive_policy`.

`tests/startup_reaper_remediations.rs` (5, `#[ignore]`): see §5.5.

In-file unit tests (also part of the gate): `src/config.rs` (5, §1.8), `src/auth/ratelimit.rs` (9,
§4.5), `src/auth/middleware.rs` (2, §4.6), `src/auth/jwt.rs` (4, §4.9), `src/auth/otp.rs`
(`otp_length_bounds`, `otp_hash_roundtrip`, `email_validation`), `src/services/streaming.rs`
(`respects_operator_flag`).

### 5.7 `backend/.env.example`: every key (70)

```
HOST=127.0.0.1
PORT=3874
PUBLIC_BASE_URL=http://127.0.0.1:3874
RUST_LOG=info,livemorph_backend=debug,actix_web=info
MONGODB_URI=mongodb://127.0.0.1:27017
MONGODB_DB=livemorph
SECONDARY_PRODUCT_ID=secondary
MONGODB_DB_SECONDARY=secondary
JWT_SECRET=change-me-to-a-long-random-string-at-least-32-chars
JWT_ACCESS_TTL_SECS=900
JWT_REFRESH_TTL_SECS=2592000
GOOGLE_CLIENT_ID=
GOOGLE_CLIENT_SECRET=
GOOGLE_REDIRECT_URI=
OTP_LENGTH=8
OTP_TTL_SECS=600
AUTH_MAX_ATTEMPTS=5
AUTH_LOCKOUT_SECS=60
JWT_ISSUER=livemorph
CREDITS_PER_SECOND=6.0
SIGNUP_BONUS_CREDITS=100
MIN_CREDITS_TO_START=5.0
HD_CREDIT_MULTIPLIER=1.5
DECART_API_KEY=your-decart-platform-api-key
DECART_SIGNALING_URL=wss://api.decart.ai/v1/stream
DECART_DEFAULT_MODEL=lucy-2.6
DECART_ALLOWED_MODELS=lucy-2.6,lucy-2.5,lucy-2.1,lucy-restyle-2,lucy-latest
STREAM_DEFAULT_PORT=4789
SEED_STARTER_CATALOG=true
PAYSTACK_SECRET_KEY=sk_live_or_test_xxx
PAYSTACK_PUBLIC_KEY=pk_live_or_test_xxx
PAYSTACK_CALLBACK_URL=http://127.0.0.1:3874/api/v1/payments/callback/paystack
PAYSTACK_CURRENCY=NGN
NOWPAYMENTS_API_KEY=
NOWPAYMENTS_IPN_CALLBACK_URL=
NOWPAYMENTS_IPN_SECRET=
NOWPAYMENTS_DEFAULT_PAY_CURRENCY=usdttrc20
RUST_ENV=development
CORS_ORIGINS=
TRUSTED_PROXY_IPS=
ALLOW_MANUAL_PAYMENTS=false
ALLOW_CREDITS_ADJUST=false
LOG_OTP_CODES=false
MAX_BODY_BYTES=8388608
PAYSTACK_WEBHOOK_SECRET=
SMTP_HOST=smtp.example.com
SMTP_PORT=587
SMTP_USERNAME=
SMTP_PASSWORD=
SMTP_FROM="LiveMorph <noreply@yourdomain.com>"
SMTP_STARTTLS=true
ICE_SERVERS_JSON=
MAX_CONCURRENT_SESSIONS=1
DECART_USD_PER_SECOND=0.02
PLATFORM_MARGIN_RATIO=0.35
ADMIN_SECRET=
USD_NGN_RATE=1600
FLUTTERWAVE_SECRET_KEY=
FLUTTERWAVE_PUBLIC_KEY=
CONFIG_REVISION=1.8.0
SUPPORT_EMAIL=support@yourdomain.com
APP_LATEST_VERSION=1.8.0
APP_FORCE_UPDATE=false
APP_DOWNLOAD_URL=
APP_UPDATE_NOTES=
APP_MAINTENANCE=
DASHBOARD_NOTIFICATION_TITLE=
DASHBOARD_NOTIFICATION_MESSAGE=
DOWNLOAD_URLS=
STREAMING_UNAVAILABLE=
```

Comment-only (not keys) in `.env.example`: `OTP_PEPPER`, `SINGLE_INSTANCE`, `ALLOW_TEST_ENV`,
`SMTP_UNSUBSCRIBE_EMAIL`, `PAYSTACK_CALLBACK_URL_LEGACY`. `APP_UPDATE_SHA256` is read by
`runtime_env` but appears in neither `.env.example` nor `.env`.

Diff against `backend/.env` (66 keys):

- in `.env` but not the example: `PAYSTACK_WEBHOOK_URL` (inert, not a `Config` field, read nowhere)
- in the example but not `.env`: `CORS_ORIGINS`, `NOWPAYMENTS_IPN_CALLBACK_URL`,
  `NOWPAYMENTS_IPN_SECRET`, `PAYSTACK_CURRENCY`, `TRUSTED_PROXY_IPS`
- `.env` ships `RUST_ENV=development`, `CREDITS_PER_SECOND=2.0` (dev-only, exercises the
  underfunded warning path), `DECART_DEFAULT_MODEL=lucy-2.6`, `SMTP_HOST=smtp-relay.brevo.com`
- `.test.env` ships the two panic-guarded secrets from §2.3

Bare (non-`Config`) env vars the port must also read: `LIVEMORPH_ENV_FILE`, `ALLOW_TEST_ENV`,
`OTP_PEPPER`, `TRUSTED_PROXY_IPS`, `SINGLE_INSTANCE`, `STREAMING_UNAVAILABLE`,
`SMTP_UNSUBSCRIBE_EMAIL`, `SUPPORT_EMAIL`, `APP_*`, `DASHBOARD_NOTIFICATION_*`, `DOWNLOAD_URLS`,
`DOWNLOAD_NAME_n`, `DOWNLOAD_TYPE_n`, `CONFIG_REVISION`, `RUST_LOG`.

### 5.8 Deployment shape (Rust reference)

`backend/Dockerfile`: builder `rust:1.88-bookworm`; `WORKDIR /app`; copy `Cargo.toml`,
`Cargo.lock`, `rust-toolchain.toml`; dummy `src/main.rs` + `src/lib.rs` and
`cargo build --release --locked` for the dependency cache; then real `src`, `touch` + rebuild.
Runtime `debian:bookworm-slim` with `ca-certificates curl`; binary at
`/usr/local/bin/livemorph-backend`. `ENV RUST_LOG=info`, `RUST_ENV=production`, `HOST=0.0.0.0`,
`PORT=3874`; `EXPOSE 3874`;
`HEALTHCHECK --interval=30s --timeout=5s --start-period=6m --retries=3 CMD curl -fsS http://127.0.0.1:3874/api/v1/health || exit 1`;
`STOPSIGNAL SIGTERM`; `USER nobody`; `CMD ["livemorph-backend"]`.

`backend/run.sh`: `set -euo pipefail`; `cd $(dirname $0)`; `CARGO_BUILD_TIMEOUT` default `3600`
(must be a positive integer, else exit 2); `CARGO_BUILD_JOBS=1`; requires GNU `timeout` or
`gtimeout` (else `GNU timeout (or gtimeout) is required for bounded Cargo builds`, exit 127);
`timeout --signal=TERM --kill-after=30 "${CARGO_BUILD_TIMEOUT}s" cargo build --locked [--release]`;
profile `debug` (default) or `release` (else exit 2); builds only when the binary is missing;
`exec "$BIN" "$@"`.

`docker-compose.yml` (repo root): `mongo` = `mongo:7`, `restart: unless-stopped`, volume
`mongo_data:/data/db`, ports `${MONGO_BIND:-127.0.0.1}:${MONGO_PORT:-27017}:27017`, healthcheck
`["CMD","mongosh","--eval","db.adminCommand('ping')"]` 10s/5s/5. `api` = `build: ./backend`,
`restart: unless-stopped`, `init: true`, `depends_on: mongo: condition: service_healthy`, ports
`${LIVEMORPH_API_BIND:-127.0.0.1}:${LIVEMORPH_API_PORT:-3874}:3874`,
`env_file: [{path: ${LIVEMORPH_BACKEND_ENV_FILE:-./backend/.env}, required: false}]`, environment
`MONGODB_URI` (`${MONGODB_URI:-mongodb://mongo:27017}`), `MONGODB_DB=livemorph`,
`SECONDARY_PRODUCT_ID=secondary`, `MONGODB_DB_SECONDARY=secondary`, `HOST=0.0.0.0`,
`PORT=3874`, `RUST_ENV` (`${RUST_ENV:-development}`), healthcheck
`curl -fsS http://127.0.0.1:3874/api/v1/health` 15s/5s/5 with `start_period: 6m`.

`backend/.env.production.template` (82 lines) ships `RUST_ENV=production`, `HOST=127.0.0.1`,
`PUBLIC_BASE_URL=https://api.yourdomain.com`,
`MONGODB_URI=mongodb+srv://user:pass@cluster.mongodb.net/?retryWrites=true&w=majority`,
`DECART_DEFAULT_MODEL=lucy-2.5`,
`DECART_ALLOWED_MODELS=lucy-2.1,lucy-2.5,lucy-restyle-2`, `MIN_CREDITS_TO_START=1`,
`SIGNUP_BONUS_CREDITS=0`, `SMTP_FROM=noreply@yourdomain.com` (unquoted, unlike the example),
`ADMIN_SECRET=REPLACE_WITH_ADMIN_SECRET_MIN_32_CHARS`, `CONFIG_REVISION=1.8.0`, and a commented
`SINGLE_INSTANCE`. Every secret is `REPLACE_WITH_*`, which the placeholder detector rejects in
production.

`.github/` contains only `secret-scanning.yml` (`paths-ignore: ["deploy_kaggle\\.py"]`). There
are **no CI workflows**; the gate is `verify.sh` run manually.

### 5.9 `verify.sh` (repo root, 626 lines, `bash verify.sh [--quick]`)

`set -uo pipefail`; `ROOT` = script dir; `BACKEND=$ROOT/backend`; `BASE=${BASE:-http://127.0.0.1:3874}`;
`QUICK` from `--quick`; `CARGO_BUILD_JOBS=1`. Timeouts (env-overridable):
`CARGO_CHECK_TIMEOUT=900`, `CARGO_TEST_TIMEOUT=3600`, `CARGO_BUILD_TIMEOUT=3600`,
`CMAKE_CONFIGURE_TIMEOUT=600`, `FRONTEND_BUILD_TIMEOUT=3600`, `FRONTEND_TEST_TIMEOUT=900`,
`INTEGRATION_TEST_TIMEOUT=900`, `PYTHON_TEST_TIMEOUT=180`, `QML_TEST_TIMEOUT=45`,
`DEPLOYMENT_CHECK_TIMEOUT=60`. `run_bounded` rejects non-positive/empty seconds (125) and a
missing `timeout` (127); runs `timeout --signal=TERM --kill-after=30s Ns …`.

| Step | Runs | Pass/fail |
|---|---|---|
| 1/7 | `( cd backend && run_bounded 900 cargo check --locked )` => `/tmp/verify_cargo.log` | `ok "cargo check"` / `bad` + `tail -20` |
| 2/7 | `cargo test --locked` => `/tmp/verify_cargo_test.log`; then only if `LIVEMORPH_TEST_MONGODB_URI` is set: `cargo test --locked -- --ignored --test-threads=1` => `/tmp/verify_cargo_mongo_test.log`; else `bad "Mongo-backed ignored regressions require LIVEMORPH_TEST_MONGODB_URI pointing to an isolated disposable MongoDB"` (the gate always fails when unset) | two `ok`s required |
| 3/7 | `cargo build --locked` => `/tmp/verify_build.log`; export `AUTH_MAX_ATTEMPTS=500`; `ADMIN_SECRET` precedence explicit env, then (only when `BASE` is the default and unset) the first `ADMIN_SECRET=` line of `backend/.test.env`; export `BASE`; for non-default `BASE` map `LIVEMORPH_TEST_MONGODB_URI/_DB/_DB_SECONDARY` into `MONGODB_URI/MONGODB_DB/MONGODB_DB_SECONDARY`; for the default `BASE` set `MONGODB_DB=livemorph_test` (`LIVEMORPH_TEST_MONGODB_DB` override), `MONGODB_DB_SECONDARY=secondary_test`, `RUST_ENV=development`; probe `GET /api/v1/health` (2 s) for a foreign listener; if none `start_gate_backend` (`setsid`, PID/identity files `$TMPDIR/verify_backend_$$.{pid,identity,log}`, `with_dotenv.py .env`); 20×1 s health probe with `/proc/<pid>/stat` identity revalidation | fails on build error, non-default `BASE` without `LIVEMORPH_TEST_ALLOW_EXTERNAL_BACKEND=1`, foreign listener, gate-backend death/identity mismatch, unreachable backend |
| 4/7 | `python3 scripts/with_dotenv.py .env bash tests/integration_tests.sh`; `BASE=$BASE python3 scripts/with_dotenv.py .env python3 tests/stale_slot_regression.py`; `python3 scripts/with_dotenv.py .env bash scripts/endpoint_smoke.sh` (each bounded 900 s, logs `/tmp/verify_{integration,slot,smoke}.log`) | each `ok`/`bad`; `bad (skipped: no trusted gate backend)` when `SKIP_LIVE=1` |
| 5/7 | frontend: cmake configure+build `apps/livemorph` (`--parallel 1`), `LIVEMORPH_API_URL=$BASE ./build/bin/LiveMorph --verify-qml`, `ctest --test-dir build --no-tests=error --output-on-failure --parallel 1`; OmegaMorph `build.sh` (`BUILD_TYPE=Debug JOBS=1 VERIFY=0`) + required named ctest via `require_named_ctest` + full ctest + `QT_QPA_PLATFORM=offscreen …/OmegaMorph --verify-qml`; `check_hygiene.py` + `check_assets.py`; `python3 -m unittest backend/tests/test_with_dotenv.py backend/tests/test_deploy_kaggle.py backend/tests/test_deployment_scripts.py` | each `ok`/`bad` |
| 6/7 | no-motion directive scan (`count_motion_violations` over QML/C++/headers for `\b[A-Za-z]*(Animation\|Animator)\b\|\bBehavior\b\|\bTransition\b\|\b(PropertyAction\|ScriptAction)\b\|QPropertyAnimation\|QAbstractAnimation`, stripping comments and `boundsBehavior`) must be `0`; i18n: `lupdate qml src -ts $TMP -no-obsolete` then sorted `(context, source)` pairs compared with `i18n/livemorph_en.ts` | `ok "no animation elements in QML"` / `bad …motion is banned project-wide`; `ok "i18n catalog in sync (N messages)"` / `bad …out of sync` / `bad` when `lupdate` is missing |
| 7/7 | `bash -n` on `backend/run.sh`, `backend/scripts/check-config.sh`, `apps/livemorph/build.sh`, `apps/livemorph/deploy-linux.sh`, `apps/livemorph/packaging/deploy-linux.sh`, `apps/livemorph/packaging/deploy-macos.sh`; Kaggle AST check that `deploy_kaggle.py` has an `ENV_VARS` dict literal superset of {`MONGODB_URI`, `MONGODB_DB`, `MONGODB_DB_SECONDARY`, `JWT_SECRET`, `DECART_API_KEY`, `DECART_SIGNALING_URL`, `DECART_DEFAULT_MODEL`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `GOOGLE_REDIRECT_URI`, `PAYSTACK_SECRET_KEY`, `PAYSTACK_PUBLIC_KEY`, `SMTP_HOST`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `SMTP_FROM`, `ADMIN_SECRET`}; optional `pwsh` parse of `deploy-windows.ps1`; `docker compose config --quiet`; `desktop-file-validate apps/livemorph/packaging/livemorph.desktop` | each `ok`/`bad`; missing optional tools produce a `- … skipped` note |

Exit is `FAILED`. Traps on EXIT/HUP/INT/TERM reap the owned backend process group.

`backend/tests/stale_slot_regression.py` refuses a non-loopback `MONGODB_URI` host unless
`LIVEMORPH_TEST_ALLOW_REMOTE_DB=1`; registers an LM user (`X-Frontend-Id: livemorph`,
`X-Client-Product: livemorph`), forces `active_sessions: 1` via `mongosh`/`pymongo`, opens
`ws(s)://$BASE/api/v1/realtime?model=lucy-2.1&tier=standard` with the Bearer header, expects
**429** with the counter preserved, then deletes its `morph_sessions`, `credit_ledger`,
`refresh_tokens` and `users` rows.

`backend/scripts/with_dotenv.py` is a strict parser (`export ` prefix stripped; double-quoted
values via `json.JSONDecoder().raw_decode`; single-quoted via `find("'", 1)`; unquoted values strip
`\s+#.*$`; `KEY_RE = ^[A-Za-z_][A-Za-z0-9_]*$`; `utf-8-sig`; `#` comments; blank lines skipped),
then `os.environ.setdefault(key, value)` and `os.execvp(argv[2], argv[2:])`, so the real
environment always wins over the file.

`backend/tests/test_deployment_scripts.py` (~25 tests across `KaggleDemoHelperTests`,
`DeploymentScriptExecutionTests`, `VerifyBackendCleanupExecutionTests`): run.sh locked builds and
timeout deadlines, verify.sh bounded builds, QML ctest listing, motion filter, pwsh parsing,
process-identity cleanup.

---

## 6. Rust -> TypeScript parity hazards (deliberate deviations to encode)

1. **BSON `DateTime` vs JS `Date`.** Every timestamp (`created_at`, `updated_at`, `started_at`,
   `ended_at`, `last_activity_at`, `stop_pending_at`, `stopped_at`, `expires_at`,
   `handshake_expires_at`, `handshake_consumed_at`, `activated_at`, `at`) is a BSON DateTime
   (milliseconds, UTC). Cutoffs must be `Date` objects; comparing against an ISO string would be a
   BSON string comparison that silently never matches. TTL options must be integer
   `expireAfterSeconds`.
2. **`i64` vs `number`.** `jwt_access_ttl_secs`, `jwt_refresh_ttl_secs`, `otp_ttl_secs`,
   `auth_lockout_secs`, `ver`, `token_version` are i64; `active_sessions` and `sort_order` are i32.
   Validate the same ranges (`1..=31536000`, `>= 1`, `<= 86400`, …). `$inc` on `active_sessions`
   must use integer `1`/`-1` so the BSON numeric type stays int.
3. **`f64` formatting in error text.** `pos()`/`nonneg()` interpolate Rust `f64` `Display` (`6`,
   `6.5`, `NaN`, `inf`). `String(6)` is `"6"` and `String(6.5)` is `"6.5"`, which matches; never
   use `toFixed`. The economics message uses `{:.2}` and the dev warning uses `{:.1}`.
4. **`LazyLock`/`OnceLock` singletons.** `INSTANCE_ID`, `config_revision`, `DOTENV_LOADED_PATH`,
   `TRUSTED_PROXY_IPS`, the OTP pepper, the mail unsubscribe address, the HTTP client, the rate
   limiter maps + `LAST_SWEEP`, `USER_ACTIVE_CACHE`, `download_items`, the `/health` ping cache
   (5 s) and `SECONDARY_ID` must each be module-level and evaluated once. `config_revision` must
   not re-read env per request.
5. **panic vs error, three distinct classes.** (a) `Config::validate` returns `Err(String)` =>
   `invalid config: {e}` on stderr, exit 1. (b) `anyhow::bail!` in `main` => stderr, exit 1.
   (c) `panic!` for shipped/placeholder secrets => stderr panic, exit 101, **before any DB
   contact**. The port must exit non-zero with the same text and must not open a Mongo connection
   in class (c).
6. **actix `wrap` order and the 404 body.** Execution is reverse of registration (Logger
   outermost). Fastify hooks run in registration order, so register equivalents in reverse
   (`onRequest` for logging outermost, `onSend` for CSP/security headers). Unknown paths must be
   404 with an **empty** body (`setNotFoundHandler` returning `reply.code(404).send()`), not
   Fastify's default JSON envelope.
7. **Security headers and CSP on every response.** Including 404s, 401/402/403/409/429,
   preflights and error responses. `Cache-Control: no-store` is always present. CSP is computed
   after the handler's `Content-Type` is final: `text/html` => the inline-script/style variant,
   everything else => the strict variant.
8. **CORS.** Never emit `Access-Control-Allow-Credentials`. Production with empty origins must
   deny all cross-origin (do not use `origin: true`). Allowed request headers exactly
   `authorization`, `accept`, `content-type`, `x-frontend-id`, `x-client-product`, `x-device-id`,
   `x-app-version`; methods `GET, POST, PUT, DELETE, OPTIONS`; `max_age 3600`. Dev allows any
   origin/method/header.
9. **envy parse semantics.** Present-but-empty => `Some("")` (then normalised); `bool` accepts only
   `true`/`false`; numbers via Rust `FromStr` (rejects `1.0` for integers, accepts `NaN`/`inf` for
   f64); unknown keys ignored; missing required key text `missing value for field <lowercase>`;
   invalid value text `<parse error> while parsing value '<v>' provided by <UPPER>`.
10. **`jsonwebtoken` 11 vs 9.** Rust pins HS256 only, `leeway: 0`, `validate_aud = false`,
    enforces the issuer and checks `typ` after decode. In TS pass
    `{ algorithms: ['HS256'], issuer, ignoreExpiration: false, clockTolerance: 0 }` and must not
    pass `audience`. Every JWT failure maps to `Unauthorized("invalid token")`.
11. **Index-option conflicts.** `createIndex` throws `IndexOptionsConflict` when an equivalent index
    exists with a different `expireAfterSeconds` (the refresh_tokens TTLs) and
    `IndexKeySpecsConflict` on a key-spec change. Rust handles this with the `collMod` fallback for
    the two refresh-token TTLs and `dropIndex` for `key_1`/`key_hash_1`. TS must swallow
    `IndexNotFound` (code 27), warn for anything else, and never abort boot on a TTL index.
12. **Fatal vs non-fatal index creation.** Reproduce §3.3 exactly. A `Fatal` failure must abort
    startup after the retry loop's `Ok(Err(e))` path.
13. **`Db` ping.** Ping the `admin` database with `{ping:1}`, `appName "livemorph-backend"`,
    `connectTimeoutMS 5000`, `serverSelectionTimeoutMS 10000`.
14. **`Instant` semantics.** The rate limiter and caches use a monotonic clock: use
    `process.hrtime.bigint()` / `performance.now()`, not `Date.now()`.
15. **Lock poisoning => fail closed.** Rust returns `false` when the limiter lock is poisoned. In JS
    document the equivalent: if the limiter throws, deny.
16. **Enum/slot dynamism.** `ProductId::Secondary.as_str()` is `OnceLock`-backed, so a TS `const` is
    wrong. `secondary_id()` falls back to `"secondary"`; `init_secondary_id` ignores empty values
    and later calls.
17. **`sessions()` maps to `morph_sessions`** for the primary product while `sessions_secondary()`
    maps to `sessions`. Trivial to invert.
18. **`INSTANCE_ID` vs `new_id()`.** Simple uuid (32 hex) vs dashed uuid (36 chars). `instance_id`
    is stamped on session rows and compared in the startup filter.
19. **Logger format.** `%a "%m %U" %s %b "%{User-Agent}i" %T`: remote address, quoted
    `METHOD path-only`, status, bytes, quoted UA, duration. `%U` is path-only so `?token=<jwt>` is
    never logged. Do not log the query string.
20. **`--check-config`** must be a real CLI flag on the compiled entrypoint printing exactly
    `configuration valid: environment=<rust_env>, secondary_product=<id>` and exiting 0 without
    touching Mongo.

### 6.9 Items left explicitly unverified (do not invent)

- Whether `mongodb::options::ConnectionString::parse` accepts every URI used in the tests. The
  test file asserts the acceptance set; the parser was not executed here.
- The exact full body of `billing::validate_production_economics` beyond the substrings asserted
  in `tests/config_validation.rs`. The message shape recorded in §1.6 row 11 is the caller-side
  format string plus the asserted substrings. The authoritative body lives in the commerce spec.
- Per-assertion bodies of `commerce_followup_remediations.rs` and `auth_realtime_remediations.rs`
  (names, attributes and doc comments were read; individual assertion lines were not).
- Whether actix `Logger` emits `-` or an empty field for a missing `User-Agent` (the format string
  is verified; substitution behaviour was not exercised).
- `.github` CI: there are genuinely no workflow files, only `secret-scanning.yml`.

---

## 7. Corrections carried into `PARITY-SPEC.md`

1. `order_operation_key` embeds the literal `livemorph-backend` (hyphen), **not** the package name
   derived at runtime and **not** `livemorph_backend`.
2. `default_model()` is `"lucy-2.1"`, while `.env.example` ships `lucy-2.6`. Both facts must be
   reproduced; do not "fix" the default.
3. `credit_ledger {user_id:1, created_at:-1}` is created three times on the secondary DB: twice
   non-fatal (rows 33 and 51-adjacent) and once **fatal** (row 50). Preserve the fatal one.
4. `TokenPackage` has no `hd` field; `mid`/Studio is `popular: true`, not `hd`.
5. `config_revision()` falls back to `CARGO_PKG_VERSION` = `"1.8.0"`, so the TS `package.json`
   version must stay `1.8.0`.
6. `RUST_ENV` defaults to `production` (fail closed), not `development`; only `.env.example`
   ships `development`.
