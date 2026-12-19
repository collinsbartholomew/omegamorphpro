//! NOWPayments (crypto / USDT) integration.
//!
//! Flow mirrors the original Electron BuyCredits crypto path:
//! 1. Create invoice via NOWPayments API
//! 2. Client shows pay_address + pay_amount + tracks status
//! 3. Poll invoice status until finished / failed / expired
//! 4. On finished → provision credits (same ledger path as Paystack)

use crate::config::Config;
use crate::error::{AppError, AppResult};
use serde::{Deserialize, Serialize};
use std::sync::Arc;

const API_BASE: &str = "https://api.nowpayments.io/v1";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CryptoInvoice {
    #[serde(deserialize_with = "deserialize_payment_id")]
    pub payment_id: String,
    pub payment_status: String,
    pub pay_address: Option<String>,
    pub pay_amount: Option<f64>,
    pub pay_currency: Option<String>,
    pub actually_paid: Option<f64>,
    pub price_amount: Option<f64>,
    pub price_currency: Option<String>,
    pub order_id: Option<String>,
    pub purchase_id: Option<String>,
    pub outcome_amount: Option<f64>,
    pub outcome_currency: Option<String>,
    pub network: Option<String>,
    pub expiration_estimate_date: Option<String>,
}

/// NOWPayments documents `payment_id` as an integer but returns it as a string
/// in some responses. Accept either JSON representation and store one canonical
/// decimal form so invoice creation, status checks, and provider refs agree.
fn deserialize_payment_id<'de, D>(deserializer: D) -> Result<String, D::Error>
where
    D: serde::Deserializer<'de>,
{
    struct PaymentIdVisitor;

    impl<'de> serde::de::Visitor<'de> for PaymentIdVisitor {
        type Value = String;

        fn expecting(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            formatter.write_str("a non-negative decimal payment ID as a string or integer")
        }

        fn visit_str<E>(self, value: &str) -> Result<Self::Value, E>
        where
            E: serde::de::Error,
        {
            if value.is_empty() || !value.bytes().all(|byte| byte.is_ascii_digit()) {
                return Err(E::custom("payment_id must contain only decimal digits"));
            }

            let canonical = value.trim_start_matches('0');
            Ok(if canonical.is_empty() {
                "0".to_string()
            } else {
                canonical.to_string()
            })
        }

        fn visit_u64<E>(self, value: u64) -> Result<Self::Value, E>
        where
            E: serde::de::Error,
        {
            Ok(value.to_string())
        }

        fn visit_i64<E>(self, value: i64) -> Result<Self::Value, E>
        where
            E: serde::de::Error,
        {
            if value < 0 {
                return Err(E::custom("payment_id must not be negative"));
            }
            Ok(value.to_string())
        }
    }

    deserializer.deserialize_any(PaymentIdVisitor)
}

#[derive(Debug, Serialize)]
struct CreatePaymentBody<'a> {
    price_amount: f64,
    price_currency: &'a str,
    pay_currency: &'a str,
    order_id: &'a str,
    order_description: &'a str,
    ipn_callback_url: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    success_url: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    cancel_url: Option<&'a str>,
}

fn api_key(cfg: &Config) -> AppResult<&str> {
    cfg.nowpayments_api_key
        .as_deref()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| AppError::Internal("NOWPAYMENTS_API_KEY not configured".into()))
}

/// Create a crypto invoice. `pay_currency` e.g. "usdttrc20" or "usdterc20".
pub async fn create_invoice(
    cfg: &Arc<Config>,
    price_usd: f64,
    order_id: &str,
    description: &str,
    pay_currency: &str,
) -> AppResult<CryptoInvoice> {
    let key = api_key(cfg)?;
    // ONLY the dedicated IPN URL. The old fallback was
    // PAYSTACK_CALLBACK_URL, which is a GET browser-return endpoint, so
    // POSTed IPNs never reached webhook_nowpayments and crypto orders
    // silently relied on the poller. Fall back to the derived
    // PUBLIC_BASE_URL webhook path instead.
    let derived_ipn = format!(
        "{}/api/v1/payments/webhook/nowpayments",
        cfg.public_base_url.trim_end_matches('/')
    );
    let callback = cfg
        .nowpayments_ipn_callback_url
        .as_deref()
        .unwrap_or(derived_ipn.as_str());

    let body = CreatePaymentBody {
        price_amount: price_usd,
        price_currency: "usd",
        pay_currency,
        order_id,
        order_description: description,
        ipn_callback_url: Some(callback),
        success_url: None,
        cancel_url: None,
    };

    let client = crate::services::http_client::shared();
    let res = client
        .post(format!("{API_BASE}/payment"))
        .header("x-api-key", key)
        .header("Content-Type", "application/json")
        .json(&body)
        .send()
        .await
        .map_err(|e| AppError::Internal(format!("nowpayments request: {e}")))?;

    let status = res.status();
    let text = res
        .text()
        .await
        .map_err(|_e| AppError::Internal("nowpayments response error".into()))?;

    if !status.is_success() {
        tracing::error!(status = %status, body = %text, "NOWPayments create failed");
        return Err(AppError::BadRequest(
            "payment provider rejected the request".into(),
        ));
    }

    serde_json::from_str::<CryptoInvoice>(&text)
        .map_err(|e| AppError::Internal(format!("nowpayments parse: {e}")))
}

