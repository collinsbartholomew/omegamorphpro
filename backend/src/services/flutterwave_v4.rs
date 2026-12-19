//! Flutterwave API v4 integration — the ONLY Flutterwave rail (v3 is retired
//! and must never be called again).
//!
//! v4 is a separate API surface from v3, not a versioned path on the same host:
//! - Base host: production `https://f4bexperience.flutterwave.com`, sandbox
//!   `https://developersandbox-api.flutterwave.com` (NOT api.flutterwave.com/v4).
//! - Auth: OAuth 2.0 client_credentials access token (600s TTL) from the
//!   Keycloak-style IdP at `V4_TOKEN_URL`, posted as a
//!   `application/x-www-form-urlencoded` body — NOT the raw v3 secret key and
//!   NOT a JSON body. Tokens are cached process-local and refreshed at least
//!   60s before expiry (see [`access_token`]).
//! - Payments: the v4 general flow is customers → payment-methods → charges:
//!   - `POST {base}/customers` (only `email` is required) → `cus_...` id;
//!     `POST {base}/customers/search` reuses an existing customer by email.
//!   - `POST {base}/payment-methods` with a server-encrypted card → `pmd_...` id.
//!   - `POST {base}/charges` with `customer_id` + `payment_method_id` →
//!     `chg_...` id. Charge ids are `chg_...`; the merchant `reference` is a
//!     separate field (unique, 6–42 chars of `[A-Za-z0-9-]`).
//!   - `GET {base}/charges/{id}` verifies. Charge statuses are
//!     `succeeded|pending|failed|voided` — NOT v3's `"successful"`.
//! - Webhooks: `flutterwave-signature` header carrying Base64 HMAC-SHA256 of
//!   the raw request body, verified with the dashboard webhook secret hash.
//!   Events carry `type` (e.g. `charge.completed`) and `data.id` (the `chg_...`
//!   id). A webhook is never sufficient to provision: every settlement path
//!   re-fetches the charge upstream first.
//!
//! ## Card contract (server-side encryption — the key never ships to clients)
//!
//! v4 has NO hosted-checkout/payment-link endpoint: `POST /charges` REQUIRES
//! `customer_id` AND `payment_method_id`, and card payment methods can only be
//! created from AES-256-GCM ciphertext encrypted under the merchant
//! encryption key (Dashboard → Settings → APIs). Per the official v4 card
//! docs the MERCHANT performs that encryption — the documented backend SDKs
//! do it server-side — so this backend encrypts, and clients never carry the
//! key. Clients post the four PLAINTEXT card fields (over TLS, and only over
//! TLS) to the order endpoint, alongside the usual package/plan fields:
//!
//! ```json
//! {
//!   "flutterwave_card": {
//!     "card_number": "4242424242424242",
//!     "expiry_month": "08",
//!     "expiry_year": "32",
//!     "cvv": "123"
//!   }
//! }
//! ```
//!
//! [`encrypt_card_details`] validates + normalizes them, generates a fresh
//! 12-char alphanumeric nonce, and AES-256-GCM-seals each field under
//! `FLUTTERWAVE_ENCRYPTION_KEY` (Base64 of the 32-byte key — the SAME key the
//! retired client-side implementation embedded). The result is this exact
//! wire shape, forwarded to `POST {base}/payment-methods`:
//!
//! ```json
//! {
//!   "flutterwave_card": {
//!     "nonce": "w2zQDGCf1QXA",
//!     "encrypted_card_number": "Li/5y8DsxwD/FrDZgAS4AmFQDE8Pn1ed1BvjY3j0QoY=",
//!     "encrypted_expiry_month": "LyWZtiCL4oU7K65fWsOoA9B3",
//!     "encrypted_expiry_year": "LC8FYIrkmK6oMULiBskRx9L3",
//!     "encrypted_cvv": "Kiv9mwKcebmwbjWEN0Fd/ZBK2A=="
//!   }
//! }
//! ```
//!
//! Each `encrypted_*` value is Base64(ciphertext ‖ 16-byte GCM tag) with the
//! nonce's 12 ASCII bytes as the shared IV for all four fields — byte-for-byte
//! the format the retired client-side code produced (the known-answer tests
//! below pin it against the same independent reference vectors). Plaintext
//! exists only inside the request handler: it is encrypted, forwarded, and
//! dropped — never written to an order row, never logged, never echoed in
//! errors. The backend then creates-or-reuses the customer from the
//! authenticated user's email, tokenizes the card into a payment method, and
//! creates the charge; the `chg_...` id is stored as the order's
//! `provider_ref` and is the key every verify/sweeper/webhook path uses. If
//! the charge's `next_action` is a `redirect_url` (3DS), that URL is surfaced
//! as the order's `authorization_url`.
//!
//! Known gap (deliberately out of scope): card charges whose `next_action`
//! requires customer input (`requires_pin`, `requires_otp`,
//! `requires_additional_fields`) cannot be completed by this backend yet —
//! the v4 charge-authorization endpoint (PUT /charges/{id}) is not wired.
//! Those charges stay `pending` until authorized elsewhere; the sweeper and
//! webhook still settle them once they succeed upstream.
//!
//! Settlement is pull-based and never trusts a webhook alone: the verify
//! endpoint, the periodic sweeper, and the webhook all re-fetch the charge
//! upstream and enforce status + amount + currency before provisioning.

use crate::config::Config;
use crate::error::{AppError, AppResult};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};
use uuid::Uuid;

/// Production base host for the v4 API. The sandbox host is
/// `https://developersandbox-api.flutterwave.com`.
pub const V4_BASE_PROD: &str = "https://f4bexperience.flutterwave.com";
pub const V4_BASE_SANDBOX: &str = "https://developersandbox-api.flutterwave.com";
pub const V4_TOKEN_URL: &str =
    "https://idp.flutterwave.com/realms/flutterwave/protocol/openid-connect/token";

