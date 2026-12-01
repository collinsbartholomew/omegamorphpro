//! Payment + token packs.
//!
//! User buys a pack → Paystack charges their card → money lands in YOUR Paystack
//! account → we verify → provision platform credits on the user ledger.
//! Decart usage later debits those credits until zero (session forced off).

use crate::auth::middleware::require_user;
use crate::config::Config;
use crate::db::{new_id, Db};
use crate::error::{AppError, AppResult};
use crate::models::{PaymentOrder, TokenPackage};
use crate::product::ProductId;
use crate::services::nowpayments;
use crate::services::paystack::{initialize_transaction, verify_transaction};
use crate::services::tokens::provision_order_in;
use actix_web::{get, post, web, HttpRequest, HttpResponse};
use chrono::Utc;
use mongodb::bson::doc;
use serde::Deserialize;
use serde_json::json;
use std::sync::Arc;
use uuid::Uuid;

/// Authenticated payment APIs (JWT required).
pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(list_packages)
        .service(create_order)
        .service(verify_order)
        .service(order_status)
        .service(cancel_order)
        .service(refund_order);
}

/// Provider webhooks — must be public (no JWT). Signature-checked where configured.
/// Unified paths under `/api/v1/payments/...` for both products (same merchant).
pub fn configure_webhooks(cfg: &mut web::ServiceConfig) {
    cfg.service(webhook_paystack)
        .service(webhook_nowpayments)
        .service(paystack_browser_callback);
}

#[post("/payments/webhook/paystack")]
async fn webhook_paystack(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Bytes,
) -> AppResult<HttpResponse> {
    webhook_paystack_impl(db, cfg, req, body).await
}

#[post("/payments/webhook/nowpayments")]
async fn webhook_nowpayments(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Bytes,
) -> AppResult<HttpResponse> {
    webhook_nowpayments_impl(db, cfg, req, body).await
}

#[get("/payments/callback/paystack")]
async fn paystack_browser_callback(
    db: web::Data<Db>,
    req: HttpRequest,
    query: web::Query<std::collections::HashMap<String, String>>,
) -> HttpResponse {
    // Unauthenticated GET that runs a cross-DB Mongo lookup on the
    // attacker-controlled `reference` — rate-limit per IP before that work.
    {
        let ip = crate::auth::client_ip(&req);
        if !crate::auth::check_rate_limit(&ip, "paystack-callback", 120, 60) {
            return HttpResponse::TooManyRequests().finish();
        }
    }
    paystack_browser_callback_impl(db, query).await
}

#[get("/payments/packages")]
async fn list_packages(
    cfg: web::Data<std::sync::Arc<crate::config::Config>>,
    req: HttpRequest,
) -> HttpResponse {
    let product = ProductId::from_request(&req);
    let mut providers = vec!["paystack"];
    if cfg
        .nowpayments_api_key
        .as_ref()
        .map(|s| !s.is_empty())
        .unwrap_or(false)
    {
        providers.push("nowpayments");
    }
    if cfg
        .flutterwave_secret_key
        .as_ref()
        .map(|s| !s.is_empty())
        .unwrap_or(false)
    {
        providers.push("flutterwave");
    }
    if cfg.allow_manual_payments {
        providers.push("manual");
    }
    // Secondary UI also expects plan-style packs; same Paystack rail.
    let packages = TokenPackage::catalog();
    HttpResponse::Ok().json(serde_json::json!({
        "packages": packages,
        "providers": providers,
        "currency": cfg.paystack_currency,
        "product": product.as_str(),
    }))
}

#[derive(Deserialize)]
struct CreateOrderBody {
    package_key: String,
    /// paystack | manual | nowpayments | crypto (crypto aliases to nowpayments)
    #[serde(default = "default_provider")]
    provider: String,
    /// Intentionally ignored — product always comes from X-Frontend-Id headers,
    /// never the body (a body override let a LM token create secondary orders).
    #[serde(default)]
    #[allow(dead_code)]
    product: Option<String>,
    /// Force currency; default from config (NGN for Paystack, USD for crypto)
    currency: Option<String>,
    /// Crypto pay currency override (e.g. usdttrc20, usdterc20)
    pay_currency: Option<String>,
    /// Device fingerprint for abuse detection
    #[serde(default)]
    device_id: Option<String>,
}

fn default_provider() -> String {
    "paystack".into()
}

fn normalize_provider(p: &str) -> String {
    match p.to_ascii_lowercase().as_str() {
        "crypto" | "usdt" | "nowpayments" => "nowpayments".into(),
        other => other.to_string(),
    }
}

#[post("/payments/orders")]
async fn create_order(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Json<CreateOrderBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    // Rate-limit order creation: each call can trigger a provider init
    // (Paystack/Flutterwave/NOWPayments invoice), so cap it to protect the
    // merchant API quota and stop order-row spam.
    {
        let ip = crate::auth::client_ip(&req);
        // Key by user_id+IP so one authenticated user cannot exhaust the
        // merchant provider quota, while the IP bucket still bounds anonymous
        // floods that reach this handler.
        let key = format!("{}:{}", auth.user_id, ip);
        if !crate::auth::check_rate_limit(&key, "order-create", 10, 60)
            || !crate::auth::check_rate_limit(&ip, "order-create-ip", 20, 60)
        {
            return Err(AppError::RateLimited("too many order creations".into(), None));
        }
    }
    let pack = TokenPackage::by_key(&body.package_key)
        .ok_or_else(|| AppError::BadRequest("unknown package".into()))?;

    let provider = normalize_provider(&body.provider);
    if provider == "nowpayments"
        && cfg
            .nowpayments_api_key
            .as_ref()
            .map(|s| s.is_empty())
            .unwrap_or(true)
    {
        return Err(AppError::BadRequest(
            "crypto payments are not configured on this host".into(),
        ));
    }

    // Reject unknown providers BEFORE any order row is inserted: an arbitrary
    // provider string would otherwise create an unverifiable pending order.
    if !matches!(
        provider.as_str(),
        "paystack" | "nowpayments" | "flutterwave" | "manual"
    ) {
        return Err(AppError::BadRequest("unsupported payment provider".into()));
    }

    let currency = body.currency.clone().unwrap_or_else(|| {
        if provider == "nowpayments" {
            "USD".into()
        } else {
            cfg.paystack_currency.clone()
        }
    });
    // Whitelist: only NGN (kobo) and USD (cents) are priced. Anything else would
    // be charged in the user-supplied currency at USD/NGN minor-unit values.
    if !currency.eq_ignore_ascii_case("NGN") && !currency.eq_ignore_ascii_case("USD") {
        return Err(AppError::BadRequest(
            "unsupported currency; use NGN or USD".into(),
        ));
    }
    let currency = currency.to_ascii_uppercase();

    let amount_subunit = if currency == "NGN" {
        pack.price_ngn_kobo
    } else {
        (pack.price_usd * 100.0).round() as i64
    };

    let order_id = new_id();
    // Product comes from the request headers ONLY — never from the body
    // (a body override let a LM token create orders in the secondary collection).
    let product = ProductId::from_request(&req);
    let ref_prefix = match product {
        ProductId::Secondary => "p2",
        ProductId::LiveMorph => "lm",
    };
    let reference = format!("{}_{}", ref_prefix, Uuid::new_v4().simple());

    let mut order = PaymentOrder {
        id: order_id.clone(),
        user_id: auth.user_id.clone(),
        product: product.as_str().into(),
        package_key: pack.key.clone(),
        credits: pack.credits,
        amount_usd: pack.price_usd,
        amount_subunit,
        currency: currency.clone(),
        provider: provider.clone(),
        status: "pending".into(),
        provider_ref: Some(reference.clone()),
        provider_access_code: None,
        authorization_url: None,
        pay_address: None,
        pay_amount: None,
        pay_currency: None,
        network: None,
        crypto_status: None,
        kind: None,
        plan: None,
        source_plan: None,
        access_key_hash: None,
        access_key_plain: None,
        device_id: body.device_id.clone(),
        created_at: bson::DateTime::from_chrono(Utc::now()),
        paid_at: None,
        claimed_at: None,
        provisioned_at: None,
        credit_applied: None,
        dev_mode: None,
    };

    if provider == "manual" && !cfg.allow_manual_payments {
        return Err(AppError::Forbidden(
            "manual payments disabled (development only)".into(),
        ));
    }

    // Persist BEFORE calling the provider: if the process dies between provider
    // init and insert, the user is charged at the provider with no order row
    // (the IPN then 404s and credits never provision). The row starts as
    // "creating" and is flipped to "pending" only after init succeeds.
    order.status = "creating".into();
    match product {
        ProductId::Secondary => db.payment_orders_secondary_typed().insert_one(&order).await?,
        ProductId::LiveMorph => db
            .db
            .collection::<PaymentOrder>("payment_orders")
            .insert_one(&order)
            .await?,
    };

    let init_result: AppResult<()> = async {
    if provider == "paystack" {
        let user = match product {
            ProductId::Secondary => db
                .users_secondary()
                .find_one(doc! { "_id": &auth.user_id })
                .await?
                .ok_or_else(|| AppError::NotFound("user".into()))?,
            ProductId::LiveMorph => db
                .users()
                .find_one(doc! { "_id": &auth.user_id })
                .await?
                .ok_or_else(|| AppError::NotFound("user".into()))?,
        };

        let init = initialize_transaction(
            &cfg,
            &crate::services::paystack::InitRequest {
                email: &user.email,
                amount_subunit,
                currency: &currency,
                reference: &reference,
                order_id: &order_id,
                package_key: &pack.key,
                platform: product.as_str(),
            },
        )
        .await?;

        order.authorization_url = Some(init.authorization_url.clone());
        order.provider_access_code = Some(init.access_code.clone());
        order.provider_ref = Some(init.reference.clone());
    } else if provider == "nowpayments" {
        let pay_cur = body
            .pay_currency
            .clone()
            .unwrap_or_else(|| cfg.nowpayments_default_pay_currency.clone());
        let invoice = nowpayments::create_invoice(
            &cfg,
            pack.price_usd,
            &order_id,
            &format!("LiveMorph {} pack", pack.name),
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
        order.amount_subunit = (pack.price_usd * 100.0).round() as i64;
    } else if provider == "flutterwave" {
        let user = match product {
            ProductId::Secondary => db
                .users_secondary()
                .find_one(doc! { "_id": &auth.user_id })
                .await?
                .ok_or_else(|| AppError::NotFound("user".into()))?,
            ProductId::LiveMorph => db
                .users()
                .find_one(doc! { "_id": &auth.user_id })
                .await?
                .ok_or_else(|| AppError::NotFound("user".into()))?,
        };
        let redirect_url = cfg
            .paystack_callback_url
            .clone()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| {
                format!(
                    "{}/api/v1/payments/callback/paystack",
                    cfg.public_base_url.trim_end_matches('/')
                )
            });
        let init = crate::services::flutterwave::initialize_payment(
            &cfg,
            &crate::services::flutterwave::InitRequest {
                email: &user.email,
                amount_subunit,
                currency: &currency,
                tx_ref: &order_id,
                order_id: &order_id,
                package_key: &pack.key,
                platform: product.as_str(),
                redirect_url: &redirect_url,
            },
        )
        .await?;
        order.provider_ref = init.tx_ref.clone().or(Some(order_id.clone()));
        order.authorization_url = init.link.clone();
    }
    Ok(())
    }
    .await;
    if let Err(e) = init_result {
        // Init failed after the row exists — mark it failed so it is never
        // provisioned and webhooks find it (instead of an orphan charge).
        let _ = match product {
            ProductId::Secondary => {
                db.payment_orders_secondary()
                    .update_one(
                        doc! { "_id": &order.id, "status": "creating" },
                        doc! { "$set": { "status": "failed" } },
                    )
                    .await
            }
            ProductId::LiveMorph => {
                db.db
                    .collection::<mongodb::bson::Document>("payment_orders")
                    .update_one(
                        doc! { "_id": &order.id, "status": "creating" },
                        doc! { "$set": { "status": "failed" } },
                    )
                    .await
            }
        };
        return Err(e);
    }

    // Init succeeded — flip creating → pending with the provider refs.
    order.status = "pending".into();
    let mut set_doc = mongodb::bson::to_document(&order)
        .map_err(|e| AppError::Internal(format!("order serialize: {e}")))?;
    set_doc.remove("_id");
    match product {
        ProductId::Secondary => {
            db.payment_orders_secondary_typed()
                .update_one(
                    doc! { "_id": &order.id, "status": "creating" },
                    doc! { "$set": set_doc },
                )
                .await?;
        }
        ProductId::LiveMorph => {
            db.db
                .collection::<PaymentOrder>("payment_orders")
                .update_one(
                    doc! { "_id": &order.id, "status": "creating" },
                    doc! { "$set": set_doc },
                )
                .await?;
        }
    };

    Ok(HttpResponse::Created().json(json!({
        "order_id": order.id,
        "package_key": order.package_key,
        "credits": order.credits,
        "amount_usd": order.amount_usd,
        "amount_subunit": order.amount_subunit,
        "currency": order.currency,
        "provider": order.provider,
        "status": order.status,
        "authorization_url": order.authorization_url,
        "reference": order.provider_ref,
        "pay_address": order.pay_address,
        "pay_amount": order.pay_amount,
        "pay_currency": order.pay_currency,
        "network": order.network,
        "crypto_status": order.crypto_status,
    })))
}

