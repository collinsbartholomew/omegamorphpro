//! Unified activation / starter / upgrade / renew order routes for both products.
//!
//! These are thin product-aware wrappers over the shared order engine
//! (`services::orders`), so pricing, provider init and order persistence are
//! identical across LiveMorph and Secondary. Only `kind` differs.

use crate::auth::middleware::require_user;
use crate::config::Config;
use crate::db::Db;
use crate::error::{AppError, AppResult};
use crate::product::ProductId;
use crate::services::orders;
use crate::services::nowpayments;
use actix_web::{get, post, web, HttpRequest, HttpResponse};
use mongodb::bson::doc;
use serde::Deserialize;
use serde_json::json;
use std::sync::Arc;

pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(starter_pack_pay)
        .service(starter_pack_pay_flutterwave)
        .service(starter_pack_pay_crypto)
        .service(starter_pack_status)
        .service(starter_pack_confirm_crypto)
        .service(activation_pay)
        .service(activation_pay_flutterwave)
        .service(activation_pay_crypto)
        .service(activation_pay_nowpayments)
        .service(activation_confirm_crypto)
        .service(activation_nowpayments_status)
        .service(upgrade_pay)
        .service(upgrade_pay_flutterwave)
        .service(upgrade_pay_crypto)
        .service(credits_purchase)
        .service(credits_purchase_flutterwave)
        .service(credits_pay_crypto)
        .service(renew);
}

fn product(req: &HttpRequest) -> ProductId {
    ProductId::from_request(req)
}

#[derive(Deserialize)]
#[allow(dead_code)]
struct PayBody {
    #[serde(default)]
    plan_id: Option<String>,
    #[serde(default)]
    plan: Option<String>,
    #[serde(default)]
    target_plan: Option<String>,
    #[serde(default)]
    method: Option<String>,
    #[serde(default)]
    email: Option<String>,
    /// Flutterwave v4 card fields (PLAINTEXT, over TLS) — REQUIRED when the
    /// provider is flutterwave. v4 has no hosted checkout, and per the
    /// official v4 card docs the merchant performs the card encryption (its
    /// backend SDKs do it server-side), so THIS backend encrypts the fields
    /// AES-256-GCM under FLUTTERWAVE_ENCRYPTION_KEY before the payment-methods
    /// call. Plaintext exists only inside the request handler: encrypted →
    /// forwarded → dropped, never stored or logged. See
    /// services::flutterwave_v4 for the full contract. Ignored by every other
    /// provider.
    #[serde(default)]
    flutterwave_card: Option<crate::services::flutterwave_v4::CardDetails>,
}

fn resolved_plan(body: &PayBody, fallback: &str) -> String {
    body.target_plan
        .as_deref()
        .or(body.plan_id.as_deref())
        .or(body.plan.as_deref())
        .unwrap_or(fallback)
        .to_string()
}

fn purchase_kind_allowed(product: ProductId, kind: &str) -> bool {
    !matches!(kind, "activation" | "starter_pack" | "upgrade" | "renew" | "credits")
        || product == ProductId::Secondary
}

async fn pay_kind(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    kind: &str,
    plan: &str,
    provider: &str,
    card: Option<&crate::services::flutterwave_v4::CardDetails>,
) -> AppResult<HttpResponse> {
    {
        let ip = crate::auth::client_ip(&req);
        if !crate::auth::check_rate_limit(&ip, "order-create", 10, 60) {
            return Err(AppError::RateLimited("too many order attempts".into(), None));
        }
    }

    // Entitlement kinds (license keys, starter tagging, plan upgrades,
    // renewals) are only provisioned for the Secondary slot — accepting money
    // for them on LiveMorph would grant credits without the purchased
    // entitlement. Refuse before any order is created.
    if !purchase_kind_allowed(product(&req), kind) {
        return Err(AppError::Forbidden(
            "this purchase kind is only available on the secondary product".into(),
        ));
    }
    if !matches!(provider, "paystack" | "nowpayments" | "flutterwave") {
        return Err(AppError::BadRequest("unsupported payment provider".into()));
    }
    if plan.is_empty()
        || plan.len() > 32
        || !plan
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    {
        return Err(AppError::BadRequest("invalid plan id".into()));
    }
    // The starter pack has exactly one server-side plan/price; never let the
    // request body pick a different plan for it.
    let plan = if kind == "starter_pack" { "starter" } else { plan };

    let auth = require_user(&req)?;
    // Starter pack is single-claim: a user who already has it must not be able
    // to buy the cheapest pack repeatedly.
    if kind == "starter_pack" {
        let users = match ProductId::from_request(&req) {
            ProductId::Secondary => db.users_secondary(),
            ProductId::LiveMorph => db.users(),
        };
        // starter_pack is a raw field (not on the typed User struct) — match it
        // in the query itself.
        let already = users
            .count_documents(doc! { "_id": &auth.user_id, "starter_pack": true })
            .await?;
        if already > 0 {
            return Err(AppError::Conflict(
                "starter pack already claimed — pick an upgrade plan".into(),
            ));
        }
    }
    let created = orders::create_plan_order(
        &db,
        &cfg,
        &req,
        &auth,
        kind,
        plan,
        provider,
        card,
    )
    .await?;
    Ok(HttpResponse::Ok().json(orders::created_order_json(&created)))
}