/// Poll payment status by NOWPayments payment_id.
pub async fn get_payment_status(cfg: &Arc<Config>, payment_id: &str) -> AppResult<CryptoInvoice> {
    let key = api_key(cfg)?;
    // payment_id comes from a URL path segment (actix percent-decodes it), so
    // reject anything that could inject path/query structure upstream.
    if payment_id.is_empty()
        || !payment_id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    {
        return Err(AppError::BadRequest("invalid payment_id".into()));
    }
    let client = crate::services::http_client::shared();
    let res = client
        .get(format!("{API_BASE}/payment/{payment_id}"))
        .header("x-api-key", key)
        .send()
        .await
        .map_err(|e| AppError::Internal(format!("nowpayments status: {e}")))?;

    let status = res.status();
    let text = res
        .text()
        .await
        .map_err(|e| AppError::Internal(format!("nowpayments status body: {e}")))?;

    if !status.is_success() {
        tracing::error!(status = %status, body = %text, "NOWPayments status check failed");
        return Err(AppError::BadRequest("payment status check failed".into()));
    }

    serde_json::from_str::<CryptoInvoice>(&text)
        .map_err(|e| AppError::Internal(format!("nowpayments status parse: {e}")))
}

/// Map NOWPayments status → our order lifecycle.
/// Only `finished` counts as paid (funds fully settled); `confirmed` means the
/// chain accepted the payment but funds are still being sent, so treating it
/// as paid could provision credits for a payment that later fails.
/// failed / expired / refunded → terminal failure.
pub fn is_paid(status: &str) -> bool {
    matches!(status.to_ascii_lowercase().as_str(), "finished")
}

pub fn is_terminal_failure(status: &str) -> bool {
    matches!(
        status.to_ascii_lowercase().as_str(),
        "failed" | "expired" | "refunded"
    )
}

pub fn is_in_flight(status: &str) -> bool {
    matches!(
        status.to_ascii_lowercase().as_str(),
        "waiting" | "confirming" | "confirmed" | "sending" | "partially_paid"
    )
}

/// True when the reported payment actually covers the quoted amount.
/// Compares `actually_paid` against the quoted `pay_amount`, both denominated
/// in the SAME pay_currency (no FX conversion, so a BTC/ETH outcome can never
/// be mistaken for a USD price). Falls back to `outcome_amount` only when the
/// outcome currency equals the pay currency; otherwise fails closed.
pub fn amount_covers(
    quoted_amount: Option<f64>,
    quoted_currency: Option<&str>,
    actually_paid: Option<f64>,
    outcome_amount: Option<f64>,
    outcome_currency: Option<&str>,
) -> bool {
    if let (Some(quoted), Some(paid)) = (quoted_amount, actually_paid) {
        return paid + 1e-9 >= quoted;
    }
    if let (Some(quoted), Some(out)) = (quoted_amount, outcome_amount) {
        if let (Some(qc), Some(oc)) = (quoted_currency, outcome_currency) {
            if qc.eq_ignore_ascii_case(oc) {
                return out + 1e-9 >= quoted;
            }
        }
    }
    false
}

/// NOWPayments IPN: HMAC-SHA512 of sorted JSON body with IPN secret; header `x-nowpayments-sig`.
pub fn verify_ipn_signature(secret: &str, body: &[u8], signature_hex: &str) -> bool {
    use hmac::{Hmac, KeyInit, Mac};
    use sha2::Sha512;
    type HmacSha512 = Hmac<Sha512>;

    // Parse JSON and re-serialize with sorted keys for stable MAC input
    let Ok(v) = serde_json::from_slice::<serde_json::Value>(body) else {
        return false;
    };
    let sorted = sort_json(&v);
    let Ok(payload) = serde_json::to_vec(&sorted) else {
        return false;
    };
    let Ok(mut mac) = HmacSha512::new_from_slice(secret.as_bytes()) else {
        return false;
    };
    mac.update(&payload);
    let expected = hex::encode(mac.finalize().into_bytes());
    use subtle::ConstantTimeEq;
    expected.len() == signature_hex.len()
        && bool::from(expected.as_bytes().ct_eq(signature_hex.as_bytes()))
}

fn sort_json(v: &serde_json::Value) -> serde_json::Value {
    match v {
        serde_json::Value::Object(map) => {
            let mut keys: Vec<_> = map.keys().cloned().collect();
            keys.sort();
            let mut out = serde_json::Map::new();
            for k in keys {
                if let Some(val) = map.get(&k) {
                    out.insert(k, sort_json(val));
                }
            }
            serde_json::Value::Object(out)
        }
        serde_json::Value::Array(arr) => {
            serde_json::Value::Array(arr.iter().map(sort_json).collect())
        }
        other => other.clone(),
    }
}