#[derive(Deserialize)]
pub struct VerifyBody {
    pub order_id: String,
    /// Optional — if omitted we use order.provider_ref
    pub reference: Option<String>,
}

pub async fn verify_order_impl(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: VerifyBody,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let request_product = ProductId::from_request(&req);

    // Rate-limit verify/status/cancel polls per IP — the client polls every
    // 5s, so a generous cap still stops flooding and provider-cost DoS.
    {
        let ip = crate::auth::client_ip(&req);
        if !crate::auth::check_rate_limit(&ip, "order-verify", 30, 60) {
            return Err(AppError::RateLimited("too many verify attempts".into(), None));
        }
    }

    // A user id can legitimately exist in both product DBs. Resolve ONLY in
    // the request's storage namespace; a primary-first cross-DB hit could
    // otherwise verify/provision the sibling product's colliding order.
    let mut order_and_is_secondary = find_order_for_product(
        &db,
        request_product,
        doc! { "_id": &body.order_id, "user_id": &auth.user_id },
    )
    .await?;
    // Provider-reference fallback is scoped to the same product store.
    if order_and_is_secondary.is_none() {
        if let Some(ref ref_str) = body.reference {
            order_and_is_secondary = find_order_for_product(
                &db,
                request_product,
                doc! { "provider_ref": ref_str, "user_id": &auth.user_id },
            )
            .await?;
        }
    }
    let (mut order, is_secondary) = order_and_is_secondary
        .ok_or_else(|| AppError::NotFound("order".into()))?;
    let storage_product = if is_secondary {
        ProductId::Secondary
    } else {
        ProductId::LiveMorph
    };
    // Keep the storage/request invariant explicit before any provider call,
    // exposure, status write, or provisioning action.
    if storage_product != request_product {
        return Err(AppError::NotFound("order".into()));
    }

    if order.status == "provisioned" {
        // A finalized order can still be missing its post-finalize entitlement
        // writes. Drive the real recovery path before responding; it also
        // regenerates the order-derived activation secret for this owner.
        let user = provision_order_in(&db, &cfg, &mut order, storage_product).await?;
        return Ok(HttpResponse::Ok().json(json!({
            "order_id": order.id,
            "status": order.status,
            "credits": order.credits,
            "access_key": order.access_key_plain,
            "plan": order.plan,
            "balance": user.public_view(),
        })));
    }

    match order.provider.as_str() {
        "paystack" => {
            // Verify ONLY the order's own server-stored provider_ref. A
            // client-supplied reference must never select the upstream
            // transaction — otherwise one paid transaction could provision
            // unlimited orders (the order lookup above is already scoped to
            // the authenticated user, and provider_ref is unique per DB).
            let reference = order
                .provider_ref
                .clone()
                .ok_or_else(|| AppError::BadRequest("missing reference".into()))?;
            let data = verify_transaction(&cfg, &reference).await?;
            tracing::debug!(reference = %data.reference, "paystack verify succeeded");
            if data.amount != order.amount_subunit {
                return Err(AppError::BadRequest("amount mismatch".into()));
            }
            if !data.currency.eq_ignore_ascii_case(&order.currency) {
                return Err(AppError::BadRequest("currency mismatch".into()));
            }
            order.status = "paid".into();
            order.paid_at = Some(bson::DateTime::from_chrono(Utc::now()));
            // Guarded write: only flip to "paid" if still pending. The billing
            // settle flow claims paid→provisioning atomically; an unguarded write
            // here would clobber the claim and allow a double-provision race.
            if is_secondary {
                db.payment_orders_secondary()
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                        doc! { "$set": { "status": "paid", "paid_at": order.paid_at } },
                    )
                    .await?;
            } else {
                db.db
                    .collection::<PaymentOrder>("payment_orders")
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                        doc! { "$set": { "status": "paid", "paid_at": order.paid_at } },
                    )
                    .await?;
            }
        }
        "nowpayments" | "crypto" => {
            // Same binding rule as Paystack: verify only the order's own
            // server-stored provider_ref (the NOWPayments payment_id).
            let payment_id = order
                .provider_ref
                .clone()
                .ok_or_else(|| AppError::BadRequest("missing crypto payment_id".into()))?;
            let inv = nowpayments::get_payment_status(&cfg, &payment_id).await?;
            if inv.payment_id != payment_id {
                return Err(AppError::BadRequest("payment id mismatch".into()));
            }
            order.crypto_status = Some(inv.payment_status.clone());
            if nowpayments::is_terminal_failure(&inv.payment_status) {
                // Only un-settled orders may fail: a concurrent settlement
                // (provisioning/provisioned) must never be clobbered to failed.
                let failed_filter = doc! {
                    "_id": &order.id,
                    "status": { "$in": ["pending", "creating"] },
                };
                let failed = if is_secondary {
                    db.payment_orders_secondary()
                        .update_one(
                            failed_filter,
                            doc! { "$set": {
                                "status": "failed",
                                "crypto_status": &inv.payment_status,
                            }},
                        )
                        .await?
                } else {
                    db.db
                        .collection::<PaymentOrder>("payment_orders")
                        .update_one(
                            failed_filter,
                            doc! { "$set": {
                                "status": "failed",
                                "crypto_status": &inv.payment_status,
                            }},
                        )
                        .await?
                };
                if failed.matched_count > 0 {
                    order.status = "failed".into();
                }
                return Err(AppError::BadRequest(format!(
                    "crypto payment {}",
                    inv.payment_status
                )));
            }
            if !nowpayments::is_paid(&inv.payment_status) {
                let in_flight = nowpayments::is_in_flight(&inv.payment_status);
                if is_secondary {
                    db.payment_orders_secondary()
                        .update_one(
                            doc! { "_id": &order.id },
                            doc! { "$set": { "crypto_status": &inv.payment_status } },
                        )
                        .await?;
                } else {
                    db.db
                        .collection::<PaymentOrder>("payment_orders")
                        .update_one(
                            doc! { "_id": &order.id },
                            doc! { "$set": { "crypto_status": &inv.payment_status } },
                        )
                        .await?;
                }
                return Ok(HttpResponse::Ok().json(json!({
                    "order_id": order.id,
                    "status": order.status,
                    "crypto_status": inv.payment_status,
                    "pay_address": order.pay_address,
                    "pay_amount": order.pay_amount,
                    "pay_currency": order.pay_currency,
                    "in_flight": in_flight,
                })));
            }
            // Amount gate on the client-driven crypto verify path. Compare the
            // actually-paid amount against the quoted pay_amount in the SAME
            // pay_currency. outcome_amount is denominated in outcome_currency
            // (e.g. BTC), which is NOT the USD price and must never be compared
            // to amount_subunit/100 directly.
            let covers = nowpayments::amount_covers(
                order.pay_amount,
                order.pay_currency.as_deref(),
                inv.actually_paid,
                inv.outcome_amount,
                inv.outcome_currency.as_deref(),
            );
            if !covers {
                tracing::warn!(order = %order.id, "crypto paid but amount does not cover quote — not provisioning");
                return Ok(HttpResponse::Ok().json(json!({
                    "order_id": order.id,
                    "status": order.status,
                    "crypto_status": inv.payment_status,
                    "pay_address": order.pay_address,
                    "pay_amount": order.pay_amount,
                    "pay_currency": order.pay_currency,
                    "in_flight": nowpayments::is_in_flight(&inv.payment_status),
                })));
            }
            order.status = "paid".into();
            order.paid_at = Some(bson::DateTime::from_chrono(Utc::now()));
            if is_secondary {
                db.payment_orders_secondary()
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                        doc! { "$set": {
                            "status": "paid",
                            "paid_at": order.paid_at,
                            "crypto_status": &inv.payment_status,
                        }},
                    )
                    .await?;
            } else {
                db.db
                    .collection::<PaymentOrder>("payment_orders")
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                        doc! { "$set": {
                            "status": "paid",
                            "paid_at": order.paid_at,
                            "crypto_status": &inv.payment_status,
                        }},
                    )
                    .await?;
            }
        }
        "flutterwave" => {
            let tx_ref = order
                .provider_ref
                .clone()
                .ok_or_else(|| AppError::BadRequest("missing tx_ref".into()))?;
            let data = crate::services::flutterwave::verify_transaction(&cfg, &tx_ref).await?;
            tracing::debug!(tx_ref = %tx_ref, "flutterwave verify succeeded");
            if !crate::services::flutterwave::amount_matches(order.amount_subunit, data.amount) {
                return Err(AppError::BadRequest("amount mismatch".into()));
            }
            match &data.currency {
                Some(cur) if cur.eq_ignore_ascii_case(&order.currency) => {}
                _ => return Err(AppError::BadRequest("currency mismatch".into())),
            }
            order.status = "paid".into();
            order.paid_at = Some(bson::DateTime::from_chrono(Utc::now()));
            // Guarded write: only flip to "paid" if still pending. The billing
            // settle flow claims paid→provisioning atomically; an unguarded write
            // here would clobber the claim and allow a double-provision race.
            if is_secondary {
                db.payment_orders_secondary()
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                        doc! { "$set": { "status": "paid", "paid_at": order.paid_at } },
                    )
                    .await?;
            } else {
                db.db
                    .collection::<PaymentOrder>("payment_orders")
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                        doc! { "$set": { "status": "paid", "paid_at": order.paid_at } },
                    )
                    .await?;
            }
        }
        "manual" => {
            if !cfg.allow_manual_payments {
                return Err(AppError::Forbidden("manual payments disabled".into()));
            }
            order.status = "paid".into();
            order.paid_at = Some(bson::DateTime::from_chrono(Utc::now()));
            // Guarded write: only flip to "paid" if still pending. The billing
            // settle flow claims paid→provisioning atomically; an unguarded write
            // here would clobber the claim and allow a double-provision race.
            if is_secondary {
                db.payment_orders_secondary()
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                        doc! { "$set": { "status": "paid", "paid_at": order.paid_at } },
                    )
                    .await?;
            } else {
                db.db
                    .collection::<PaymentOrder>("payment_orders")
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                        doc! { "$set": { "status": "paid", "paid_at": order.paid_at } },
                    )
                    .await?;
            }
        }
        other => {
            return Err(AppError::BadRequest(format!(
                "unsupported provider: {other}"
            )))
        }
    }

    let user = provision_order_in(&db, &cfg, &mut order, storage_product).await?;

    Ok(HttpResponse::Ok().json(json!({
        "order_id": order.id,
        "status": order.status,
        "credits": order.credits,
        "access_key": order.access_key_plain,
        "plan": order.plan,
        "balance": user.public_view(),
    })))
}