/// Default token lifetime the IdP reports (`expires_in`), in seconds.
pub const V4_TOKEN_DEFAULT_TTL_SECS: u64 = 600;
/// Refresh margin: a cached token is only reused while at least this much of
/// its lifetime remains, so every refresh happens >=60s before expiry. With
/// the default 600s TTL that leaves a 540s usable cache window.
pub const V4_TOKEN_REFRESH_MARGIN_SECS: u64 = 60;

/// Process-local access-token cache: `(access_token, expires_at)`. Single
/// process by design; a concurrent refresh race after expiry is harmless
/// because the token endpoint is idempotent.
static V4_TOKEN_CACHE: LazyLock<Mutex<Option<(String, Instant)>>> =
    LazyLock::new(|| Mutex::new(None));

#[derive(Debug, Serialize, Deserialize)]
pub struct V4TokenResponse {
    pub access_token: String,
    pub expires_in: Option<u64>,
    pub token_type: Option<String>,
}

/// True when the v4 rail can actually run: OAuth client credentials AND the
/// server-side card-encryption key are all present. This is the provider gate
/// used by bootstrap/settings/list-packages/order creation — without the
/// encryption key this backend cannot tokenize cards, so the rail must never
/// be advertised (fail closed). v4 has NO client-facing key of any kind: the
/// merchant encryption key lives only in this process's environment.
pub fn is_configured(cfg: &Config) -> bool {
    fn set(v: &Option<String>) -> bool {
        v.as_deref().map(|s| !s.trim().is_empty()).unwrap_or(false)
    }
    set(&cfg.flutterwave_client_id)
        && set(&cfg.flutterwave_client_secret)
        && set(&cfg.flutterwave_encryption_key)
}

fn v4_base(cfg: &Config) -> &'static str {
    if cfg.is_production() {
        V4_BASE_PROD
    } else {
        V4_BASE_SANDBOX
    }
}

/// Pure freshness check for the process-local token cache: a cached token is
/// reusable only while at least the refresh margin remains before expiry.
/// Extracted from the cache so the reuse/staleness boundary is unit-testable
/// without a live IdP.
pub fn token_is_fresh(expires_at: Instant, now: Instant) -> bool {
    expires_at.saturating_duration_since(now) >= Duration::from_secs(V4_TOKEN_REFRESH_MARGIN_SECS)
}

/// Read the cached token when it is still fresh; `None` when the cache is
/// empty, expired, or inside the refresh margin.
fn cached_access_token() -> Option<String> {
    let now = Instant::now();
    let cache = V4_TOKEN_CACHE.lock().expect("flutterwave v4 token cache");
    cache
        .as_ref()
        .and_then(|(token, expires_at)| token_is_fresh(*expires_at, now).then(|| token.clone()))
}

/// Acquire a v4 OAuth access token using client_credentials, reusing the
/// process-local cache while the cached token is fresh. This is the entry
/// point every provider call must use — never fetch per request.
pub async fn access_token(cfg: &Config) -> AppResult<String> {
    if let Some(token) = cached_access_token() {
        return Ok(token);
    }
    let token = fetch_token_response(cfg).await?;
    let ttl = token
        .expires_in
        .unwrap_or(V4_TOKEN_DEFAULT_TTL_SECS)
        .max(1);
    {
        let mut cache = V4_TOKEN_CACHE.lock().expect("flutterwave v4 token cache");
        *cache = Some((token.access_token.clone(), Instant::now() + Duration::from_secs(ttl)));
    }
    Ok(token.access_token)
}

/// Raw (uncached) token fetch. Kept public for diagnostics/parity with the
/// documented flow; production code must go through [`access_token`] so the
/// 600s token is not re-fetched per request.
pub async fn get_access_token(cfg: &Config) -> AppResult<String> {
    Ok(fetch_token_response(cfg).await?.access_token)
}

/// Acquire a v4 OAuth access token using client_credentials. The IdP is a
/// Keycloak-style token endpoint and REQUIRES an
/// `application/x-www-form-urlencoded` body with `client_id`, `client_secret`
/// and `grant_type=client_credentials` — a JSON body is rejected.
async fn fetch_token_response(cfg: &Config) -> AppResult<V4TokenResponse> {
    let client_id = cfg
        .flutterwave_client_id
        .as_deref()
        .unwrap_or("")
        .trim();
    let client_secret = cfg
        .flutterwave_client_secret
        .as_deref()
        .unwrap_or("")
        .trim();
    if client_id.is_empty() || client_secret.is_empty() {
        return Err(AppError::BadRequest(
            "flutterwave v4 requires FLUTTERWAVE_CLIENT_ID and FLUTTERWAVE_CLIENT_SECRET".into(),
        ));
    }
    let body = format!(
        "client_id={}&client_secret={}&grant_type=client_credentials",
        urlencoding::encode(client_id),
        urlencoding::encode(client_secret),
    );
    let resp = crate::services::http_client::shared()
        .post(V4_TOKEN_URL)
        .header("Content-Type", "application/x-www-form-urlencoded")
        .body(body)
        .send()
        .await
        .map_err(|e| AppError::Internal(format!("flutterwave token request failed: {e}")))?;
    if !resp.status().is_success() {
        return Err(AppError::Internal(format!(
            "flutterwave token endpoint returned HTTP {}",
            resp.status()
        )));
    }
    let token = resp
        .json::<V4TokenResponse>()
        .await
        .map_err(|e| AppError::Internal(format!("flutterwave token parse failed: {e}")))?;
    if token.access_token.trim().is_empty() {
        return Err(AppError::Internal(
            "flutterwave token endpoint returned an empty access_token".into(),
        ));
    }
    Ok(token)
}

