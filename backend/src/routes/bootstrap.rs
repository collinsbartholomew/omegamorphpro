//! Platform bootstrap — one route family, product-id dispatch.
//!
//! Path (unified /api/v1 namespace):
//!   GET /api/v1/bootstrap
//!
//! Identity: X-Frontend-Id / X-Client-Product / ?product= / path heuristic
//!   → ProductId::LiveMorph  → bootstrap_for_livemorph()
//!   → ProductId::Secondary → bootstrap_for_secondary()

use crate::config::Config;
use crate::product::ProductId;
use actix_web::{web, HttpRequest, HttpResponse};
use serde_json::{json, Value};
use std::sync::Arc;

pub fn configure(cfg: &mut web::ServiceConfig) {
	// Mounted under /api/v1 → GET /api/v1/bootstrap
	cfg.route("/bootstrap", web::get().to(bootstrap_handler));
}

/// Single entry — branches to product-specific builders by frontend id.
async fn bootstrap_handler(cfg: web::Data<Arc<Config>>, req: HttpRequest) -> HttpResponse {
	let product = ProductId::from_request(&req);
	let body = match product {
		ProductId::LiveMorph => bootstrap_for_livemorph(&cfg),
		ProductId::Secondary => bootstrap_for_secondary(&cfg),
	};
	HttpResponse::Ok()
		.insert_header(("Cache-Control", "no-store"))
		.json(body)
}

// ── shared building blocks ─────────────────────────────────────────────

fn public_base(cfg: &Config) -> String {
	cfg.public_base_url.trim_end_matches('/').to_string()
}

fn ws_origin(http_base: &str) -> String {
	if http_base.starts_with("https://") {
		http_base.replacen("https://", "wss://", 1)
	} else if http_base.starts_with("http://") {
		http_base.replacen("http://", "ws://", 1)
	} else {
		format!("ws://{}", http_base.trim_start_matches('/'))
	}
}

fn shared_endpoints(cfg: &Config) -> Value {
	let base = public_base(cfg);
	let wso = ws_origin(&base);
	json!({
		"api_base": base,
		"health": format!("{}/api/v1/health", base),
		"bootstrap": format!("{}/api/v1/bootstrap", base),
		"balance_ws": format!("{}/api/v1/ws", wso),
		"realtime_ws": format!("{}/api/v1/realtime", wso),
		"ice_servers": format!("{}/api/v1/webrtc/ice-servers", base),
		"packages": format!("{}/api/v1/payments/packages", base),
		"paystack_callback": format!("{}/api/v1/payments/callback/paystack", base),
		"support_tickets": format!("{}/api/v1/support/tickets", base),
		"version_check": format!("{}/api/v1/update/check", base),
		"auth_refresh": format!("{}/api/v1/auth/refresh", base),
	})
}

fn shared_meta(cfg: &Config, product: ProductId) -> Value {
	json!({
		"ok": true,
		"product": product.as_str(),
		"server_time": chrono::Utc::now().to_rfc3339(),
		"version": env!("CARGO_PKG_VERSION"),
		// Expose only a boolean — the raw RUST_ENV string leaks the deploy mode.
		"production": cfg.is_production(),
		"config_revision": crate::config::config_revision(),
	})
}

fn shared_credits(cfg: &Config) -> Value {
	json!({
		"credits_per_second": cfg.credits_per_second,
		"min_credits_to_start": cfg.min_credits_to_start,
		"signup_bonus": cfg.signup_bonus_credits,
		"hd_multiplier": cfg.hd_credit_multiplier,
	})
}

fn shared_payments(cfg: &Config) -> Value {
	json!({
		"paystack": cfg.paystack_secret_key.as_ref().map(|s| !s.is_empty()).unwrap_or(false),
		"paystack_public_key": cfg.paystack_public_key,
		"nowpayments": cfg.nowpayments_api_key.as_ref().map(|s| !s.is_empty()).unwrap_or(false),
		// v4 is the only Flutterwave rail: availability is the OAuth client
		// credentials. v4 has no client-facing public key.
		"flutterwave": crate::services::flutterwave_v4::is_configured(cfg),
		"currency": cfg.paystack_currency,
		"usd_ngn_rate": cfg.usd_ngn_rate,
	})
}

fn shared_decart(cfg: &Config) -> Value {
	json!({
		"default_model": cfg.decart_default_model,
		"allowed_models": cfg.decart_allowed_models,
		"proxy_only": true,
	})
}

fn shared_ui(_cfg: &Config) -> Value {
	json!({
		"min_app_version": crate::runtime_env::app_latest_version(),
		"force_update": crate::runtime_env::app_force_update(),
		// Same source as /settings/dashboard-maintenance so bootstrap clients
		// actually see maintenance mode.
		"maintenance": crate::runtime_env::app_maintenance(),
		"support_email": crate::runtime_env::support_email(),
	})
}

// ── product-specific functions (same route, different payload) ─────────