#[post("/payments/orders/verify")]
async fn verify_order(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Json<VerifyBody>,
) -> AppResult<HttpResponse> {
    verify_order_impl(db, cfg, req, body.into_inner()).await
}

/// Select the user store from the authoritative order lookup location, never
/// from the order's legacy `product` field. Exposed as a pure collection-choice
/// helper so provider-free regression tests can verify the selected namespace.
pub fn users_for_order_location(
    primary: &mongodb::Database,
    secondary: &mongodb::Database,
    is_secondary: bool,
) -> mongodb::Collection<crate::models::User> {
    if is_secondary {
        secondary.collection("users")
    } else {
        primary.collection("users")
    }
}

#[get("/payments/orders/{id}")]
async fn order_status(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    path: web::Path<String>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let request_product = ProductId::from_request(&req);

    // Rate-limit status polls: a pending crypto order triggers an upstream
    // provider status call on every poll, so cap to protect the merchant quota.
    {
        let ip = crate::auth::client_ip(&req);
        let key = format!("{}:{}", auth.user_id, ip);
        if !crate::auth::check_rate_limit(&key, "order-status", 20, 60)
            || !crate::auth::check_rate_limit(&ip, "order-status-ip", 40, 60)
        {
            return Err(AppError::RateLimited("too many status polls".into(), None));
        }
    }

    // Resolve by id/reference ONLY in the request product's store. Legacy
    // order.product values remain informational; database location is the
    // authority and shared user/order ids cannot select the sibling product.
    let order_and_is_secondary = match find_order_for_product(
        &db,
        request_product,
        doc! { "_id": path.as_str(), "user_id": &auth.user_id },
    )
    .await?
    {
        Some(found) => Some(found),
        None => find_order_for_product(
            &db,
            request_product,
            doc! { "provider_ref": path.as_str(), "user_id": &auth.user_id },
        )
        .await?,
    };
    let (mut order, is_secondary) = order_and_is_secondary
        .ok_or_else(|| AppError::NotFound("order".into()))?;
    let storage_product = if is_secondary {
        ProductId::Secondary
    } else {
        ProductId::LiveMorph
    };
    if storage_product != request_product {
        return Err(AppError::NotFound("order".into()));
    }

    // Live-refresh crypto status while pending
    if order.status == "pending" && (order.provider == "nowpayments" || order.provider == "crypto")
    {
        if let Some(ref pid) = order.provider_ref {
            if let Ok(inv) = nowpayments::get_payment_status(&cfg, pid).await {
                order.crypto_status = Some(inv.payment_status.clone());
                if nowpayments::is_paid(&inv.payment_status) {
                    // Amount gate on the crypto poll path, same rule as the
                    // verify path: compare in the SAME pay currency (never
                    // outcome coin units against the USD price).
                    let covers = nowpayments::amount_covers(
                        order.pay_amount,
                        order.pay_currency.as_deref(),
                        inv.actually_paid,
                        inv.outcome_amount,
                        inv.outcome_currency.as_deref(),
                    );
                    if !covers {
                        tracing::warn!(order = %order.id, "crypto paid but amount does not cover quote — not provisioning");
                        return Ok(HttpResponse::Ok().json(json!({
                            "order_id": order.id,
                            "status": order.status,
                            "crypto_status": inv.payment_status,
                            "in_flight": true,
                        })));
                    }
                    order.status = "paid".into();
                    order.paid_at = Some(bson::DateTime::from_chrono(Utc::now()));
                    // Guarded write: only flip pending→paid; never clobber a
                    // settled claim (same double-provision class as verify).
                    if is_secondary {
                        let _ = db.payment_orders_secondary()
                            .update_one(
                                doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                                doc! { "$set": {
                                    "status": "paid",
                                    "paid_at": order.paid_at,
                                    "crypto_status": &inv.payment_status,
                                }},
                            )
                            .await;
                    } else {
                        let _ = db.db
                            .collection::<PaymentOrder>("payment_orders")
                            .update_one(
                                doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } },
                                doc! { "$set": {
                                    "status": "paid",
                                    "paid_at": order.paid_at,
                                    "crypto_status": &inv.payment_status,
                                }},
                            )
                            .await;
                    }
                    // Auto-provision when poll sees finished
                    if let Ok(user) =
                        provision_order_in(&db, &cfg, &mut order, storage_product).await
                    {
                        return Ok(HttpResponse::Ok().json(json!({
                            "order_id": order.id,
                            "status": order.status,
                            "credits": order.credits,
                            "crypto_status": order.crypto_status,
                            "pay_address": order.pay_address,
                            "pay_amount": order.pay_amount,
                            "pay_currency": order.pay_currency,
                            "network": order.network,
                            "balance": user.public_view(),
                            "provisioned": true,
                        })));
                    }
                } else if is_secondary {
                    let _ = db.payment_orders_secondary()
                        .update_one(
                            doc! { "_id": &order.id },
                            doc! { "$set": { "crypto_status": &inv.payment_status } },
                        )
                        .await;
                } else {
                    let _ = db.db
                        .collection::<PaymentOrder>("payment_orders")
                        .update_one(
                            doc! { "_id": &order.id },
                            doc! { "$set": { "crypto_status": &inv.payment_status } },
                        )
                        .await;
                }
            }
        }
    }

    // A provisioned status can still precede entitlement writes on standalone
    // MongoDB. GET status is a legitimate recovery fast path for every
    // Secondary entitlement kind, not just activation.
    if order.status == "provisioned" {
        let user = provision_order_in(&db, &cfg, &mut order, storage_product).await?;
        return Ok(HttpResponse::Ok().json(json!({
            "order_id": order.id,
            "status": order.status,
            "provider": order.provider,
            "credits": order.credits,
            "crypto_status": order.crypto_status,
            "pay_address": order.pay_address,
            "pay_amount": order.pay_amount,
            "pay_currency": order.pay_currency,
            "network": order.network,
            "authorization_url": order.authorization_url,
            "reference": order.provider_ref,
            "access_key": order.access_key_plain,
            "plan": order.plan,
            "balance": user.public_view(),
            "provisioned": true,
        })));
    }

    // If the order is already provisioned, include balance so the client can
    // refresh credits without a separate /credits/balance call. The collection
    // that produced the order is authoritative: legacy rows may carry a stale
    // or missing `product` value and must not redirect the balance read.
    let (balance, provisioned) = if order.status == "provisioned" {
        let users_coll = users_for_order_location(&db.db, &db.db_secondary, is_secondary);
        match users_coll.find_one(doc! { "_id": &auth.user_id }).await? {
            Some(user) => (Some(user.public_view()), true),
            None => (None, true),
        }
    } else {
        (None, false)
    };

    Ok(HttpResponse::Ok().json(json!({
        "order_id": order.id,
        "status": order.status,
        "provider": order.provider,
        "credits": order.credits,
        "crypto_status": order.crypto_status,
        "pay_address": order.pay_address,
        "pay_amount": order.pay_amount,
        "pay_currency": order.pay_currency,
        "network": order.network,
        "authorization_url": order.authorization_url,
        "reference": order.provider_ref,
        "balance": balance,
        "provisioned": provisioned,
    })))
}