/// v4 responses are wrapped in `{status, message, data}`. Unwrap `data` or
/// fail with the provider's own message.
fn envelope_data(value: &serde_json::Value) -> AppResult<&serde_json::Value> {
    let status = value.get("status").and_then(|v| v.as_str()).unwrap_or("");
    if !status.eq_ignore_ascii_case("success") {
        let message = value
            .get("message")
            .and_then(|v| v.as_str())
            .unwrap_or("unknown error");
        return Err(AppError::Internal(format!(
            "flutterwave v4 request failed: {message}"
        )));
    }
    value
        .get("data")
        .filter(|data| !data.is_null())
        .ok_or_else(|| AppError::Internal("flutterwave v4 response missing data".into()))
}

/// The `chg_...` charge id — the order's `provider_ref` and the key every
/// verify/sweeper/webhook lookup uses.
pub fn charge_id(charge: &serde_json::Value) -> AppResult<&str> {
    envelope_data(charge)?
        .get("id")
        .and_then(|v| v.as_str())
        .filter(|id| !id.is_empty())
        .ok_or_else(|| AppError::Internal("flutterwave charge response missing id".into()))
}

/// True when the charge envelope reports `data.status == "succeeded"`.
/// v4 statuses are `succeeded|pending|failed|voided` — NOT v3's `"successful"`.
/// Missing/malformed envelopes fail closed.
pub fn charge_is_succeeded(charge: &serde_json::Value) -> bool {
    charge
        .pointer("/data/status")
        .and_then(|v| v.as_str())
        .map(|status| status.eq_ignore_ascii_case("succeeded"))
        .unwrap_or(false)
}

/// The charge amount in MAJOR units (v4 charges are decimal, e.g. 20.0 USD).
pub fn charge_amount(charge: &serde_json::Value) -> Option<f64> {
    charge.pointer("/data/amount").and_then(|v| v.as_f64())
}

/// The charge's ISO 4217 currency, if present.
pub fn charge_currency(charge: &serde_json::Value) -> Option<&str> {
    charge.pointer("/data/currency").and_then(|v| v.as_str())
}

/// Verify a v4 charge paid the order. Same invariants as the retired v3
/// amount check — the MAJOR-unit amount is compared in subunits with a
/// half-subunit rounding tolerance (floats make `1.15 * 100.0 ==
/// 114.99999999999999`, so a naive floor rejects an exact 115-subunit
/// payment; `9.995` against a `10.00` order still fails, so underpayment is
/// still rejected), NaN/Inf/None fail closed, and there is no percentage
/// slack — PLUS case-insensitive currency equality. Both must hold.
pub fn charge_amount_matches(
    order_subunit: i64,
    amount: Option<f64>,
    order_currency: &str,
    currency: Option<&str>,
) -> bool {
    let Some(currency) = currency else {
        return false;
    };
    if !currency.eq_ignore_ascii_case(order_currency) {
        return false;
    }
    let Some(paid) = amount else {
        return false;
    };
    if !paid.is_finite() {
        return false;
    }
    let paid_in_units = paid * 100.0;
    let order_in_units = order_subunit as f64;
    paid_in_units >= order_in_units - 0.5
}

/// The URL the customer must visit to complete a charge that needs further
/// authorization (3DS redirect), from `data.next_action.redirect_url.url`.
/// Card charges that need a pin/OTP/additional fields have no URL — the order
/// simply stays pending until the charge settles upstream.
pub fn charge_redirect_url(charge: &serde_json::Value) -> Option<String> {
    charge
        .pointer("/data/next_action/redirect_url/url")
        .and_then(|v| v.as_str())
        .filter(|url| !url.is_empty())
        .map(str::to_string)
}

/// Client contract for v4 card collection — the PLAINTEXT card fields posted
/// over TLS to the order endpoints (see the module header). This backend
/// performs the AES-256-GCM encryption under the merchant encryption key;
/// the plaintext is validated, encrypted, forwarded to Flutterwave, and
/// dropped — never stored on an order row, never logged, never echoed.
#[derive(Debug, Clone, Deserialize)]
pub struct CardDetails {
    pub card_number: String,
    pub expiry_month: String,
    pub expiry_year: String,
    pub cvv: String,
}

/// Digits-only normalized card fields in the exact shapes the v4
/// payment-methods schema expects (and that the retired client-side
/// implementation produced before encrypting).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NormalizedCard {
    pub card_number: String,
    pub expiry_month: String,
    pub expiry_year: String,
    pub cvv: String,
}

impl CardDetails {
    /// True when every field has a well-formed shape (see [`Self::normalize`]).
    pub fn is_well_formed(&self) -> bool {
        self.normalize().is_ok()
    }

