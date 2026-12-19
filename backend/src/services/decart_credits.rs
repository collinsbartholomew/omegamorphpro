//! Upstream Decart account credit balance.
//!
//! Decart exposes GET https://api.decart.ai/v1/credits (server-authoritative
//! balance) but no pricing/burn-rate endpoint. The burn rate is therefore
//! configured locally from Decart's published pricing, and this helper is used
//! only to monitor the upstream account balance for reconciliation.

use crate::config::Config;
use crate::error::{AppError, AppResult};

#[derive(Debug, serde::Serialize, serde::Deserialize)]
pub struct KeyQuota {
    pub limit: Option<i64>,
    pub used: Option<i64>,
    pub remaining: Option<i64>,
    pub resets_at: Option<String>,
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
pub struct DecartCredits {
    pub credits: i64,
    pub key_quota: Option<KeyQuota>,
}

pub async fn get_credits(cfg: &Config) -> AppResult<DecartCredits> {
    let url = format!("{}/credits", cfg.decart_api_base_url());
    let resp = crate::services::http_client::shared()
        .get(url)
        .header("x-api-key", &cfg.decart_api_key)
        .send()
        .await
        .map_err(|e| AppError::Internal(format!("decart credits request failed: {e}")))?;
    if !resp.status().is_success() {
        return Err(AppError::Internal(format!(
            "decart credits returned HTTP {}",
            resp.status()
        )));
    }
    resp.json::<DecartCredits>()
        .await
        .map_err(|e| AppError::Internal(format!("decart credits parse failed: {e}")))
}