/// Browser return URL after Paystack Hosted Checkout (user browser only — not a webhook).
/// Query: ?reference=... or ?trxref=...
async fn paystack_browser_callback_impl(
    db: web::Data<Db>,
    query: web::Query<std::collections::HashMap<String, String>>,
) -> HttpResponse {
    let reference = query
        .get("reference")
        .or_else(|| query.get("trxref"))
        .cloned()
        .unwrap_or_default();
    // Product detection: prefer the order's stored `product` (robust for plan
    // orders whose bare-UUID reference carries no prefix), falling back to the
    // `p2_`/`lm_` reference prefix for token-pack orders.
    let mut product_opt: Option<ProductId> = None;
    let mut order_id_opt: Option<String> = None;
    if !reference.is_empty() {
        if let Ok(Some((order, is_secondary))) =
            find_order_any_db(&db, doc! { "provider_ref": &reference }).await
        {
            order_id_opt = Some(order.id.clone());
            product_opt = if is_secondary {
                Some(ProductId::Secondary)
            } else {
                ProductId::parse(&order.product).or(Some(ProductId::LiveMorph))
            };
        }
    }
    let (scheme, brand_name) = match product_opt {
        Some(ProductId::Secondary) => (ProductId::Secondary.as_str(), "Secondary"),
        _ if reference.starts_with("p2_") => (ProductId::Secondary.as_str(), "Secondary"),
        _ => (ProductId::LiveMorph.as_str(), "LiveMorph"),
    };
    let deep = if reference.is_empty() {
        format!("{scheme}://payments/return")
    } else {
        // Echo the order id alongside the reference: the desktop client reads
        // `order_id` and verifies the payment immediately on return instead of
        // waiting for the checkout banner's poll.
        let mut out = String::new();
        for b in reference.bytes() {
            match b {
                b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                    out.push(b as char)
                }
                _ => out.push_str(&format!("%{b:02X}")),
            }
        }
        match &order_id_opt {
            Some(oid) => format!("{scheme}://payments/return?reference={out}&order_id={oid}"),
            None => format!("{scheme}://payments/return?reference={out}"),
        }
    };
    let ref_esc = reference
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;");
    let deep_esc = deep.replace('&', "&amp;").replace('"', "&quot;");
    let deep_js = format!("{deep:?}");
    let ref_block = if reference.is_empty() {
        String::new()
    } else {
        format!("<p>Reference: <code>{ref_esc}</code></p>")
    };
    let html = format!(
        r#"<!DOCTYPE html>
<html lang="en"><head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>{brand_name} — Payment</title>
<style>
body{{margin:0;font-family:system-ui,-apple-system,sans-serif;background:#0b0b0f;color:#eee;
display:flex;min-height:100vh;align-items:center;justify-content:center}}
.card{{max-width:420px;padding:28px;border-radius:14px;border:1px solid #333;background:#14141a}}
h1{{font-size:1.25rem;margin:0 0 8px}}
p{{color:#aaa;line-height:1.5;font-size:.95rem}}
a{{color:#8b5cf6}}
code{{font-size:.8rem;word-break:break-all;color:#ccc}}
</style></head><body><div class="card">
<h1>Payment complete</h1>
<p>You can return to <strong>{brand_name}</strong>. Credits appear after the app confirms the payment (usually a few seconds).</p>
<p><a href="{deep_esc}">Open {brand_name}</a></p>
{ref_block}
<script>try{{location.href={deep_js};}}catch(e){{}}</script>
</div></body></html>"#
    );
    HttpResponse::Ok()
        .content_type("text/html; charset=utf-8")
        .insert_header(("Cache-Control", "no-store"))
        .body(html)
}

/// Paystack webhook. Signature required when secret is configured.
/// Product-aware: searches the LiveMorph and Secondary order collections so
/// both products provision credits from the same Paystack merchant account.
async fn webhook_paystack_impl(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Bytes,
) -> AppResult<HttpResponse> {
    // Per-IP rate limit: unauthenticated endpoint (signature-checked below, but
    // the HMAC still costs CPU and the handler does Mongo reads), so cap
    // anonymous floods before they reach the signature/Mongo work.
    {
        let ip = crate::auth::client_ip(&req);
        if !crate::auth::check_rate_limit(&ip, "webhook-paystack", 120, 60) {
            return Err(AppError::RateLimited("too many webhook calls".into(), None));
        }
    }

    // Verify HMAC SHA512 of raw body using secret (Paystack standard)
    let secret = cfg
        .paystack_webhook_secret
        .as_ref()
        .filter(|s| !s.is_empty())
        .or_else(|| {
            cfg.paystack_secret_key
                .as_ref()
                .filter(|s| !s.is_empty())
        });
    if let Some(secret) = secret {
        let sig = req
            .headers()
            .get("x-paystack-signature")
            .and_then(|v| v.to_str().ok())
            .unwrap_or("");
        if !crate::services::paystack::verify_webhook_signature(secret, &body, sig) {
            return Err(AppError::Forbidden("invalid paystack signature".into()));
        }
    } else {
        // Fail closed: unsigned webhooks never accepted (even in development)
        return Err(AppError::Internal("webhook secret not configured".into()));
    }

    let body: serde_json::Value = serde_json::from_slice(&body)
        .map_err(|_| AppError::BadRequest("invalid json body".into()))?;

    let event = body.get("event").and_then(|v| v.as_str()).unwrap_or("");
    if event != "charge.success" {
        return Ok(HttpResponse::Ok().json(json!({ "ok": true, "ignored": true })));
    }
    let data = body.get("data").cloned().unwrap_or(json!({}));
    let reference = data
        .get("reference")
        .and_then(|v| v.as_str())
        .ok_or_else(|| AppError::BadRequest("no reference".into()))?;

    // Find the order FIRST so a dev_mode row can skip the upstream re-verify
    // (its fake reference has no real upstream transaction). The HMAC above
    // already authenticated the sender, so for dev rows the order row is
    // authoritative on amount/currency.
    let Some((mut order, is_secondary)) =
        find_order_any_db(&db, doc! { "provider_ref": reference }).await?
    else {
        return Err(AppError::NotFound("order".into()));
    };

    if order.status == "provisioned" {
        let storage = if is_secondary { ProductId::Secondary } else { ProductId::LiveMorph };
        provision_order_in(&db, &cfg, &mut order, storage).await?;
        return Ok(HttpResponse::Ok().json(json!({ "ok": true, "already": true, "recovered": true })));
    }

    // Re-verify with Paystack and enforce amount + currency against the order —
    // a charge.success for the wrong amount must never provision full credits.
    // Skipped only for dev_mode rows outside production (no upstream txn exists).
    let dev_row = order.dev_mode.unwrap_or(false) && !cfg.is_production();
    if !dev_row {
        let verified = verify_transaction(&cfg, reference).await.map_err(|e| {
            tracing::error!(error = %e, "paystack webhook re-verify failed");
            e
        })?;
        if verified.status != "success" {
            return Err(AppError::BadRequest("payment not successful upstream".into()));
        }
        // Amount/currency must match the order exactly (amount is in subunits).
        // Currency compare is case-insensitive so a lowercase PAYSTACK_CURRENCY
        // config cannot silently 400 every webhook while the verify path passes.
        if verified.amount != order.amount_subunit
            || !verified.currency.eq_ignore_ascii_case(&order.currency)
        {
            tracing::error!(
                order = %order.id, reference = %reference,
                expected = order.amount_subunit, got = verified.amount,
                expected_cur = %order.currency, got_cur = %verified.currency,
                "paystack webhook amount/currency mismatch"
            );
            return Err(AppError::BadRequest(
                "webhook amount/currency does not match order".into(),
            ));
        }
    } else {
        tracing::warn!(order = %order.id, "dev_mode order — skipping upstream re-verify (non-production)");
    }

    // CAS: only transition from pending/paid → paid, prevents duplicate provisioning
    let claim_filter = doc! { "_id": &order.id, "status": { "$in": ["pending", "paid", "creating", "cancelled"] } };
    let claim_set = doc! {
        "$set": {
            "status": "paid",
            "paid_at": bson::DateTime::from_chrono(Utc::now()),
        },
    };
    let claimed = if is_secondary {
        db.payment_orders_secondary()
            .update_one(claim_filter, claim_set)
            .await?
    } else {
        db.db
            .collection::<PaymentOrder>("payment_orders")
            .update_one(claim_filter, claim_set)
            .await?
    };
    if claimed.matched_count == 0 {
        // Recover stuck paid/provisioning rows on retries instead of acking
        // blindly — the settle claim is stale-reclaimable and exactly-once.
        if let Some((mut latest, sec)) = find_order_any_db(&db, doc! { "_id": &order.id }).await? {
            if latest.status == "provisioned" {
                let storage = if sec { ProductId::Secondary } else { ProductId::LiveMorph };
                provision_order_in(&db, &cfg, &mut latest, storage).await?;
                return Ok(HttpResponse::Ok().json(json!({ "ok": true, "already": true, "recovered": true })));
            }
            if latest.status == "paid" || latest.status == "provisioning" {
                let storage = if sec { ProductId::Secondary } else { ProductId::LiveMorph };
                provision_order_in(&db, &cfg, &mut latest, storage).await?;
                return Ok(HttpResponse::Ok().json(json!({ "ok": true, "recovered": true })));
            }
        }
        return Ok(HttpResponse::Ok().json(json!({ "ok": true, "already": true })));
    }

    // Sync the in-memory order to the claimed state so the provisioning step
    // (which requires status == "paid") succeeds on the first webhook delivery.
    order.status = "paid".into();
    order.paid_at = Some(bson::DateTime::from_chrono(Utc::now()));

    let storage = if is_secondary { ProductId::Secondary } else { ProductId::LiveMorph };
    let _user = provision_order_in(&db, &cfg, &mut order, storage).await?;
    Ok(HttpResponse::Ok().json(json!({ "ok": true, "provisioned": true })))
}

/// Locate an order in one authoritative product store. The order's legacy
/// `product` field is deliberately not queried: storage location determines
/// the namespace and stale/missing fields must not redirect account access.
async fn find_order_for_product(
    db: &Db,
    product: ProductId,
    filter: mongodb::bson::Document,
) -> AppResult<Option<(PaymentOrder, bool)>> {
    match product {
        ProductId::LiveMorph => Ok(db
            .db
            .collection::<PaymentOrder>("payment_orders")
            .find_one(filter)
            .await?
            .map(|order| (order, false))),
        ProductId::Secondary => {
            let Some(document) = db.payment_orders_secondary().find_one(filter).await? else {
                return Ok(None);
            };
            let order: PaymentOrder =
                mongodb::bson::from_bson(mongodb::bson::Bson::Document(document))
                    .map_err(|e| AppError::Internal(format!("secondary order decode: {e}")))?;
            Ok(Some((order, true)))
        }
    }
}

/// Locate an order by reference/id across both product collections for public
/// provider callbacks, which have no authenticated request-product header.
/// Returns `(order, is_secondary)` where `is_secondary` selects the Secondary database.
async fn find_order_any_db(
    db: &Db,
    filter: mongodb::bson::Document,
) -> AppResult<Option<(PaymentOrder, bool)>> {
    if let Some(found) =
        find_order_for_product(db, ProductId::LiveMorph, filter.clone()).await?
    {
        return Ok(Some(found));
    }
    find_order_for_product(db, ProductId::Secondary, filter).await
}

#[post("/payments/orders/cancel")]
async fn cancel_order(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<VerifyBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let request_product = ProductId::from_request(&req);
    let (order, is_secondary) = find_order_for_product(
        &db,
        request_product,
        doc! { "_id": &body.order_id, "user_id": &auth.user_id },
    )
    .await?
    .ok_or_else(|| AppError::NotFound("order".into()))?;
    let storage_product = if is_secondary {
        ProductId::Secondary
    } else {
        ProductId::LiveMorph
    };
    if storage_product != request_product {
        return Err(AppError::NotFound("order".into()));
    }

    if order.status != "pending" {
        return Err(AppError::BadRequest(
            "only pending orders can be cancelled".into(),
        ));
    }

    // CAS: only cancel if still pending/creating — a webhook that claimed
    // pending→paid concurrently must win. NEVER match "paid" here, or a
    // concurrently-captured payment would be clobbered to "cancelled" and
    // stranded (paid but never provisioned, no auto-refund).
    let set = doc! { "$set": { "status": "cancelled" } };
    let filter = doc! { "_id": &order.id, "status": { "$in": ["pending", "creating"] } };
    let res = if is_secondary {
        db.payment_orders_secondary()
            .update_one(filter, set)
            .await?
    } else {
        db.db
            .collection::<PaymentOrder>("payment_orders")
            .update_one(filter, set)
            .await?
    };
    if res.matched_count == 0 {
        return Err(AppError::Conflict(
            "order already settled — cannot cancel".into(),
        ));
    }

    Ok(HttpResponse::Ok().json(json!({
        "order_id": order.id,
        "status": "cancelled",
    })))
}

/// Reverse a provisioned order (support / chargeback). Dev or future admin role.
#[derive(Deserialize)]
struct RefundBody {
    order_id: String,
    reason: Option<String>,
    admin_secret: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProviderRefundStage {
    Confirmed,
    Pending,
    Failed,
}

/// Only explicit terminal success is a confirmed refund. Accepted/queued and
/// unknown statuses stay pending; they must never be presented as money
/// returned merely because the provider accepted an API request.
pub fn classify_provider_refund_status(status: Option<&str>) -> ProviderRefundStage {
    match status.unwrap_or("").trim().to_ascii_lowercase().as_str() {
        "confirmed" | "completed" | "processed" | "refunded" | "success" | "successful" => {
            ProviderRefundStage::Confirmed
        }
        "failed" | "failure" | "cancelled" | "canceled" | "rejected" => {
            ProviderRefundStage::Failed
        }
        _ => ProviderRefundStage::Pending,
    }
}

enum ProviderRefundOutcome {
    Confirmed(String),
    Pending(String),
}

enum ProviderRefundError {
    /// The provider definitively rejected the refund; no uncertain remote
    /// mutation is known, so the local order may become refundable again.
    Rejected(AppError),
    /// A timeout/disconnect after submission leaves the outcome unknowable.
    /// Keep a review state rather than retrying a possibly duplicated refund.
    Uncertain(AppError),
}

fn provider_refund_rejected(message: impl Into<String>) -> ProviderRefundError {
    ProviderRefundError::Rejected(AppError::BadRequest(message.into()))
}

fn provider_refund_uncertain(message: impl Into<String>) -> ProviderRefundError {
    ProviderRefundError::Uncertain(AppError::Conflict(message.into()))
}

fn refund_stage_from_response(
    http_status: reqwest::StatusCode,
    provider_ok: bool,
    data_status: Option<&str>,
) -> Result<ProviderRefundOutcome, ProviderRefundError> {
    if http_status.is_server_error() {
        return Err(provider_refund_uncertain(
            "payment provider returned a server error after refund submission; reconcile before retrying",
        ));
    }
    if !http_status.is_success() || !provider_ok {
        return Err(provider_refund_rejected("payment provider rejected the refund"));
    }
    match classify_provider_refund_status(data_status) {
        ProviderRefundStage::Confirmed => Ok(ProviderRefundOutcome::Confirmed(
            data_status.unwrap_or("confirmed").to_ascii_lowercase(),
        )),
        ProviderRefundStage::Pending => Ok(ProviderRefundOutcome::Pending(
            if data_status.unwrap_or("").is_empty() {
                "accepted_unconfirmed".into()
            } else {
                data_status.unwrap_or("pending").to_ascii_lowercase()
            },
        )),
        ProviderRefundStage::Failed => Err(provider_refund_rejected(
            "payment provider reported that the refund failed",
        )),
    }
}

async fn request_provider_refund(
    cfg: &Config,
    order: &PaymentOrder,
) -> Result<ProviderRefundOutcome, ProviderRefundError> {
    let reference = order.provider_ref.as_deref().unwrap_or("");
    match order.provider.as_str() {
        "manual" => {
            if cfg.is_production() || !cfg.allow_manual_payments {
                Err(provider_refund_rejected(
                    "manual-payment refunds are local development operations only",
                ))
            } else {
                Ok(ProviderRefundOutcome::Confirmed("local_manual".into()))
            }
        }
        "paystack" => {
            let secret = cfg
                .paystack_secret_key
                .as_deref()
                .filter(|secret| !secret.is_empty())
                .ok_or_else(|| {
                    ProviderRefundError::Rejected(AppError::Internal(
                        "PAYSTACK_SECRET_KEY not configured for refund".into(),
                    ))
                })?;
            if reference.is_empty() {
                return Err(provider_refund_rejected("order has no provider reference"));
            }
            let response = crate::services::http_client::shared()
                .post("https://api.paystack.co/refund")
                .bearer_auth(secret)
                .json(&json!({ "transaction": reference }))
                .send()
                .await
                .map_err(|_| provider_refund_uncertain(
                    "Paystack refund outcome is unknown after a network failure; reconcile before retrying",
                ))?;
            let http_status = response.status();
            let payload: serde_json::Value = response.json().await.map_err(|_| {
                provider_refund_uncertain(
                    "Paystack refund returned an unreadable outcome; reconcile before retrying",
                )
            })?;
            let provider_ok = payload.get("status").and_then(|v| v.as_bool()).unwrap_or(false);
            let data_status = payload
                .pointer("/data/status")
                .and_then(|v| v.as_str())
                .map(str::to_string);
            refund_stage_from_response(http_status, provider_ok, data_status.as_deref())
        }
        "flutterwave" => {
            let secret = cfg
                .flutterwave_secret_key
                .as_deref()
                .filter(|secret| !secret.is_empty())
                .ok_or_else(|| {
                    ProviderRefundError::Rejected(AppError::Internal(
                        "FLUTTERWAVE_SECRET_KEY not configured for refund".into(),
                    ))
                })?;
            // Flutterwave refunds require the numeric transaction id, not the
            // tx_ref stored on the order. Re-verify to obtain the authoritative
            // id; this preflight has not submitted a refund if it fails.
            let verified = crate::services::flutterwave::verify_transaction(cfg, reference)
                .await
                .map_err(|_| {
                    ProviderRefundError::Rejected(AppError::BadRequest(
                        "could not resolve the Flutterwave transaction for refund".into(),
                    ))
                })?;
            let transaction_id = verified.id.ok_or_else(|| {
                provider_refund_rejected("Flutterwave transaction has no refundable id")
            })?;
            let response = crate::services::http_client::shared()
                .post(format!(
                    "https://api.flutterwave.com/v3/transactions/{transaction_id}/refund"
                ))
                .bearer_auth(secret)
                .json(&json!({}))
                .send()
                .await
                .map_err(|_| provider_refund_uncertain(
                    "Flutterwave refund outcome is unknown after a network failure; reconcile before retrying",
                ))?;
            let http_status = response.status();
            let payload: serde_json::Value = response.json().await.map_err(|_| {
                provider_refund_uncertain(
                    "Flutterwave refund returned an unreadable outcome; reconcile before retrying",
                )
            })?;
            let provider_ok = payload
                .get("status")
                .and_then(|v| v.as_str())
                .map(|status| status.eq_ignore_ascii_case("success"))
                .unwrap_or(false);
            let data_status = payload
                .pointer("/data/status")
                .and_then(|v| v.as_str())
                .map(str::to_string);
            refund_stage_from_response(http_status, provider_ok, data_status.as_deref())
        }
        "nowpayments" | "crypto" => Err(ProviderRefundError::Rejected(
            AppError::Conflict(
                "NOWPayments refunds require an off-chain/provider-dashboard refund and reconciliation; no local revocation was performed".into(),
            ),
        )),
        other => Err(provider_refund_rejected(format!(
            "refunds are not implemented for provider {other}"
        ))),
    }
}

async fn poll_provider_refund(
    cfg: &Config,
    order: &PaymentOrder,
) -> Result<ProviderRefundOutcome, ProviderRefundError> {
    match order.provider.as_str() {
        "paystack" => {
            let secret = cfg.paystack_secret_key.as_deref().filter(|s| !s.is_empty())
                .ok_or_else(|| ProviderRefundError::Rejected(AppError::Internal(
                    "PAYSTACK_SECRET_KEY not configured for refund status".into(),
                )))?;
            let reference = order.provider_ref.as_deref().unwrap_or("");
            let response = crate::services::http_client::shared()
                .get(format!("https://api.paystack.co/refund/{}", urlencoding::encode(reference)))
                .bearer_auth(secret)
                .send()
                .await
                .map_err(|_| provider_refund_uncertain(
                    "Paystack refund status is temporarily unavailable; retry the status check",
                ))?;
            let http_status = response.status();
            let payload: serde_json::Value = response.json().await.map_err(|_| {
                provider_refund_uncertain("Paystack refund status was unreadable")
            })?;
            let provider_ok = payload.get("status").and_then(|v| v.as_bool()).unwrap_or(false);
            let data_status = payload.pointer("/data/status").and_then(|v| v.as_str()).map(str::to_string);
            refund_stage_from_response(http_status, provider_ok, data_status.as_deref())
        }
        "manual" => Ok(ProviderRefundOutcome::Confirmed("local_manual".into())),
        _ => Err(ProviderRefundError::Rejected(AppError::Conflict(
            "provider refund is pending and has no safe automatic status reconciliation; verify it in the provider dashboard".into(),
        ))),
    }
}

fn find_refund_receipt<'a>(
    user: &'a mongodb::bson::Document,
    operation: &str,
) -> Option<&'a mongodb::bson::Document> {
    user.get_array("refund_receipts")
        .ok()?
        .iter()
        .filter_map(|entry| entry.as_document())
        .find(|receipt| receipt.get_str("order_id").ok() == Some(operation))
}

fn refund_debit_pipeline(order: &PaymentOrder, operation: &str) -> Vec<mongodb::bson::Document> {
    let total = doc! { "$add": [
        { "$max": [{ "$ifNull": ["$credit_balance", 0.0] }, 0.0] },
        { "$max": [{ "$ifNull": ["$bonus_balance", 0.0] }, 0.0] },
    ] };
    let take = doc! { "$max": [0.0, { "$min": [order.credits, total] }] };
    let bonus_before = doc! { "$max": [{ "$ifNull": ["$bonus_balance", 0.0] }, 0.0] };
    let credit_before = doc! { "$max": [{ "$ifNull": ["$credit_balance", 0.0] }, 0.0] };
    let take_bonus = doc! { "$min": [bonus_before.clone(), take.clone()] };
    let take_credit = doc! { "$subtract": [take.clone(), take_bonus.clone()] };
    let new_bonus = doc! { "$subtract": [bonus_before, take_bonus.clone()] };
    let new_credit = doc! { "$subtract": [credit_before, take_credit.clone()] };
    let receipt = doc! {
        "order_id": operation,
        "revoked_credits": take,
        // Exact bonus-first inverse values survive any later recovery; a
        // credit-only $inc can no longer corrupt the original balance split.
        "bonus_debited": take_bonus,
        "credit_debited": take_credit,
        "credit_balance": new_credit.clone(),
        "bonus_balance": new_bonus.clone(),
        "total": { "$add": [new_credit.clone(), new_bonus.clone()] },
        "created_at": Utc::now(),
    };
    vec![doc! { "$set": {
        "bonus_balance": new_bonus,
        "credit_balance": new_credit,
        "refunded_payment_orders": {
            "$concatArrays": [{ "$ifNull": ["$refunded_payment_orders", []] }, [operation]]
        },
        "refund_receipts": {
            "$concatArrays": [{ "$ifNull": ["$refund_receipts", []] }, [receipt]]
        },
        "updated_at": Utc::now(),
    } }]
}

async fn write_refund_audit(
    db: &Db,
    storage: ProductId,
    order: &PaymentOrder,
    receipt: &mongodb::bson::Document,
    reason: Option<&str>,
) {
    let ledger = match storage {
        ProductId::Secondary => db.ledger_secondary(),
        ProductId::LiveMorph => db.ledger(),
    };
    let entry = crate::models::CreditLedgerEntry {
        id: format!("refund:{}", crate::services::billing::order_operation_key(storage, &order.id)),
        user_id: order.user_id.clone(),
        delta: -receipt.get_f64("revoked_credits").unwrap_or(0.0),
        balance_after: receipt.get_f64("total").unwrap_or(0.0),
        kind: "refund".into(),
        ref_id: Some(order.id.clone()),
        note: reason.map(str::to_string),
        created_at: bson::DateTime::from_chrono(Utc::now()),
    };
    crate::routes::credits::record_committed_audit("payment refund", async {
        ledger.insert_one(&entry).await
    })
    .await;
}


enum CreditFreeRefund {
    Pending(String),
    Refunded { already: bool },
}

/// Refund an order rejected BEFORE wallet funding, user credit, or entitlement
/// application (duplicate starter / stale discounted upgrade). The endpoint and
/// sweeper share this exact state machine so recovery cannot invent a zero-day
/// credit grant or bypass provider ambiguity handling.
async fn execute_credit_free_refund(
    db: &Db,
    cfg: &Config,
    storage: ProductId,
    mut order: PaymentOrder,
) -> AppResult<CreditFreeRefund> {
    let orders = match storage {
        ProductId::Secondary => db.payment_orders_secondary_typed(),
        ProductId::LiveMorph => db.db.collection::<PaymentOrder>("payment_orders"),
    };
    let raw_orders = match storage {
        ProductId::Secondary => db.payment_orders_secondary(),
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("payment_orders"),
    };
    if order.status == "refunded" {
        crate::services::billing::reverse_wallet_for_refund_in(db, cfg, &order, storage).await?;
        return Ok(CreditFreeRefund::Refunded { already: true });
    }
    let initial = order.status == "refund_required";
    let pending = order.status == "refund_pending";
    if !initial && !pending {
        return Err(AppError::BadRequest(
            "only refund_required orders can use credit-free recovery".into(),
        ));
    }
    if pending {
        let revoke = raw_orders
            .find_one(doc! { "_id": &order.id })
            .await?
            .and_then(|document| document.get_bool("refund_revoke_credits").ok())
            .unwrap_or(true);
        if revoke {
            return Err(AppError::Conflict(
                "refund requires the normal credit-revocation path".into(),
            ));
        }
    }
    if initial {
        let claimed = orders
            .update_one(
                doc! { "_id": &order.id, "status": "refund_required" },
                doc! { "$set": {
                    "status": "refunding",
                    "refund_revoke_credits": false,
                    "refund_started_at": bson::DateTime::from_chrono(Utc::now()),
                } },
            )
            .await?;
        if claimed.matched_count == 0 {
            return Err(AppError::Conflict("refund-required order state changed; retry".into()));
        }
        order.status = "refunding".into();
    }
    let mut provider_confirmed = if pending {
        raw_orders
            .find_one(doc! { "_id": &order.id })
            .await?
            .and_then(|document| document.get_str("provider_refund_status").ok().map(str::to_string))
            .map(|status| classify_provider_refund_status(Some(&status)) == ProviderRefundStage::Confirmed)
            .unwrap_or(false)
    } else {
        false
    };
    if !provider_confirmed {
        let submitting = order.status == "refunding";
        if submitting {
            raw_orders
                .update_one(
                    doc! { "_id": &order.id, "status": "refunding" },
                    doc! { "$set": { "provider_refund_started_at": bson::DateTime::from_chrono(Utc::now()) } },
                )
                .await?;
        }
        let outcome = if submitting {
            request_provider_refund(cfg, &order).await
        } else {
            poll_provider_refund(cfg, &order).await
        };
        match outcome {
            Ok(ProviderRefundOutcome::Pending(provider_status)) => {
                orders
                    .update_one(
                        doc! { "_id": &order.id },
                        doc! { "$set": {
                            "status": "refund_pending",
                            "provider_refund_status": &provider_status,
                            "refund_revoke_credits": false,
                        } },
                    )
                    .await?;
                return Ok(CreditFreeRefund::Pending(provider_status));
            }
            Ok(ProviderRefundOutcome::Confirmed(provider_status)) => {
                let persisted = orders
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["refunding", "refund_pending"] } },
                        doc! { "$set": {
                            "status": "refund_pending",
                            "provider_refund_status": &provider_status,
                            "provider_refunded_at": bson::DateTime::from_chrono(Utc::now()),
                            "refund_revoke_credits": false,
                        } },
                    )
                    .await?;
                if persisted.matched_count == 0 {
                    return Err(AppError::Conflict(
                        "provider confirmed refund but local state changed; reconcile before retrying".into(),
                    ));
                }
                order.status = "refund_pending".into();
                provider_confirmed = true;
            }
            Err(ProviderRefundError::Rejected(error)) => {
                if submitting {
                    orders
                        .update_one(
                            doc! { "_id": &order.id, "status": "refunding" },
                            doc! { "$set": {
                                "status": "refund_required",
                                "provider_refund_status": "rejected",
                                "refund_error": error.to_string(),
                            } },
                        )
                        .await?;
                }
                return Err(error);
            }
            Err(ProviderRefundError::Uncertain(error)) => {
                let state = if submitting { "refund_review" } else { "refund_pending" };
                orders
                    .update_one(
                        doc! { "_id": &order.id },
                        doc! { "$set": {
                            "status": state,
                            "provider_refund_status": "unknown",
                            "refund_error": error.to_string(),
                        } },
                    )
                    .await?;
                return Err(error);
            }
        }
    }
    if !provider_confirmed {
        return Err(AppError::Internal(
            "credit-free refund reached finalization without provider confirmation".into(),
        ));
    }
    let finalized = orders
        .update_one(
            doc! { "_id": &order.id, "status": "refund_pending", "refund_revoke_credits": false },
            doc! { "$set": {
                "status": "refunded",
                "refunded_at": bson::DateTime::from_chrono(Utc::now()),
                "revoked_credits": 0.0,
                "entitlement_revoked": false,
                "credit_applied": false,
            } },
        )
        .await?;
    if finalized.matched_count == 0 {
        return Err(AppError::Conflict(
            "credit-free refund finalization lost its claim; retry without granting credits".into(),
        ));
    }
    order.status = "refunded".into();
    if let Err(error) = crate::services::billing::reverse_wallet_for_refund_in(db, cfg, &order, storage).await {
        tracing::error!(%error, order = %order.id, "credit-free refund wallet reconciliation is pending");
    }
    Ok(CreditFreeRefund::Refunded { already: false })
}

#[post("/payments/orders/refund")]
async fn refund_order(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Json<RefundBody>,
) -> AppResult<HttpResponse> {
    // Refunds are privileged operations in every environment. The development
    // self-top-up flag is intentionally irrelevant, but the admin secret and
    // normal user authentication remain mandatory.
    {
        let ip = crate::auth::client_ip(&req);
        if !crate::auth::check_rate_limit(&ip, "order-refund", 5, 60) {
            return Err(AppError::RateLimited("too many refund attempts".into(), None));
        }
        let expected = cfg.admin_secret.as_deref().unwrap_or("");
        let provided = body.admin_secret.as_deref().unwrap_or("");
        if expected.is_empty()
            || !bool::from(subtle::ConstantTimeEq::ct_eq(expected.as_bytes(), provided.as_bytes()))
        {
            return Err(AppError::Forbidden("admin secret required".into()));
        }
    }
    let _auth = require_user(&req)?;
    let storage = ProductId::from_request(&req);
    let is_secondary = storage == ProductId::Secondary;
    // Admin operations target the stored order and its owner, not whichever
    // admin account presented the request. Restrict lookup to the request's
    // product DB so colliding ids cannot cross the product boundary.
    let (mut order, found_secondary) = find_order_for_product(
        &db,
        storage,
        doc! { "_id": &body.order_id },
    )
    .await?
    .ok_or_else(|| AppError::NotFound("order".into()))?;
    if found_secondary != is_secondary {
        return Err(AppError::NotFound("order".into()));
    }

    let (users_coll, orders_coll, users_raw, orders_raw) = if is_secondary {
        (
            db.users_secondary(),
            db.payment_orders_secondary_typed(),
            db.db_secondary.collection::<mongodb::bson::Document>("users"),
            db.payment_orders_secondary(),
        )
    } else {
        (
            db.users(),
            db.db.collection::<PaymentOrder>("payment_orders"),
            db.db.collection::<mongodb::bson::Document>("users"),
            db.db.collection::<mongodb::bson::Document>("payment_orders"),
        )
    };
    if !order.credits.is_finite() || order.credits < 0.0 {
        return Err(AppError::Internal(
            "refund rejected: order credits must be finite and non-negative".into(),
        ));
    }
    let credit_free = if order.status == "refund_required" {
        true
    } else if matches!(order.status.as_str(), "refund_pending" | "refunded") {
        orders_raw
            .find_one(doc! { "_id": &order.id })
            .await?
            .map(|document| {
                document.get_bool("refund_revoke_credits").ok() == Some(false)
                    || (order.status == "refunded"
                        && document.get_bool("credit_applied").ok() == Some(false))
            })
            .unwrap_or(false)
    } else {
        false
    };
    if credit_free {
        let refund_order_id = order.id.clone();
        return match execute_credit_free_refund(&db, &cfg, storage, order).await? {
            CreditFreeRefund::Pending(provider_status) => Ok(HttpResponse::Accepted().json(json!({
                "order_id": refund_order_id,
                "status": "refund_pending",
                "provider_status": provider_status,
                "revoked_credits": 0.0,
                "balance": null,
            }))),
            CreditFreeRefund::Refunded { already } => Ok(HttpResponse::Ok().json(json!({
                "order_id": refund_order_id,
                "status": "refunded",
                "already": already,
                "revoked_credits": 0.0,
                "balance": null,
            }))),
        };
    }
    let target_user = users_coll
        .find_one(doc! { "_id": &order.user_id })
        .await?
        .ok_or_else(|| AppError::NotFound("refund target user".into()))?;
    let operation = crate::services::billing::order_operation_key(storage, &order.id);

    if order.status == "refunded" {
        if let Some(user_document) = users_raw.find_one(doc! { "_id": &order.user_id }).await? {
            if let Some(receipt) = find_refund_receipt(&user_document, &operation) {
                write_refund_audit(&db, storage, &order, receipt, body.reason.as_deref()).await;
            }
        }
        crate::services::billing::reverse_wallet_for_refund_in(&db, &cfg, &order, storage)
            .await
            .map_err(|error| {
                tracing::error!(%error, order = %order.id, "refund economics retry failed");
                error
            })?;
        let revoked = orders_raw
            .find_one(doc! { "_id": &order.id })
            .await?
            .and_then(|document| document.get_f64("revoked_credits").ok())
            .unwrap_or(0.0);
        return Ok(HttpResponse::Ok().json(json!({
            "order_id": order.id,
            "status": "refunded",
            "already": true,
            "revoked_credits": revoked,
            "balance": target_user.public_view(),
        })));
    }

    let mut provider_confirmed = false;
    match order.status.as_str() {
        "provisioned" => {
            let claim = orders_coll
                .update_one(
                    doc! { "_id": &order.id, "status": "provisioned" },
                    doc! { "$set": {
                        "status": "refunding",
                        "refund_started_at": bson::DateTime::from_chrono(Utc::now()),
                    } },
                )
                .await?;
            if claim.matched_count == 0 {
                return Err(AppError::Conflict("order refund state changed; retry".into()));
            }
            order.status = "refunding".into();
        }
        "refund_pending" => {
            provider_confirmed = orders_raw
                .find_one(doc! { "_id": &order.id })
                .await?
                .and_then(|document| document.get_str("provider_refund_status").ok().map(str::to_string))
                .map(|status| classify_provider_refund_status(Some(&status)) == ProviderRefundStage::Confirmed)
                .unwrap_or(false);
        }
        "refunding" | "refund_review" => {
            return Err(AppError::Conflict(
                "refund submission may already be in flight; reconcile the provider before retrying".into(),
            ));
        }
        _ => {
            return Err(AppError::BadRequest(
                "only provisioned orders can be refunded".into(),
            ));
        }
    }

    if !provider_confirmed {
        if order.status == "refunding" {
            orders_raw
                .update_one(
                    doc! { "_id": &order.id, "status": "refunding" },
                    doc! { "$set": { "provider_refund_started_at": bson::DateTime::from_chrono(Utc::now()) } },
                )
                .await?;
        }
        let initial_submission = order.status == "refunding";
        let outcome = if initial_submission {
            request_provider_refund(&cfg, &order).await
        } else {
            poll_provider_refund(&cfg, &order).await
        };
        let outcome = match outcome {
            Ok(outcome) => outcome,
            Err(ProviderRefundError::Rejected(error)) => {
                if initial_submission {
                    // A definitive rejection before any accepted refund lets
                    // the admin correct the issue and retry. Pending/unknown
                    // provider submissions are never reset this way.
                    orders_coll
                        .update_one(
                            doc! { "_id": &order.id, "status": "refunding" },
                            doc! { "$set": {
                                "status": "provisioned",
                                "provider_refund_status": "rejected",
                                "refund_error": error.to_string(),
                            } },
                        )
                        .await?;
                    order.status = "provisioned".into();
                }
                return Err(error);
            }
            Err(ProviderRefundError::Uncertain(error)) => {
                let state = if initial_submission { "refund_review" } else { "refund_pending" };
                orders_coll
                    .update_one(
                        doc! { "_id": &order.id },
                        doc! { "$set": {
                            "status": state,
                            "provider_refund_status": "unknown",
                            "refund_error": error.to_string(),
                        } },
                    )
                    .await?;
                return Err(error);
            }
        };
        match outcome {
            ProviderRefundOutcome::Pending(provider_status) => {
                orders_coll
                    .update_one(
                        doc! { "_id": &order.id },
                        doc! { "$set": {
                            "status": "refund_pending",
                            "provider_refund_status": &provider_status,
                        } },
                    )
                    .await?;
                return Ok(HttpResponse::Accepted().json(json!({
                    "order_id": order.id,
                    "status": "refund_pending",
                    "provider_status": provider_status,
                    "revoked_credits": 0.0,
                })));
            }
            ProviderRefundOutcome::Confirmed(provider_status) => {
                let persisted = orders_coll
                    .update_one(
                        doc! { "_id": &order.id, "status": { "$in": ["refunding", "refund_pending"] } },
                        doc! { "$set": {
                            "status": "refund_pending",
                            "provider_refund_status": &provider_status,
                            "provider_refunded_at": bson::DateTime::from_chrono(Utc::now()),
                        } },
                    )
                    .await?;
                if persisted.matched_count == 0 {
                    return Err(AppError::Conflict(
                        "provider confirmed the refund but local state changed; reconcile before retrying".into(),
                    ));
                }
                order.status = "refund_pending".into();
            }
        }
    }

    // The user debit, exact bonus/credit split, and idempotency receipt commit
    // atomically. A crash after provider success or after this write resumes
    // from the receipt without another provider call or user debit.
    let updated = users_coll
        .find_one_and_update(
            doc! { "_id": &order.user_id, "refunded_payment_orders": { "$ne": &operation } },
            refund_debit_pipeline(&order, &operation),
        )
        .await?;
    let user_document = users_raw
        .find_one(doc! { "_id": &order.user_id })
        .await?
        .ok_or_else(|| AppError::NotFound("refund target user".into()))?;
    let receipt = find_refund_receipt(&user_document, &operation)
        .cloned()
        .ok_or_else(|| {
            if updated.is_none() {
                AppError::Conflict(
                    "refund debit marker exists without a receipt; manual reconciliation required".into(),
                )
            } else {
                AppError::Internal("committed refund debit has no receipt".into())
            }
        })?;
    write_refund_audit(&db, storage, &order, &receipt, body.reason.as_deref()).await;

    if is_secondary {
        // Failure is retryable: the provider confirmation and exact debit
        // receipt are already durable, so the next request only resumes the
        // entitlement/finalization steps.
        crate::services::billing::revoke_secondary_entitlement_for_refund(&db, &order).await?;
    }
    let revoked = receipt.get_f64("revoked_credits").unwrap_or(0.0);
    let finalized = orders_coll
        .update_one(
            doc! { "_id": &order.id, "status": "refund_pending" },
            doc! { "$set": {
                "status": "refunded",
                "refunded_at": bson::DateTime::from_chrono(Utc::now()),
                "revoked_credits": revoked,
                "entitlement_revoked": is_secondary,
            } },
        )
        .await?;
    if finalized.matched_count == 0 {
        return Err(AppError::Conflict(
            "refund finalization lost the local state claim; retry to resume without debiting again".into(),
        ));
    }
    order.status = "refunded".into();
    if let Err(error) =
        crate::services::billing::reverse_wallet_for_refund_in(&db, &cfg, &order, storage).await
    {
        // The sweeper and the idempotent refunded fast-path both retry this.
        tracing::error!(%error, order = %order.id, "wallet economics reversal is pending recovery");
    }
    let mut response_user = users_coll
        .find_one(doc! { "_id": &order.user_id })
        .await?
        .unwrap_or(target_user);
    response_user.credit_balance = receipt.get_f64("credit_balance").unwrap_or(0.0);
    response_user.bonus_balance = receipt.get_f64("bonus_balance").unwrap_or(0.0);
    Ok(HttpResponse::Ok().json(json!({
        "order_id": order.id,
        "status": "refunded",
        "revoked_credits": revoked,
        "balance": response_user.public_view(),
    })))
}

/// NOWPayments IPN callback. Marks order paid and provisions credits.
async fn webhook_nowpayments_impl(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Bytes,
) -> AppResult<HttpResponse> {
    // Per-IP rate limit on the unauthenticated IPN endpoint (same rationale as
    // the Paystack webhook): cap floods before the signature/Mongo work.
    {
        let ip = crate::auth::client_ip(&req);
        if !crate::auth::check_rate_limit(&ip, "webhook-nowpayments", 120, 60) {
            return Err(AppError::RateLimited("too many webhook calls".into(), None));
        }
    }

    // IPN HMAC (x-nowpayments-sig) when secret configured; required in production
    if let Some(secret) = cfg
        .nowpayments_ipn_secret
        .as_ref()
        .filter(|s| !s.is_empty())
    {
        let sig = req
            .headers()
            .get("x-nowpayments-sig")
            .and_then(|v| v.to_str().ok())
            .unwrap_or("");
        if !crate::services::nowpayments::verify_ipn_signature(secret, &body, sig) {
            return Err(AppError::Forbidden("invalid nowpayments signature".into()));
        }
    } else {
        return Err(AppError::Forbidden(
            "NOWPayments IPN secret not configured".into(),
        ));
    }

    let body: serde_json::Value = serde_json::from_slice(&body)
        .map_err(|_| AppError::BadRequest("invalid json body".into()))?;

    let payment_id = body
        .get("payment_id")
        .map(|v| match v {
            serde_json::Value::String(s) => s.clone(),
            serde_json::Value::Number(n) => n.to_string(),
            _ => String::new(),
        })
        .unwrap_or_default();
    let payment_status = body
        .get("payment_status")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let order_id = body
        .get("order_id")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();

    if payment_id.is_empty() && order_id.is_empty() {
        return Err(AppError::BadRequest("missing payment_id/order_id".into()));
    }

    if !nowpayments::is_paid(&payment_status) {
        return Ok(HttpResponse::Ok().json(json!({
            "ok": true,
            "ignored": true,
            "status": payment_status,
        })));
    }

    let filter = if !order_id.is_empty() {
        doc! { "_id": &order_id }
    } else {
        doc! { "provider_ref": &payment_id }
    };
    let Some((mut order, is_secondary)) = find_order_any_db(&db, filter).await? else {
        return Err(AppError::NotFound("order".into()));
    };

    // The signed IPN must be bound to THIS order's stored payment: provider,
    // payment id, and an upstream re-fetch must all agree. A validly signed
    // but inconsistent IPN is rejected instead of provisioning from body data.
    if order.provider != "nowpayments" {
        return Err(AppError::BadRequest("order is not a nowpayments order".into()));
    }
    let provider_ref = order
        .provider_ref
        .clone()
        .ok_or_else(|| AppError::BadRequest("order has no stored payment id".into()))?;
    if !payment_id.is_empty() && payment_id != provider_ref {
        return Err(AppError::BadRequest(
            "IPN payment_id does not match the order's stored payment".into(),
        ));
    }
    if order.status == "provisioned" {
        let storage = if is_secondary { ProductId::Secondary } else { ProductId::LiveMorph };
        provision_order_in(&db, &cfg, &mut order, storage).await?;
        return Ok(HttpResponse::Ok().json(json!({ "ok": true, "already": true, "recovered": true })));
    }

    // Upstream re-verification: never provision from the signed body alone.
    let inv = nowpayments::get_payment_status(&cfg, &provider_ref).await?;
    if !nowpayments::is_paid(&inv.payment_status) {
        return Err(AppError::BadRequest(
            "payment is not settled upstream".into(),
        ));
    }
    // Amount check: the actually-paid amount must cover the quoted pay_amount,
    // both in the SAME pay_currency. outcome_amount is in outcome_currency
    // (e.g. BTC) and must NOT be compared to the USD price (amount_subunit/100)
    // directly — that either never passes for non-USDT coins (paid orders never
    // provision) or passes for a near-worthless coin (underpayment provisions).
    // Fails closed when neither actually_paid nor a same-currency outcome exists.
    let covers = nowpayments::amount_covers(
        order.pay_amount,
        order.pay_currency.as_deref(),
        inv.actually_paid,
        inv.outcome_amount,
        inv.outcome_currency.as_deref(),
    );
    if !covers {
        tracing::error!(
            order = %order.id, payment_id = %payment_id,
            "nowpayments IPN underpayment — amount does not cover quote"
        );
        return Err(AppError::BadRequest(
            "IPN amount does not cover the order".into(),
        ));
    }

    // CAS: only transition from pending/paid → paid
    let claim_filter = doc! {
        "_id": &order.id,
        "status": { "$in": ["pending", "paid", "creating", "cancelled"] },
    };
    let claim_set = doc! {
        "$set": {
            "status": "paid",
            "paid_at": bson::DateTime::from_chrono(Utc::now()),
            "crypto_status": &payment_status,
        },
    };
    let claimed = if is_secondary {
        db.payment_orders_secondary()
            .update_one(claim_filter, claim_set)
            .await?
    } else {
        db.db
            .collection::<PaymentOrder>("payment_orders")
            .update_one(claim_filter, claim_set)
            .await?
    };
    if claimed.matched_count == 0 {
        // A retry that finds a stuck paid/provisioning row must DRIVE recovery
        // (the settle claim is stale-reclaimable), not blindly ack success.
        if let Some((mut latest, sec)) = find_order_any_db(&db, doc! { "_id": &order.id }).await? {
            if latest.status == "provisioned" {
                let storage = if sec { ProductId::Secondary } else { ProductId::LiveMorph };
                provision_order_in(&db, &cfg, &mut latest, storage).await?;
                return Ok(HttpResponse::Ok().json(json!({ "ok": true, "already": true, "recovered": true })));
            }
            if latest.status == "paid" || latest.status == "provisioning" {
                let storage = if sec { ProductId::Secondary } else { ProductId::LiveMorph };
                provision_order_in(&db, &cfg, &mut latest, storage).await?;
                return Ok(HttpResponse::Ok().json(json!({ "ok": true, "recovered": true })));
            }
        }
        return Ok(HttpResponse::Ok().json(json!({ "ok": true, "already": true })));
    }

    order.status = "paid".into();
    order.paid_at = Some(bson::DateTime::from_chrono(Utc::now()));

    let storage = if is_secondary { ProductId::Secondary } else { ProductId::LiveMorph };
    let user = provision_order_in(&db, &cfg, &mut order, storage).await?;
    Ok(HttpResponse::Ok().json(json!({
        "ok": true,
        "order_id": order.id,
        "status": order.status,
        "user_id": user.id,
    })))
}

/// Periodic sweeper: re-verify pending/creating orders upstream so a user who
/// pays and closes the browser still gets provisioned. This covers providers
/// without a server-side IPN (e.g. Flutterwave). Idempotent via the
/// pending/creating→paid CAS plus the settle claim.
pub async fn sweep_pending_orders(db: &Db, cfg: &Arc<Config>) -> AppResult<usize> {
    use futures_util::TryStreamExt;
    let cutoff = Utc::now() - chrono::Duration::minutes(3);
    let mut swept = 0usize;
    for secondary in [false, true] {
        let orders_coll = if secondary {
            db.payment_orders_secondary_typed()
        } else {
            db.db.collection::<PaymentOrder>("payment_orders")
        };
        let mut cur = orders_coll
            .find(doc! {
                // Include "cancelled": a user can cancel a pending order in the
                // UI and still complete payment at the provider afterwards —
                // the money was taken, so the sweeper must re-verify and
                // provision (never strand a paid order as cancelled).
                "status": { "$in": ["pending", "creating", "cancelled"] },
                "created_at": { "$lt": bson::DateTime::from_chrono(cutoff) },
            })
            // Bound each tick so a large backlog can't pin a worker or make an
            // unbounded burst of upstream provider calls.
            .with_options(mongodb::options::FindOptions::builder().limit(200).build())
            .await?;
        while let Some(mut order) = cur.try_next().await? {
            let Some(pref) = order.provider_ref.clone() else { continue };
            let paid = match order.provider.as_str() {
                "paystack" => match verify_transaction(cfg, &pref).await {
                    Ok(d) => {
                        d.status == "success"
                            && d.amount == order.amount_subunit
                            && d.currency.eq_ignore_ascii_case(&order.currency)
                    }
                    _ => false,
                },
                "flutterwave" => {
                    match crate::services::flutterwave::verify_transaction(cfg, &pref).await {
                        Ok(d) => {
                            d.status.as_deref() == Some("successful")
                                && crate::services::flutterwave::amount_matches(
                                    order.amount_subunit,
                                    d.amount,
                                )
                                && d.currency
                                    .as_deref()
                                    .map(|c| c.eq_ignore_ascii_case(&order.currency))
                                    .unwrap_or(false)
                        }
                        _ => false,
                    }
                }
                "nowpayments" | "crypto" => {
                    match nowpayments::get_payment_status(cfg, &pref).await {
                        Ok(inv) if nowpayments::is_paid(&inv.payment_status) => {
                            nowpayments::amount_covers(
                                order.pay_amount,
                                order.pay_currency.as_deref(),
                                inv.actually_paid,
                                inv.outcome_amount,
                                inv.outcome_currency.as_deref(),
                            )
                        }
                        _ => false,
                    }
                }
                _ => false,
            };
            if !paid {
                continue;
            }
            // CAS pending/creating -> paid (never clobber a settled claim).
            let orders_doc = if secondary {
                db.payment_orders_secondary()
            } else {
                db.db.collection::<mongodb::bson::Document>("payment_orders")
            };
            let claimed = orders_doc
                .update_one(
                    doc! { "_id": &order.id, "status": { "$in": ["pending", "creating", "cancelled"] } },
                    doc! { "$set": { "status": "paid", "paid_at": bson::DateTime::from_chrono(Utc::now()) } },
                )
                .await?;
            if claimed.matched_count == 0 {
                continue;
            }
            order.status = "paid".into();
            order.paid_at = Some(bson::DateTime::from_chrono(Utc::now()));
            let storage = if secondary { ProductId::Secondary } else { ProductId::LiveMorph };
            if provision_order_in(db, cfg, &mut order, storage).await.is_ok() {
                swept += 1;
            }
        }

        // Recovery phase: orders already marked paid (or stuck in a stale
        // provisioning claim) need no upstream call — settle them directly so a
        // crash between the paid CAS and provisioning always self-heals.
        let stale_claim = Utc::now() - chrono::Duration::minutes(3);
        let mut recover_cur = orders_coll
            .find(doc! {
                "$or": [
                    { "status": "paid" },
                    { "status": "provisioning", "claimed_at": { "$lt": bson::DateTime::from_chrono(stale_claim) } },
                    { "status": "provisioning", "claimed_at": { "$exists": false }, "created_at": { "$lt": bson::DateTime::from_chrono(cutoff) } },
                ],
            })
            .with_options(mongodb::options::FindOptions::builder().limit(200).build())
            .await?;
        while let Some(mut order) = recover_cur.try_next().await? {
            let storage = if secondary { ProductId::Secondary } else { ProductId::LiveMorph };
            if provision_order_in(db, cfg, &mut order, storage).await.is_ok() {
                swept += 1;
            }
        }

        if secondary {
            // Finalization and entitlement writes are separate on standalone
            // MongoDB. Recover crash remnants even though the order already says
            // provisioned; deterministic activation secrets remain owner-only
            // and are never exposed by this worker.
            let mut entitlement_cur = orders_coll
                .find(doc! {
                    "status": "provisioned",
                    "kind": { "$in": ["activation", "upgrade", "renew", "starter_pack"] },
                    "entitlement_applied": { "$ne": true },
                })
                .with_options(mongodb::options::FindOptions::builder().limit(200).build())
                .await?;
            while let Some(mut order) = entitlement_cur.try_next().await? {
                if provision_order_in(db, cfg, &mut order, ProductId::Secondary).await.is_ok() {
                    swept += 1;
                }
            }
        }

        let mut required_cur = orders_coll
            .find(doc! {
                "$or": [
                    { "status": "refund_required" },
                    { "status": "refund_pending", "refund_revoke_credits": false },
                ],
            })
            .with_options(mongodb::options::FindOptions::builder().limit(200).build())
            .await?;
        while let Some(order) = required_cur.try_next().await? {
            let storage = if secondary { ProductId::Secondary } else { ProductId::LiveMorph };
            match execute_credit_free_refund(db, cfg, storage, order).await {
                Ok(CreditFreeRefund::Refunded { already: false }) => swept += 1,
                Ok(CreditFreeRefund::Refunded { already: true })
                | Ok(CreditFreeRefund::Pending(_)) => {}
                Err(error) => {
                    // Ambiguous provider outcomes intentionally remain in review
                    // or pending; they must never be blindly resubmitted.
                    tracing::warn!(%error, "credit-free refund recovery needs retry or reconciliation");
                }
            }
        }

        // Refund recovery is driven by an order-local completion timestamp,
        // not by membership in a bounded wallet array. The wallet marker still
        // makes the actual reversal exactly-once; the order timestamp lets a
        // crash between those two writes resume and then move off the queue.
        let mut refund_cur = orders_coll
            .find(doc! {
                "status": "refunded",
                "wallet_reversed_at": { "$exists": false },
            })
            .with_options(mongodb::options::FindOptions::builder().limit(200).build())
            .await?;
        while let Some(order) = refund_cur.try_next().await? {
            let storage = if secondary { ProductId::Secondary } else { ProductId::LiveMorph };
            crate::services::billing::reverse_wallet_for_refund_in(db, cfg, &order, storage).await?;
            swept += 1;
        }
    }
    Ok(swept)
}