    /// Validate + normalize, mirroring the retired client-side field rules:
    /// - card number: 12–19 digits (spaces/dashes stripped);
    /// - expiry month: 1–2 digits in 01–12, zero-padded to two ("8" → "08");
    /// - expiry year: 2 digits; a 4-digit "20xx" input is reduced to "xx";
    /// - cvv: 3–4 digits.
    ///
    /// Fails closed with a static message — error text NEVER contains any
    /// card field value. (Luhn and past-expiry checks stay client-side, as
    /// before; Flutterwave rejects anything malformed regardless.)
    pub fn normalize(&self) -> AppResult<NormalizedCard> {
        let digits_only = |raw: &str| -> String {
            raw.chars().filter(|c| c.is_ascii_digit()).collect()
        };
        let number = digits_only(&self.card_number);
        if !(12..=19).contains(&number.len()) {
            return Err(AppError::BadRequest(
                "malformed flutterwave card number".into(),
            ));
        }
        let month_digits = digits_only(&self.expiry_month);
        if !(1..=2).contains(&month_digits.len()) {
            return Err(AppError::BadRequest(
                "malformed flutterwave card expiry month".into(),
            ));
        }
        let month_num: u32 = month_digits
            .parse()
            .ok()
            .filter(|m| (1..=12).contains(m))
            .ok_or_else(|| {
                AppError::BadRequest("malformed flutterwave card expiry month".into())
            })?;
        let month = format!("{month_num:02}");
        let mut year_digits = digits_only(&self.expiry_year);
        if year_digits.len() == 4 && year_digits.starts_with("20") {
            year_digits.drain(0..2);
        }
        if year_digits.len() != 2 {
            return Err(AppError::BadRequest(
                "malformed flutterwave card expiry year".into(),
            ));
        }
        let cvv = digits_only(&self.cvv);
        if !(3..=4).contains(&cvv.len()) {
            return Err(AppError::BadRequest(
                "malformed flutterwave card cvv".into(),
            ));
        }
        Ok(NormalizedCard {
            card_number: number,
            expiry_month: month,
            expiry_year: year_digits,
            cvv,
        })
    }
}

/// Random 12-char [A-Za-z0-9] nonce from the OS CSPRNG — the shared AES-GCM
/// IV for all four field ciphertexts. Same shape as the retired client-side
/// generator (the v4 API documents the nonce as a single-use 12-character
/// alphanumeric string for field-level encryption).
pub fn generate_nonce() -> AppResult<String> {
    use getrandom::getrandom;
    const ALPHABET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    let mut raw = [0u8; 12];
    getrandom(&mut raw).map_err(|e| AppError::Internal(format!("nonce rng failed: {e}")))?;
    Ok(raw
        .iter()
        .map(|b| ALPHABET[(*b % 62) as usize] as char)
        .collect())
}

/// AES-256-GCM seal of one card field: `ciphertext ‖ 16-byte tag`. The 12
/// ASCII bytes of the nonce are the IV. Well-known RustCrypto AES-GCM —
/// never hand-rolled.
fn seal_field(key: &[u8; 32], iv: &[u8; 12], plaintext: &[u8]) -> AppResult<Vec<u8>> {
    use aes_gcm::aead::{Aead, KeyInit};
    use aes_gcm::{Aes256Gcm, Key, Nonce};
    // Both lengths are fixed by the signature, so construction cannot fail.
    let key_array = Key::<Aes256Gcm>::from_slice(key);
    let nonce = Nonce::from_slice(iv);
    let cipher = Aes256Gcm::new(key_array);
    cipher
        .encrypt(nonce, plaintext)
        .map_err(|e| AppError::Internal(format!("flutterwave card seal failed: {e}")))
}

/// Encrypt the four normalized card fields under `key` with `nonce` as the
/// shared IV into the v4 payment-methods wire shape. Pure and deterministic
/// (no config, no RNG) so the known-answer tests can pin the wire format.
pub fn encrypt_card(
    key: &[u8; 32],
    nonce: &str,
    card: &NormalizedCard,
) -> AppResult<EncryptedCardPayload> {
    use base64::Engine;
    let iv: [u8; 12] = nonce
        .as_bytes()
        .try_into()
        .map_err(|_| AppError::BadRequest("flutterwave card nonce must be 12 characters".into()))?;
    let seal = |field: &str| {
        seal_field(key, &iv, field.as_bytes())
            .map(|bytes| base64::engine::general_purpose::STANDARD.encode(bytes))
    };
    Ok(EncryptedCardPayload {
        nonce: nonce.to_string(),
        encrypted_card_number: seal(&card.card_number)?,
        encrypted_expiry_month: seal(&card.expiry_month)?,
        encrypted_expiry_year: seal(&card.expiry_year)?,
        encrypted_cvv: seal(&card.cvv)?,
    })
}

/// Decode `FLUTTERWAVE_ENCRYPTION_KEY` (Base64 of exactly 32 bytes — the same
/// value the client .env used to carry). Fails closed on missing/invalid
/// input; error text never contains the key or any card data.
fn decode_encryption_key(raw: Option<&str>) -> AppResult<[u8; 32]> {
    use base64::Engine;
    let raw = raw
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| {
            AppError::Internal("FLUTTERWAVE_ENCRYPTION_KEY is not configured".into())
        })?;
    let decoded = base64::engine::general_purpose::STANDARD
        .decode(raw)
        .map_err(|_| {
            AppError::Internal("FLUTTERWAVE_ENCRYPTION_KEY is not valid Base64".into())
        })?;
    decoded
        .try_into()
        .map_err(|_| {
            AppError::Internal("FLUTTERWAVE_ENCRYPTION_KEY must decode to exactly 32 bytes".into())
        })
}

/// Production entry point: server-side card encryption. Validates +
/// normalizes the plaintext fields, decodes the configured merchant key,
/// generates a fresh nonce, and seals all four fields. The plaintext
/// [`CardDetails`] goes out of scope with the caller's request handler; the
/// returned ciphertext is forwarded once to `POST /payment-methods` and
/// dropped — nothing card-shaped is stored or logged here.
pub fn encrypt_card_details(cfg: &Config, card: &CardDetails) -> AppResult<EncryptedCardPayload> {
    let key = decode_encryption_key(cfg.flutterwave_encryption_key.as_deref())?;
    let normalized = card.normalize()?;
    let nonce = generate_nonce()?;
    encrypt_card(&key, &nonce, &normalized)
}

