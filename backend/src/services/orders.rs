//! Unified plan-order engine.
//!
//! One implementation for every product × kind × provider:
//!   product   : livemorph | secondary  (from headers)
//!   kind      : credits | plan | activation | starter_pack | upgrade | renew
//!   provider  : paystack | nowpayments | flutterwave
//!
//! Pricing comes from the single plan catalog (`services/plans`). Orders are
//! written with proper `bson::DateTime` timestamps so the shared webhook path
//! (`find_order_any_db`) can decode them for either product.

use crate::auth::AuthUser;
use crate::config::Config;
use crate::db::{new_id, Db};
use crate::error::{AppError, AppResult};
use crate::models::PaymentOrder;
use crate::product::ProductId;
use crate::services::flutterwave_v4::{self, CardDetails};
use crate::services::paystack;
use crate::services::{nowpayments, plans};
use actix_web::HttpRequest;
use mongodb::bson::doc;
use chrono::Utc;
use serde_json::json;
use std::sync::{Arc, LazyLock, Mutex};

static PLAN_ORDER_PROVIDER_INIT_HOOK: LazyLock<
    Mutex<Option<Arc<dyn Fn(&str, &str, &str) -> Option<AppResult<()>> + Send + Sync>>>,
> = LazyLock::new(|| Mutex::new(None));

/// Test-only seam for exact route lifecycle regressions. Production installs no
/// hook; real provider requests are unchanged.
pub fn set_plan_order_provider_init_hook(
    hook: Option<Arc<dyn Fn(&str, &str, &str) -> Option<AppResult<()>> + Send + Sync>>,
) {
    *PLAN_ORDER_PROVIDER_INIT_HOOK.lock().expect("order provider hook") = hook;
}

fn plan_order_provider_init(kind: &str, plan: &str, provider: &str) -> Option<AppResult<()>> {
    let hook = PLAN_ORDER_PROVIDER_INIT_HOOK
        .lock()
        .expect("order provider hook")
        .clone();
    hook.and_then(|hook| hook(kind, plan, provider))
}

#[derive(Debug, Clone)]
pub struct CreatedOrder {
    pub order: PaymentOrder,
    pub authorization_url: Option<String>,
    pub pay_address: Option<String>,
    pub pay_amount: Option<f64>,
    pub pay_currency: Option<String>,
    pub network: Option<String>,
    pub crypto_status: Option<String>,
    pub reference: Option<String>,
    pub dev_mode: bool,
}

/// Resolve (usd, credits) for a kind + plan id.
pub fn resolve_pricing(kind: &str, plan: &str) -> Option<(f64, f64)> {
    match kind {
        "starter_pack" => Some(plans::STARTER_PACK),
        "credits" | "plan" => plans::credit_plan(plan).map(|p| (p.dollars, p.credits)),
        "activation" | "renew" => {
            plans::activation_plan(plan).map(|p| (p.dollars, p.credits))
        }
        // Upgrades are priced from the user's current plan (resolved later).
        "upgrade" => plans::activation_plan(plan).map(|p| (p.dollars, p.credits)),
        _ => None,
    }
}

pub fn normalize_provider(p: &str) -> String {
    match p.to_ascii_lowercase().as_str() {
        "crypto" | "usdt" | "nowpayments" => "nowpayments".into(),
        "flutterwave" | "fw" => "flutterwave".into(),
        other => other.to_string(),
    }
}

fn orders_coll(db: &Db, product: ProductId) -> mongodb::Collection<PaymentOrder> {
    match product {
        ProductId::Secondary => db.payment_orders_secondary_typed(),
        ProductId::LiveMorph => db.db.collection::<PaymentOrder>("payment_orders"),
    }
}