/// LiveMorph desktop: catalog, packs, OTP/Google, OBS/recording flags.
fn bootstrap_for_livemorph(cfg: &Config) -> Value {
	let mut body = shared_meta(cfg, ProductId::LiveMorph);
	let obj = body.as_object_mut().expect("shared_meta returns object");
	obj.insert("endpoints".into(), {
		let mut ep = shared_endpoints(cfg);
		let base = public_base(cfg);
		if let Some(m) = ep.as_object_mut() {
			m.insert("catalog".into(), json!(format!("{}/api/v1/catalog", base)));
			m.insert(
				"packages".into(),
				json!(format!("{}/api/v1/payments/packages", base)),
			);
			m.insert(
				"otp_request".into(),
				json!(format!("{}/api/v1/auth/otp/request", base)),
			);
			m.insert(
				"google_oauth_start".into(),
				json!(format!("{}/api/v1/auth/oauth/google/start", base)),
			);
			m.insert(
				"stream".into(),
				json!(format!("{}/api/v1/stream/status", base)),
			);
			m.insert(
				"recording".into(),
				json!(format!("{}/api/v1/recordings/directory", base)),
			);
		}
		ep
	});
	obj.insert("credits".into(), shared_credits(cfg));
	obj.insert("payments".into(), shared_payments(cfg));
	obj.insert("decart".into(), shared_decart(cfg));
	obj.insert("ui".into(), shared_ui(cfg));
	obj.insert(
		"features".into(),
		json!({
			"google_oauth": cfg.google_client_id.as_ref().map(|s| !s.is_empty()).unwrap_or(false),
			"otp_auth": true,
			"password_auth": true,
			"catalog": true,
			"license_keys": false,
			"obs_mjpeg": true,
			"recording": true,
			"referrals": false,
			"crypto_payments": cfg.nowpayments_api_key.as_ref().map(|s| !s.is_empty()).unwrap_or(false),
			"workshop": true,
			"buy_credits_packs": true,
		}),
	);
	body
}

/// Secondary desktop: keys, plans, streaming session, referral flags.
fn bootstrap_for_secondary(cfg: &Config) -> Value {
	let mut body = shared_meta(cfg, ProductId::Secondary);
	let obj = body.as_object_mut().expect("shared_meta returns object");
	obj.insert("endpoints".into(), {
		let mut ep = shared_endpoints(cfg);
		let base = public_base(cfg);
		if let Some(m) = ep.as_object_mut() {
			m.insert("plans".into(), json!(format!("{}/api/v1/settings/plans", base)));
			m.insert(
				"keys_validate".into(),
				json!(format!("{}/api/v1/keys/validate", base)),
			);
			m.insert("keys_lookup".into(), json!(format!("{}/api/v1/keys/lookup", base)));
			m.insert(
				"credits".into(),
				json!(format!("{}/api/v1/credits/balance", base)),
			);
			m.insert(
				"streaming_start".into(),
				json!(format!("{}/api/v1/streaming/session-start", base)),
			);
			m.insert(
				"streaming_end".into(),
				json!(format!("{}/api/v1/streaming/end", base)),
			);
			m.insert(
				"background_presets".into(),
				json!(format!("{}/api/v1/streaming/background-presets", base)),
			);
			m.insert(
				"auth_signup".into(),
				json!(format!("{}/api/v1/auth/register", base)),
			);
			m.insert(
				"auth_login".into(),
				json!(format!("{}/api/v1/auth/login", base)),
			);
			m.insert(
				"password_reset_request".into(),
				json!(format!("{}/api/v1/auth/password-reset-request", base)),
			);
			m.insert(
				"feature_flags".into(),
				json!(format!("{}/api/v1/public/feature-flags", base)),
			);
			m.insert(
				"starter_pack_status".into(),
				json!(format!("{}/api/v1/starter-pack/status", base)),
			);
			m.insert(
				"downloads_list".into(),
				json!(format!("{}/api/v1/downloads/list", base)),
			);
			m.insert(
				"engine_key".into(),
				json!(format!("{}/api/v1/settings/engine-key", base)),
			);
			m.insert(
				"payment_gateway".into(),
				json!(format!("{}/api/v1/settings/payment-gateway", base)),
			);
			m.insert(
				"crypto_settings".into(),
				json!(format!("{}/api/v1/settings/crypto", base)),
			);
			m.insert(
				"streaming_availability".into(),
				json!(format!("{}/api/v1/settings/streaming-availability", base)),
			);
		}
		ep
	});
	obj.insert("credits".into(), shared_credits(cfg));
	obj.insert("payments".into(), shared_payments(cfg));
	obj.insert("decart".into(), shared_decart(cfg));
	obj.insert("ui".into(), shared_ui(cfg));
	obj.insert(
		"features".into(),
		json!({
			"google_oauth": false,
			"otp_auth": false,
			"password_auth": true,
			"catalog": false,
			"license_keys": true,
			"obs_mjpeg": true,
			"recording": false,
			"referrals": true,
			"crypto_payments": cfg.nowpayments_api_key.as_ref().map(|s| !s.is_empty()).unwrap_or(false),
			"access_gate": true,
			"starter_activation": true,
		}),
	);
	body
}

#[cfg(test)]
mod tests {
	// Product dispatch is pure — covered by integration smoke with X-Frontend-Id.
}