/// The v4 payment-methods wire shape — now PRODUCED server-side by
/// [`encrypt_card_details`] (clients never see the key nor build this
/// object). Each `encrypted_*` value is Base64(ciphertext ‖ 16-byte GCM tag)
/// of the corresponding card field under the merchant encryption key, with
/// `nonce` (12 alphanumeric chars) as the shared IV for all four fields.
#[derive(Debug, Clone, Deserialize)]
pub struct EncryptedCardPayload {
    /// 12-char alphanumeric AES-GCM IV shared by all four ciphertexts below.
    pub nonce: String,
    pub encrypted_card_number: String,
    pub encrypted_expiry_month: String,
    pub encrypted_expiry_year: String,
    pub encrypted_cvv: String,
}

impl EncryptedCardPayload {
    /// Shape check performed before any provider call: the IdP rejects a bad
    /// nonce or an empty ciphertext with CLIENT_ENCRYPTION_ERROR (422), so
    /// fail fast with a clean 400 instead.
    pub fn is_well_formed(&self) -> bool {
        self.nonce.len() == 12
            && self.nonce
                .chars()
                .all(|c| c.is_ascii_alphanumeric())
            && !self.encrypted_card_number.is_empty()
            && !self.encrypted_expiry_month.is_empty()
            && !self.encrypted_expiry_year.is_empty()
            && !self.encrypted_cvv.is_empty()
    }
}

/// Create a v4 customer entity. Only `email` is required by the API.
/// Returns the `cus_...` id.
pub async fn create_customer(cfg: &Config, token: &str, email: &str) -> AppResult<String> {
    let url = format!("{}/customers", v4_base(cfg));
    let resp = crate::services::http_client::shared()
        .post(url)
        .bearer_auth(token)
        .header("X-Idempotency-Key", Uuid::new_v4().simple().to_string())
        .json(&json!({ "email": email }))
        .send()
        .await
        .map_err(|e| AppError::Internal(format!("flutterwave customer create failed: {e}")))?;
    if !resp.status().is_success() {
        return Err(AppError::Internal(format!(
            "flutterwave customer create returned HTTP {}",
            resp.status()
        )));
    }
    let value: serde_json::Value = resp
        .json()
        .await
        .map_err(|e| AppError::Internal(format!("flutterwave customer create parse failed: {e}")))?;
    envelope_data(&value)?
        .get("id")
        .and_then(|v| v.as_str())
        .filter(|id| !id.is_empty())
        .map(str::to_string)
        .ok_or_else(|| {
            AppError::Internal("flutterwave customer create response missing id".into())
        })
}

/// Look up an existing customer by email. A failed search degrades to
/// `Ok(None)` so a flaky search cannot block a purchase — the caller then
/// falls through to create, and a duplicate customer entity is harmless
/// compared to failing checkout.
async fn find_customer_by_email(
    cfg: &Config,
    token: &str,
    email: &str,
) -> AppResult<Option<String>> {
    let url = format!("{}/customers/search", v4_base(cfg));
    let resp = crate::services::http_client::shared()
        .post(url)
        .bearer_auth(token)
        .json(&json!({ "email": email }))
        .send()
        .await;
    let Ok(resp) = resp else {
        return Ok(None);
    };
    if !resp.status().is_success() {
        return Ok(None);
    }
    let Ok(value) = resp.json::<serde_json::Value>().await else {
        return Ok(None);
    };
    let Ok(data) = envelope_data(&value) else {
        return Ok(None);
    };
    Ok(data
        .as_array()
        .and_then(|items| items.first())
        .and_then(|customer| customer.get("id"))
        .and_then(|v| v.as_str())
        .filter(|id| !id.is_empty())
        .map(str::to_string))
}

/// Create-or-reuse the customer entity for `email`: search first (one
/// customer per user across repeated purchases), create when absent.
pub async fn get_or_create_customer(cfg: &Config, token: &str, email: &str) -> AppResult<String> {
    match find_customer_by_email(cfg, token, email).await {
        Ok(Some(id)) => Ok(id),
        Ok(None) | Err(_) => create_customer(cfg, token, email).await,
    }
}

/// Tokenize a server-encrypted card into a payment method. Body shape per the
/// v4 card-payments guide: `{"type":"card","card":{...}}` with the four
/// AES-256-GCM ciphertexts and their shared nonce (produced by
/// [`encrypt_card_details`]). Returns the `pmd_...` id.
pub async fn create_payment_method(
    cfg: &Config,
    token: &str,
    card: &EncryptedCardPayload,
) -> AppResult<String> {
    if !card.is_well_formed() {
        return Err(AppError::BadRequest(
            "malformed flutterwave encrypted card payload".into(),
        ));
    }
    let url = format!("{}/payment-methods", v4_base(cfg));
    let resp = crate::services::http_client::shared()
        .post(url)
        .bearer_auth(token)
        .header("X-Idempotency-Key", Uuid::new_v4().simple().to_string())
        .json(&json!({
            "type": "card",
            "card": {
                "nonce": card.nonce,
                "encrypted_card_number": card.encrypted_card_number,
                "encrypted_expiry_month": card.encrypted_expiry_month,
                "encrypted_expiry_year": card.encrypted_expiry_year,
                "encrypted_cvv": card.encrypted_cvv,
            },
        }))
        .send()
        .await
        .map_err(|e| AppError::Internal(format!("flutterwave payment-method create failed: {e}")))?;
    let http_status = resp.status();
    if !http_status.is_success() {
        // A 4xx here means the client's card payload was rejected (bad
        // encryption, declined card); a 5xx is a provider-side fault.
        return Err(if http_status.is_client_error() {
            AppError::BadRequest("flutterwave could not tokenize the card".into())
        } else {
            AppError::Internal(format!(
                "flutterwave payment-method create returned HTTP {http_status}"
            ))
        });
    }
    let value: serde_json::Value = resp.json().await.map_err(|e| {
        AppError::Internal(format!("flutterwave payment-method create parse failed: {e}"))
    })?;
    envelope_data(&value)?
        .get("id")
        .and_then(|v| v.as_str())
        .filter(|id| !id.is_empty())
        .map(str::to_string)
        .ok_or_else(|| {
            AppError::Internal("flutterwave payment-method response missing id".into())
        })
}