/// Create a plan order. The `req` provides product identity via headers.
/// `card` carries the PLAINTEXT Flutterwave v4 card fields posted over TLS
/// (required when provider == "flutterwave"); this backend encrypts them
/// server-side under the merchant encryption key — see
/// services::flutterwave_v4 for the contract. The plaintext is encrypted,
/// forwarded, and dropped here: never stored on the order, never logged.
pub async fn create_plan_order(
    db: &Db,
    cfg: &Arc<Config>,
    req: &HttpRequest,
    auth: &AuthUser,
    kind: &str,
    plan: &str,
    provider: &str,
    card: Option<&CardDetails>,
) -> AppResult<CreatedOrder> {
    let product = ProductId::from_request(req);
    let provider = normalize_provider(provider);

    let user = match product {
        ProductId::Secondary => db
            .users_secondary()
            .find_one(mongodb::bson::doc! { "_id": &auth.user_id })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?,
        ProductId::LiveMorph => db
            .users()
            .find_one(mongodb::bson::doc! { "_id": &auth.user_id })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?,
    };

    let source_plan = if kind == "upgrade" {
        let current = user.plan.as_deref().unwrap_or("starter").to_string();
        if current.eq_ignore_ascii_case(plan) {
            return Err(AppError::BadRequest(
                "you are already on the requested plan".into(),
            ));
        }
        Some(current)
    } else {
        None
    };
    let (dollars, credits) = if kind == "upgrade" {
        // Discounted upgrade price from the user's current plan (reference).
        plans::upgrade_pricing(source_plan.as_deref().unwrap_or("starter"), plan).unwrap_or_else(|| {
            plans::activation_plan(plan)
                .map(|p| (p.dollars, p.credits))
                .unwrap_or((0.0, 0.0))
        })
    } else {
        resolve_pricing(kind, plan)
            .ok_or_else(|| AppError::BadRequest("unknown plan for this purchase type".into()))?
    };
    // Never create a zero-priced / zero-credit order (e.g. an unknown upgrade
    // target that fell through to the (0,0) fallback) — a $0 "paid" order is
    // a foot-gun for the settlement path.
    if !(dollars.is_finite() && dollars > 0.0) || !(credits.is_finite() && credits > 0.0) {
        return Err(AppError::BadRequest(
            "unknown plan for this purchase type".into(),
        ));
    }

    let order_id = new_id();
    // Charge in USD only: Paystack/Flutterwave/NOWPayments settle in whatever
    // the merchant account settles in, so no manual USD-to-NGN conversion is
    // needed. The configured NGN rate is intentionally not used here.
    let currency = "USD".to_string();
    let amount_subunit = (dollars * 100.0).round() as i64;

    let mut order = PaymentOrder {
        id: order_id.clone(),
        user_id: auth.user_id.clone(),
        product: product.as_str().into(),
        package_key: plan.to_string(),
        credits,
        amount_usd: dollars,
        amount_subunit,
        currency: currency.clone(),
        provider: provider.clone(),
        status: "creating".into(),
        provider_ref: Some(order_id.clone()),
        provider_access_code: None,
        authorization_url: None,
        pay_address: None,
        pay_amount: None,
        pay_currency: None,
        network: None,
        crypto_status: None,
        kind: Some(kind.to_string()),
        plan: Some(plan.to_string()),
        source_plan,
        access_key_hash: None,
        access_key_plain: None,
        device_id: None,
        created_at: bson::DateTime::from_chrono(Utc::now()),
        paid_at: None,
        claimed_at: None,
        provisioned_at: None,
        credit_applied: None,
        dev_mode: None,
    };
    let mut dev_mode = false;

    // Persist BEFORE provider init: a crash between a successful provider charge
    // and this insert would strand a real charge with no order row (webhook 404s,
    // credits never provision). "creating" flips to "pending" after init, or
    // "failed" on error.
    orders_coll(db, product).insert_one(&order).await?;

    let init_outcome: AppResult<()> = if let Some(outcome) =
        plan_order_provider_init(kind, &plan, provider.as_str())
    {
        outcome
    } else {
        async {
        match provider.as_str() {
            "paystack" => {
                if cfg.paystack_secret_key.is_none() {
                    return Err(AppError::BadRequest(
                        "paystack payments are not configured on this host".into(),
                    ));
                }
                let init_result = paystack::initialize_transaction(
                    cfg,
                    &paystack::InitRequest {
                        email: &user.email,
                        amount_subunit,
                        currency: &currency,
                        reference: &order_id,
                        order_id: &order_id,
                        package_key: kind,
                        platform: product.as_str(),
                    },
                )
                .await;
                match init_result {
                    Ok(init) => {
                        order.provider_ref = Some(init.reference.clone());
                        order.authorization_url = Some(init.authorization_url.clone());
                        order.provider_access_code = Some(init.access_code.clone());
                    }
                    Err(e) if !cfg.is_production() => {
                        // Dev fallback: write a pending order so the full flow is testable
                        // without a live merchant. Never reaches production.
                        tracing::warn!(error = %e, "paystack init failed — dev_mode order");
                        order.provider_ref = Some(order_id.clone());
                        dev_mode = true;
                    }
                    Err(e) => return Err(e),
                }
            }
            "nowpayments" => {
                if cfg
                    .nowpayments_api_key
                    .as_ref()
                    .map(|s| s.is_empty())
                    .unwrap_or(true)
                {
                    return Err(AppError::BadRequest(
                        "crypto payments are not configured on this host".into(),
                    ));
                }
                let pay_cur = cfg.nowpayments_default_pay_currency.clone();
                let invoice = nowpayments::create_invoice(
                    cfg,
                    dollars,
                    &order_id,
                    &format!(
                        "{} {} {} (${})",
                        product.as_str(),
                        kind,
                        plan,
                        (dollars * 100.0).round() as i64 / 100
                    ),
                    &pay_cur,
                )
                .await?;
                order.provider_ref = Some(invoice.payment_id.clone());
                order.pay_address = invoice.pay_address.clone();
                order.pay_amount = invoice.pay_amount;
                order.pay_currency = invoice.pay_currency.clone().or(Some(pay_cur));
                order.network = invoice.network.clone();
                order.crypto_status = Some(invoice.payment_status.clone());
                order.currency = "USD".into();
                order.amount_subunit = (dollars * 100.0).round() as i64;
            }
            "flutterwave" => {
                if !flutterwave_v4::is_configured(cfg) {
                    return Err(AppError::BadRequest(
                        "flutterwave payments are not configured on this host".into(),
                    ));
                }
                // v4 has NO hosted checkout, and per the official v4 card docs
                // the MERCHANT performs the card encryption (its backend SDKs
                // do it server-side). Clients post the plaintext fields over
                // TLS; this backend encrypts them AES-256-GCM under
                // FLUTTERWAVE_ENCRYPTION_KEY and turns the ciphertext into
                // customer → payment-method → charge. The plaintext exists
                // only inside this block: encrypted, forwarded, dropped.
                let card = card.ok_or_else(|| {
                    AppError::BadRequest(
                        "flutterwave payments require card details".into(),
                    )
                })?;
                if !card.is_well_formed() {
                    return Err(AppError::BadRequest(
                        "malformed flutterwave card details".into(),
                    ));
                }
                let token = flutterwave_v4::access_token(cfg).await?;
                // Create-or-reuse the customer from the authenticated user's email.
                let customer_id =
                    flutterwave_v4::get_or_create_customer(cfg, &token, &user.email).await?;
                // Server-side AES-256-GCM encryption of the card fields.
                let encrypted = flutterwave_v4::encrypt_card_details(cfg, card)?;
                // Tokenize the encrypted card into a reusable payment method (pmd_...).
                let payment_method_id =
                    flutterwave_v4::create_payment_method(cfg, &token, &encrypted).await?;
                // The charge reference must be unique and match
                // ^[a-zA-Z0-9-]{6,42}$; the order id (a UUID) satisfies both.
                // v4 charges are decimal (MAJOR units), so convert from subunits.
                let charge = flutterwave_v4::create_charge(
                    cfg,
                    &token,
                    &order_id,
                    amount_subunit as f64 / 100.0,
                    &currency,
                    &customer_id,
                    &payment_method_id,
                )
                .await?;
                // The chg_ id is the order's new verify key: verify/sweeper/
                // webhook all re-fetch THIS charge upstream before provisioning.
                order.provider_ref = Some(flutterwave_v4::charge_id(&charge)?.to_string());
                // 3DS-style next_action redirects surface as the authorization
                // URL; pin/OTP challenges have no URL and leave the order
                // pending until the charge settles upstream.
                order.authorization_url = flutterwave_v4::charge_redirect_url(&charge);
            }
            other => {
                return Err(AppError::BadRequest(format!(
                    "unsupported provider: {other}"
                )))
            }
        }
        Ok(())
        }
        .await
    };

    match init_outcome {
        Ok(()) => {
            // Init succeeded — flip creating → pending with the provider fields.
            // Persist dev_mode so the webhook can skip the upstream re-verify
            // for dev-only rows (never possible in production).
            order.dev_mode = if dev_mode { Some(true) } else { None };
            orders_coll(db, product)
                .update_one(
                    doc! { "_id": &order.id, "status": "creating" },
                    doc! { "$set": {
                        "status": "pending",
                        "provider_ref": &order.provider_ref,
                        "provider_access_code": &order.provider_access_code,
                        "authorization_url": &order.authorization_url,
                        "pay_address": &order.pay_address,
                        "pay_amount": order.pay_amount,
                        "pay_currency": &order.pay_currency,
                        "network": &order.network,
                        "crypto_status": &order.crypto_status,
                        "currency": &order.currency,
                        "amount_subunit": order.amount_subunit,
                        "dev_mode": order.dev_mode,
                    }},
                )
                .await?;
            crate::services::payment_notify::notify(
                db,
                cfg,
                product,
                &order.id,
                crate::services::payment_notify::EV_PENDING,
                Some(&user.email),
                &user.id,
            )
            .await;
        }
        Err(e) => {
            // Init failed before any charge — mark the row failed so it never
            // looks payable, then surface the error.
            let _ = orders_coll(db, product)
                .update_one(
                    doc! { "_id": &order.id, "status": "creating" },
                    doc! { "$set": { "status": "failed", "end_reason": "provider_init_failed" } },
                )
                .await;
            crate::services::payment_notify::notify(
                db,
                cfg,
                product,
                &order.id,
                crate::services::payment_notify::EV_FAILED,
                Some(&user.email),
                &user.id,
            )
            .await;
            return Err(e);
        }
    }

    let created = CreatedOrder {
        authorization_url: order.authorization_url.clone(),
        pay_address: order.pay_address.clone(),
        pay_amount: order.pay_amount,
        pay_currency: order.pay_currency.clone(),
        network: order.network.clone(),
        crypto_status: order.crypto_status.clone(),
        reference: order.provider_ref.clone(),
        dev_mode,
        order,
    };
    Ok(created)
}