#[post("/starter-pack/pay")]
async fn starter_pack_pay(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "starter");
    pay_kind(db, cfg, req, "starter_pack", &plan, "paystack", body.flutterwave_card.as_ref()).await
}
#[post("/starter-pack/pay-flutterwave")]
async fn starter_pack_pay_flutterwave(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "starter");
    pay_kind(db, cfg, req, "starter_pack", &plan, "flutterwave", body.flutterwave_card.as_ref()).await
}
#[post("/starter-pack/pay-crypto")]
async fn starter_pack_pay_crypto(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "starter");
    pay_kind(db, cfg, req, "starter_pack", &plan, "nowpayments", body.flutterwave_card.as_ref()).await
}

#[get("/starter-pack/status")]
async fn starter_pack_status(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = product(&req);
    if product != ProductId::Secondary {
        return Err(AppError::Forbidden(
            "starter pack is only available on the secondary product".into(),
        ));
    }
    let coll = match product {
        ProductId::Secondary => db.payment_orders_secondary(),
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("payment_orders"),
    };
    let order = coll
        .find_one(doc! {
            "user_id": &auth.user_id,
            "kind": "starter_pack",
        })
        .with_options(
            mongodb::options::FindOneOptions::builder()
                .sort(doc! { "created_at": -1 })
                .build(),
        )
        .await?;
    let (status, credits, plan, order_id) = match order {
        Some(o) => {
            let st = o.get_str("status").unwrap_or("pending").to_string();
            let cr = o.get_f64("credits").unwrap_or(0.0);
            let pl = o.get_str("plan").unwrap_or("starter").to_string();
            let oid = o.get_str("_id").unwrap_or("").to_string();
            (st, cr, pl, oid)
        }
        None => ("none".to_string(), 0.0, "starter".to_string(), String::new()),
    };
    let status = match status.as_str() {
        "provisioned" | "paid" => "approved",
        "pending" | "provisioning" => "pending",
        "failed" | "refunded" | "cancelled" => "rejected",
        _ => "none",
    };
    Ok(HttpResponse::Ok().json(json!({
        "status": status,
        "credits": credits,
        "plan": plan,
        "order_id": order_id,
        "product": product.as_str(),
    })))
}

#[post("/starter-pack/confirm-crypto")]
async fn starter_pack_confirm_crypto(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<CryptoConfirmBody>) -> AppResult<HttpResponse> {
    confirm_crypto_impl(db, cfg, req, body).await
}

#[post("/activation/pay")]
async fn activation_pay(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "creator");
    pay_kind(db, cfg, req, "activation", &plan, "paystack", body.flutterwave_card.as_ref()).await
}
#[post("/activation/pay-flutterwave")]
async fn activation_pay_flutterwave(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "creator");
    pay_kind(db, cfg, req, "activation", &plan, "flutterwave", body.flutterwave_card.as_ref()).await
}
#[post("/activation/pay-crypto")]
async fn activation_pay_crypto(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "creator");
    pay_kind(db, cfg, req, "activation", &plan, "nowpayments", body.flutterwave_card.as_ref()).await
}
#[post("/activation/pay-nowpayments")]
async fn activation_pay_nowpayments(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "creator");
    pay_kind(db, cfg, req, "activation", &plan, "nowpayments", body.flutterwave_card.as_ref()).await
}