/// Create a v4 charge. Returns the charge id (`chg_...`) and any hosted
/// authorization URL for the customer to complete payment.
pub async fn create_charge(
    cfg: &Config,
    token: &str,
    reference: &str,
    amount: f64,
    currency: &str,
    customer_id: &str,
    payment_method_id: &str,
) -> AppResult<serde_json::Value> {
    let body = json!({
        "amount": amount,
        "currency": currency,
        "reference": reference,
        "customer_id": customer_id,
        "payment_method_id": payment_method_id,
    });
    let url = format!("{}/charges", v4_base(cfg));
    let resp = crate::services::http_client::shared()
        .post(url)
        .bearer_auth(token)
        .header("X-Idempotency-Key", reference)
        .json(&body)
        .send()
        .await
        .map_err(|e| AppError::Internal(format!("flutterwave charge create failed: {e}")))?;
    if !resp.status().is_success() {
        return Err(AppError::Internal(format!(
            "flutterwave charge create returned HTTP {}",
            resp.status()
        )));
    }
    resp.json::<serde_json::Value>()
        .await
        .map_err(|e| AppError::Internal(format!("flutterwave charge parse failed: {e}")))
}

/// Retrieve and verify a v4 charge by its `chg_...` id.
pub async fn verify_charge(cfg: &Config, token: &str, charge_id: &str) -> AppResult<serde_json::Value> {
    let url = format!("{}/charges/{}", v4_base(cfg), charge_id);
    let resp = crate::services::http_client::shared()
        .get(url)
        .bearer_auth(token)
        .send()
        .await
        .map_err(|e| AppError::Internal(format!("flutterwave charge verify failed: {e}")))?;
    if !resp.status().is_success() {
        return Err(AppError::Internal(format!(
            "flutterwave charge verify returned HTTP {}",
            resp.status()
        )));
    }
    resp.json::<serde_json::Value>()
        .await
        .map_err(|e| AppError::Internal(format!("flutterwave charge verify parse failed: {e}")))
}