pub fn created_order_json(c: &CreatedOrder) -> serde_json::Value {
    json!({
        "ok": true,
        "order_id": c.order.id,
        "kind": c.order.kind,
        "plan": c.order.plan,
        "credits": c.order.credits,
        "amount_usd": c.order.amount_usd,
        "amount_subunit": c.order.amount_subunit,
        "currency": c.order.currency,
        "provider": c.order.provider,
        "status": c.order.status,
        "product": c.order.product,
        "dev_mode": c.dev_mode,
        "authorization_url": c.authorization_url,
        "reference": c.reference,
        "pay_address": c.pay_address,
        "pay_amount": c.pay_amount,
        "pay_currency": c.pay_currency,
        "network": c.network,
        "crypto_status": c.crypto_status,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pricing_resolves_kind_and_plan() {
        assert_eq!(resolve_pricing("starter_pack", "x"), Some((10.0, 500.0)));
        assert_eq!(resolve_pricing("activation", "creator"), Some((75.0, 500.0)));
        assert_eq!(resolve_pricing("credits", "elite"), Some((550.0, 50_000.0)));
        assert_eq!(resolve_pricing("unknown_kind", "starter"), None);
    }

    #[test]
    fn provider_normalization_maps_aliases() {
        assert_eq!(normalize_provider("paystack"), "paystack");
        assert_eq!(normalize_provider("crypto"), "nowpayments");
        assert_eq!(normalize_provider("usdt"), "nowpayments");
        assert_eq!(normalize_provider("flutterwave"), "flutterwave");
        assert_eq!(normalize_provider("fw"), "flutterwave");
    }
}