#[derive(Deserialize)]
#[allow(dead_code)]
struct CryptoConfirmBody {
    #[serde(default)]
    payment_id: Option<String>,
    #[serde(default)]
    tx_id: Option<String>,
    #[serde(default)]
    order_id: Option<String>,
    /// Manual-review proof: either an image path the client stored locally, or
    /// a base64 data-URL the reference web client uploads.
    #[serde(default)]
    proof_path: Option<String>,
    #[serde(default)]
    proof_image: Option<String>,
}

#[post("/activation/confirm-crypto")]
async fn activation_confirm_crypto(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<CryptoConfirmBody>) -> AppResult<HttpResponse> {
    confirm_crypto_impl(db, cfg, req, body).await
}

/// Verify a crypto payment against NOWPayments and surface its state so the
/// client can finish provisioning (webhook is the primary path; this is a poll
/// fallback for the desktop client).
async fn confirm_crypto_impl(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Json<CryptoConfirmBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = product(&req);
    if product != ProductId::Secondary {
        return Err(AppError::Forbidden(
            "this purchase kind is only available on the secondary product".into(),
        ));
    }
    // Poll fallback for the IPN webhook — rate-limit per IP like the other
    // provider-status endpoints so it can't be used to flood NOWPayments.
    let ip = crate::auth::client_ip(&req);
    if !crate::auth::check_rate_limit(&ip, "confirm-crypto", 10, 60) {
        return Err(AppError::RateLimited(
            "too many confirm attempts — try again in 60 seconds".into(), None));
    }
    let payment_id = body
        .payment_id
        .as_deref()
        .or(body.tx_id.as_deref())
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| AppError::BadRequest("payment_id required".into()))?;

    let coll = match product {
        ProductId::Secondary => db.payment_orders_secondary(),
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("payment_orders"),
    };
    let order = coll
        .find_one(doc! {
            "user_id": &auth.user_id,
            "provider_ref": payment_id,
        })
        .await?;
    let Some(order) = order else {
        return Err(AppError::NotFound("order".into()));
    };
    let provider_ref = order.get_str("provider_ref").unwrap_or("").to_string();
    let inv = nowpayments::get_payment_status(&cfg, &provider_ref).await?;
    let status = inv.payment_status.clone();

    // Persist manual-review proof artifacts on the order (path or base64 image).
    let mut set = mongodb::bson::doc! { "crypto_status": &status };
    if let Some(path) = body.proof_path.as_deref().filter(|s| !s.trim().is_empty()) {
        let p = path.trim();
        // Cap the stored proof path (string field on a shared order doc).
        if p.chars().count() <= 512 {
            set.insert("proof_path", p);
        }
    }
    if let Some(img) = body
        .proof_image
        .as_deref()
        .filter(|s| !s.trim().is_empty())
    {
        let img = img.trim();
        // Cap the stored proof image (base64 chars ≈ 750 KB image) so a single
        // order doc can't absorb an unbounded blob.
        if img.len() <= 1_000_000 {
            set.insert("proof_image", img);
        }
    }
    if nowpayments::is_paid(&status) {
        // Amount gate (same rule as verify/IPN/status-poll): compare
        // actually_paid vs the quoted pay_amount in the SAME pay currency
        // before flipping to paid — an underpaid invoice must not provision.
        let covers = nowpayments::amount_covers(
            order.get("pay_amount").and_then(|v| v.as_f64()),
            order.get_str("pay_currency").ok(),
            inv.actually_paid,
            inv.outcome_amount,
            inv.outcome_currency.as_deref(),
        );
        if covers {
            // Only pending/creating may transition to paid — never reopen a
            // provisioned/failed order.
            coll.update_one(
                doc! { "_id": order.get_str("_id").unwrap_or(""), "status": { "$in": ["pending", "creating"] } },
                doc! { "$set": {
                    "status": "paid",
                    "crypto_status": &status,
                } },
            )
            .await?;
        }
    } else if nowpayments::is_terminal_failure(&status) {
        // Status guard: a later poll must not flip an already-provisioned
        // order to failed.
        // Match the cash route: only pending/creating may fail. Including
        // "paid" let a slow terminal response move a settled order
        // backward to failed, dropping it out of the sweeper recovery set
        // and stranding paid credits as unrecoverable.
        coll.update_one(
            doc! { "_id": order.get_str("_id").unwrap_or(""), "status": { "$in": ["pending", "creating"] } },
            doc! { "$set": {
                "status": "failed",
                "crypto_status": &status,
            } },
        )
        .await?;
    } else {
        coll.update_one(doc! { "_id": order.get_str("_id").unwrap_or("") }, doc! { "$set": set })
            .await?;
    }

    // Report the POST-transition order state, not the stale pre-update read.
    let order_status = coll
        .find_one(doc! { "_id": order.get_str("_id").unwrap_or("") })
        .await?
        .and_then(|o| o.get_str("status").ok().map(str::to_string))
        .unwrap_or_else(|| "pending".to_string());

    Ok(HttpResponse::Ok().json(json!({
        "ok": true,
        "payment_id": provider_ref,
        "status": status,
        "order_status": order_status,
        "product": product.as_str(),
    })))
}