/// Verify a v4 webhook signature: Base64 HMAC-SHA256 of the raw request body
/// using the dashboard webhook secret hash. Compared in constant time.
pub fn verify_v4_webhook_signature(secret_hash: &str, body: &[u8], signature_b64: &str) -> bool {
    use base64::Engine;
    use hmac::{Hmac, KeyInit, Mac};
    use sha2::Sha256;
    type HmacSha256 = Hmac<Sha256>;

    let Ok(mut mac) = HmacSha256::new_from_slice(secret_hash.as_bytes()) else {
        return false;
    };
    mac.update(body);
    let expected = base64::engine::general_purpose::STANDARD.encode(mac.finalize().into_bytes());
    use subtle::ConstantTimeEq;
    expected.len() == signature_b64.len()
        && bool::from(expected.as_bytes().ct_eq(signature_b64.as_bytes()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_cache_is_reused_while_fresh_and_refreshed_after_expiry() {
        let now = Instant::now();
        // A token with well over the refresh margin remaining is reused —
        // no IdP round-trip (this is what keeps the 600s token from being
        // fetched per request).
        *V4_TOKEN_CACHE.lock().expect("cache") =
            Some(("tok-fresh".to_string(), now + Duration::from_secs(300)));
        assert_eq!(cached_access_token().as_deref(), Some("tok-fresh"));

        // Inside the 60s refresh margin the cache is treated as stale and a
        // fresh token must be fetched (>=60s-before-expiry rule).
        *V4_TOKEN_CACHE.lock().expect("cache") =
            Some(("tok-stale".to_string(), now + Duration::from_secs(30)));
        assert_eq!(cached_access_token(), None);

        // Expired entries are never reused.
        *V4_TOKEN_CACHE.lock().expect("cache") =
            Some(("tok-expired".to_string(), now - Duration::from_secs(5)));
        assert_eq!(cached_access_token(), None);

        // An empty cache yields None (forces a fetch).
        *V4_TOKEN_CACHE.lock().expect("cache") = None;
        assert_eq!(cached_access_token(), None);
    }

    #[test]
    fn token_is_fresh_boundary_is_the_refresh_margin() {
        let now = Instant::now();
        let margin = Duration::from_secs(V4_TOKEN_REFRESH_MARGIN_SECS);
        assert!(token_is_fresh(now + margin, now));
        assert!(token_is_fresh(now + margin + Duration::from_secs(1), now));
        assert!(!token_is_fresh(now + margin - Duration::from_secs(1), now));
        assert!(!token_is_fresh(now, now));
        assert!(!token_is_fresh(now - Duration::from_secs(1), now));
    }

    #[test]
    fn charge_amount_matches_enforces_tolerance_and_currency() {
        // Float representation makes 1.15 * 100.0 == 114.99999999999999, so a
        // naive floor rejects an exact 115-subunit payment.
        assert!(charge_amount_matches(115, Some(1.15), "USD", Some("USD")));
        // Real underpayments are still rejected (no rounding up, no slack).
        assert!(!charge_amount_matches(1000, Some(9.995), "USD", Some("USD")));
        assert!(!charge_amount_matches(1000, Some(9.99), "USD", Some("USD")));
        // Exact and overpayment pass.
        assert!(charge_amount_matches(1000, Some(10.0), "USD", Some("USD")));
        assert!(charge_amount_matches(1000, Some(10.01), "USD", Some("USD")));
        // Non-finite / missing amounts fail closed.
        assert!(!charge_amount_matches(1000, Some(f64::NAN), "USD", Some("USD")));
        assert!(!charge_amount_matches(1000, Some(f64::INFINITY), "USD", Some("USD")));
        assert!(!charge_amount_matches(1000, None, "USD", Some("USD")));
        // Currency must be present and equal case-insensitively.
        assert!(charge_amount_matches(1000, Some(10.0), "USD", Some("usd")));
        assert!(!charge_amount_matches(1000, Some(10.0), "USD", Some("NGN")));
        assert!(!charge_amount_matches(1000, Some(10.0), "USD", None));
    }

    #[test]
    fn charge_settlement_reads_fail_closed_on_malformed_envelopes() {
        let succeeded = json!({
            "status": "success",
            "message": "Charge retrieved",
            "data": {
                "id": "chg_RCDsCBDyaV",
                "amount": 25.0,
                "currency": "USD",
                "status": "succeeded",
                "reference": "order-123",
            }
        });
        assert!(charge_is_succeeded(&succeeded));
        assert_eq!(charge_amount(&succeeded), Some(25.0));
        assert_eq!(charge_currency(&succeeded), Some("USD"));
        assert_eq!(charge_id(&succeeded).unwrap(), "chg_RCDsCBDyaV");

        for status in ["pending", "failed", "voided"] {
            let mut charge = succeeded.clone();
            charge["data"]["status"] = json!(status);
            assert!(!charge_is_succeeded(&charge), "{status} must not settle");
        }
        // v3's "successful" is NOT a v4 status and must not settle.
        let mut legacy = succeeded.clone();
        legacy["data"]["status"] = json!("successful");
        assert!(!charge_is_succeeded(&legacy));

        assert!(!charge_is_succeeded(&json!({})));
        assert!(!charge_is_succeeded(&json!({ "status": "failed", "data": null })));
        assert_eq!(charge_amount(&json!({})), None);
        assert_eq!(charge_currency(&json!({})), None);
        assert!(charge_id(&json!({})).is_err());
        assert_eq!(charge_redirect_url(&succeeded), None);
        let mut with_redirect = succeeded.clone();
        with_redirect["data"]["next_action"] = json!({
            "type": "redirect_url",
            "redirect_url": { "url": "https://sandbox.example/3ds" }
        });
        assert_eq!(
            charge_redirect_url(&with_redirect).as_deref(),
            Some("https://sandbox.example/3ds")
        );
    }

    #[test]
    fn webhook_signature_accepts_valid_signature_and_rejects_tampering() {
        // Known-answer vector: Base64(HMAC-SHA256("whsec_unit_test_secret_hash",
        // body)) computed independently of this module's encoder.
        let secret = "whsec_unit_test_secret_hash";
        let body = b"{\"type\":\"charge.completed\",\"data\":{\"id\":\"chg_KNOWNANSWER1\"}}";
        let signature = "ifBjjwciCwqdQ5zt7HiIWbHhekOiSfps12vv25uE9+k=";

        assert!(verify_v4_webhook_signature(secret, body, signature));
        // Wrong signature, wrong body, wrong secret, empty signature, and a
        // truncated signature must all be rejected.
        assert!(!verify_v4_webhook_signature(
            secret,
            body,
            "jczKnxFvH/agt/NdpvqNu7e7C1lhQBjFHRGQs6Q+nEg="
        ));
        assert!(!verify_v4_webhook_signature(
            secret,
            b"{\"type\":\"charge.completed\",\"data\":{\"id\":\"chg_OTHER\"}}",
            signature
        ));
        assert!(!verify_v4_webhook_signature(
            "whsec_some_other_secret",
            body,
            signature
        ));
        assert!(!verify_v4_webhook_signature(secret, body, ""));
        assert!(!verify_v4_webhook_signature(
            secret,
            body,
            &signature[..signature.len() - 4]
        ));
    }

    #[test]
    fn encrypted_card_payload_shape_is_validated_before_provider_calls() {
        let mut card = EncryptedCardPayload {
            nonce: "w2zQDGCf1QXA".to_string(),
            encrypted_card_number: "Li/5y8DsxwD/FrDZgAS4AmFQDE8Pn1ed1BvjY3j0QoY=".to_string(),
            encrypted_expiry_month: "LyWZtiCL4oU7K65fWsOoA9B3".to_string(),
            encrypted_expiry_year: "LC8FYIrkmK6oMULiBskRx9L3".to_string(),
            encrypted_cvv: "Kiv9mwKcebmwbjWEN0Fd/ZBK2A==".to_string(),
        };
        assert!(card.is_well_formed());
        card.nonce = "short".to_string();
        assert!(!card.is_well_formed());
        card.nonce = "w2zQDGCf1QXA!".to_string(); // non-alphanumeric
        assert!(!card.is_well_formed());
        card.nonce = "w2zQDGCf1QXA".to_string();
        card.encrypted_cvv = String::new();
        assert!(!card.is_well_formed());
    }

    #[test]
    fn server_side_encryption_matches_reference_vectors() {
        // Known-answer vectors produced OFFLINE with Python `cryptography`
        // (AESGCM.encrypt → base64(ciphertext ‖ 16-byte tag)) — the same
        // independent reference the retired client-side implementation was
        // tested against. Byte-for-byte equality proves the server-side wire
        // format is identical: key = 0x00..0x1f (Base64
        // "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="), IV = the 12 ASCII
        // bytes of the nonce "w2zQDGCf1QXA", shared by all four fields.
        let key: [u8; 32] = {
            let mut k = [0u8; 32];
            for (i, b) in k.iter_mut().enumerate() {
                *b = i as u8;
            }
            k
        };
        let card = NormalizedCard {
            card_number: "4242424242424242".into(),
            expiry_month: "08".into(),
            expiry_year: "32".into(),
            cvv: "123".into(),
        };
        let payload = encrypt_card(&key, "w2zQDGCf1QXA", &card).expect("seal");
        assert!(payload.is_well_formed());
        assert_eq!(payload.nonce, "w2zQDGCf1QXA");
        assert_eq!(
            payload.encrypted_card_number,
            "c3450M4rMbN76/4TNxOcXu7otpbKNdvTJ5EVXgmN4vk="
        );
        assert_eq!(payload.encrypted_expiry_month, "d3Q6Y9Nxxvy34MIIY2Js95rw");
        assert_eq!(payload.encrypted_expiry_year, "dH4KooXZdztxH8mkNir97coV");
        assert_eq!(payload.encrypted_cvv, "dn4+WV0UKfZF2sEjU5deG36TXg==");

        // Seal layer: NIST SP 800-38D Test Case 13 (AES-256, 96-bit IV, empty
        // plaintext ⇒ the output is exactly the 16-byte tag).
        let tc13 = seal_field(&[0u8; 32], &[0u8; 12], b"").expect("seal");
        assert_eq!(
            tc13,
            hex::decode("530f8afbc74536b9a963b4f1c4cb738b").expect("hex")
        );
    }

    #[test]
    fn card_details_normalization_is_fail_closed() {
        let ok = CardDetails {
            card_number: "4242 4242-4242 4242".into(),
            expiry_month: "8".into(),
            expiry_year: "2032".into(),
            cvv: "1234".into(),
        };
        assert!(ok.is_well_formed());
        let normalized = ok.normalize().expect("normalize");
        assert_eq!(normalized.card_number, "4242424242424242");
        assert_eq!(normalized.expiry_month, "08");
        assert_eq!(normalized.expiry_year, "32");
        assert_eq!(normalized.cvv, "1234");

        // Every malformed shape fails closed (static error text, never the
        // field values). Synthetic fixtures only — no real card data.
        let malformed = [
            CardDetails { card_number: "42424242424".into(), ..ok.clone() },           // 11 digits
            CardDetails { card_number: "42424242424242424242".into(), ..ok.clone() },  // 20 digits
            CardDetails { card_number: String::new(), ..ok.clone() },
            CardDetails { expiry_month: "0".into(), ..ok.clone() },                    // month 0
            CardDetails { expiry_month: "00".into(), ..ok.clone() },
            CardDetails { expiry_month: "13".into(), ..ok.clone() },
            CardDetails { expiry_month: "008".into(), ..ok.clone() },                  // 3 digits
            CardDetails { expiry_year: "203".into(), ..ok.clone() },
            CardDetails { expiry_year: "3".into(), ..ok.clone() },
            CardDetails { cvv: "12".into(), ..ok.clone() },
            CardDetails { cvv: "12345".into(), ..ok.clone() },
        ];
        for bad in malformed {
            assert!(bad.normalize().is_err());
            assert!(!bad.is_well_formed());
        }
    }

    #[test]
    fn generated_nonce_is_12_alphanumeric_and_varies() {
        let first = generate_nonce().expect("nonce");
        let second = generate_nonce().expect("nonce");
        assert_eq!(first.len(), 12);
        assert!(first.chars().all(|c| c.is_ascii_alphanumeric()));
        assert_ne!(first, second);
    }

    #[test]
    fn encryption_key_must_decode_to_32_bytes() {
        // The merchant key is Base64 of exactly 32 bytes (the same value the
        // client .env used to carry). Missing/invalid input fails closed with
        // static messages that never echo the key.
        assert!(decode_encryption_key(None).is_err());
        assert!(decode_encryption_key(Some("")).is_err());
        assert!(decode_encryption_key(Some("   ")).is_err());
        assert!(decode_encryption_key(Some("not base64!")).is_err());
        assert!(decode_encryption_key(Some("c2hvcnQ=")).is_err()); // "short" — 5 bytes
        let key = decode_encryption_key(Some("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="))
            .expect("valid key");
        assert_eq!(key[0], 0x00);
        assert_eq!(key[31], 0x1f);
    }

    #[test]
    fn encrypt_card_details_requires_configured_key_and_valid_card() {
        let mut cfg = crate::config::tests::cfg_with(None, "default-model");
        cfg.flutterwave_client_id = Some("client-id".into());
        cfg.flutterwave_client_secret = Some("client-secret".into());
        let card = CardDetails {
            card_number: "4242424242424242".into(),
            expiry_month: "08".into(),
            expiry_year: "32".into(),
            cvv: "123".into(),
        };
        // No encryption key ⇒ the rail is not configured at all (the provider
        // is never advertised — fail closed) and encryption errors out.
        assert!(!is_configured(&cfg));
        assert!(encrypt_card_details(&cfg, &card).is_err());
        // Valid key ⇒ configured, and a well-formed payload under a fresh
        // random nonce each time.
        cfg.flutterwave_encryption_key =
            Some("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=".into());
        assert!(is_configured(&cfg));
        let first = encrypt_card_details(&cfg, &card).expect("encrypt");
        let second = encrypt_card_details(&cfg, &card).expect("encrypt");
        assert!(first.is_well_formed());
        assert!(second.is_well_formed());
        assert_ne!(first.nonce, second.nonce);
        // Malformed card ⇒ clean failure even with a valid key configured.
        let bad = CardDetails { card_number: "12".into(), ..card.clone() };
        assert!(encrypt_card_details(&cfg, &bad).is_err());
    }
}