#[get("/activation/nowpayments-status/{payment_id}")]
async fn activation_nowpayments_status(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    path: web::Path<String>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let ip = crate::auth::client_ip(&req);
    if !crate::auth::check_rate_limit(&ip, "nowpayments-status", 20, 60) {
        return Err(AppError::RateLimited(
            "too many status polls — try again in 60 seconds".into(), None));
    }
    let payment_id = path.into_inner();
    // Ownership: the payment_id must belong to one of the caller's own orders,
    // otherwise any user could poll another user's payment details upstream.
    let product = ProductId::from_request(&req);
    let owned = match product {
        ProductId::Secondary => {
            db.payment_orders_secondary()
                .find_one(doc! { "provider_ref": &payment_id, "user_id": &auth.user_id })
                .await?
        }
        ProductId::LiveMorph => {
            db.db
                .collection::<mongodb::bson::Document>("payment_orders")
                .find_one(doc! { "provider_ref": &payment_id, "user_id": &auth.user_id })
                .await?
        }
    };
    if owned.is_none() {
        return Err(AppError::NotFound("payment".into()));
    }
    let inv = nowpayments::get_payment_status(&cfg, &payment_id).await?;
    Ok(HttpResponse::Ok().json(json!({
        "payment_id": payment_id,
        "status": inv.payment_status,
        "pay_amount": inv.pay_amount,
        "pay_currency": inv.pay_currency,
    })))
}

#[post("/upgrade/pay")]
async fn upgrade_pay(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "creator");
    pay_kind(db, cfg, req, "upgrade", &plan, "paystack", body.flutterwave_card.as_ref()).await
}
#[post("/upgrade/pay-flutterwave")]
async fn upgrade_pay_flutterwave(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "creator");
    pay_kind(db, cfg, req, "upgrade", &plan, "flutterwave", body.flutterwave_card.as_ref()).await
}
#[post("/upgrade/pay-crypto")]
async fn upgrade_pay_crypto(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "creator");
    pay_kind(db, cfg, req, "upgrade", &plan, "nowpayments", body.flutterwave_card.as_ref()).await
}

#[post("/renew")]
async fn renew(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "starter");
    pay_kind(db, cfg, req, "renew", &plan, "paystack", body.flutterwave_card.as_ref()).await
}

#[post("/credits/purchase")]
async fn credits_purchase(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "starter");
    let method = body.method.clone().unwrap_or_else(|| "paystack".into());
    pay_kind(db, cfg, req, "credits", &plan, &method, body.flutterwave_card.as_ref()).await
}
#[post("/credits/purchase-flutterwave")]
async fn credits_purchase_flutterwave(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "starter");
    pay_kind(db, cfg, req, "credits", &plan, "flutterwave", body.flutterwave_card.as_ref()).await
}
#[post("/credits/pay-crypto")]
async fn credits_pay_crypto(db: web::Data<Db>, cfg: web::Data<Arc<Config>>, req: HttpRequest, body: web::Json<PayBody>) -> AppResult<HttpResponse> {
    let plan = resolved_plan(&body, "starter");
    pay_kind(db, cfg, req, "credits", &plan, "nowpayments", body.flutterwave_card.as_ref()).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_purchase_kinds_are_secondary_only() {
        for kind in ["activation", "starter_pack", "upgrade", "renew", "credits"] {
            assert!(!purchase_kind_allowed(ProductId::LiveMorph, kind));
            assert!(purchase_kind_allowed(ProductId::Secondary, kind));
        }
        assert!(purchase_kind_allowed(ProductId::LiveMorph, "token_pack"));
        assert!(purchase_kind_allowed(ProductId::Secondary, "token_pack"));
    }
}