//! User-scoped backend surface the decart bundle needs: watermark removal,
//! auto top-up, billing details, refunds and programmatic API keys.
//!
//! All endpoints live under /api/v1 and are product-scoped (LiveMorph users
//! live in the primary DB, Secondary users in the secondary DB).

use crate::auth::middleware::require_user;
use crate::db::{new_id, Db};
use crate::error::{AppError, AppResult};
use crate::product::ProductId;
use actix_web::{get, post, web, HttpRequest, HttpResponse};
use chrono::Utc;
use mongodb::bson::doc;
use serde_json::json;

fn users(db: &Db, req: &HttpRequest) -> mongodb::Collection<mongodb::bson::Document> {
    match ProductId::from_request(req) {
        ProductId::Secondary => db.db_secondary.collection("users"),
        ProductId::LiveMorph => db.db.collection("users"),
    }
}

fn coll(db: &Db, req: &HttpRequest, name: &str) -> mongodb::Collection<mongodb::bson::Document> {
    match ProductId::from_request(req) {
        ProductId::Secondary => db.db_secondary.collection(name),
        ProductId::LiveMorph => db.db.collection(name),
    }
}

#[derive(serde::Deserialize)]
struct WatermarkBody {
    enabled: Option<bool>,
}

/// `POST /api/v1/user/watermark-removal` — persist the caller's watermark choice.
///
/// Stored on the user document so a reinstall or a second device keeps the
/// setting. `enabled: true` means "remove the watermark" (Decart's flag is the
/// inverse of "show watermark"), matching the bundle's expectation.
#[post("/user/watermark-removal")]
async fn watermark_removal(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<WatermarkBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let enabled = body.enabled.unwrap_or(false);
    let product = ProductId::from_request(&req);
    users(&db, &req)
        .update_one(
            doc! { "_id": &auth.user_id },
            doc! { "$set": { "watermark_removal": enabled, "updated_at": mongodb::bson::DateTime::from_chrono(Utc::now()) } },
        )
        .await?;
    Ok(HttpResponse::Ok().json(json!({
        "enabled": enabled,
        "product": product.as_str(),
    })))
}

#[derive(serde::Deserialize)]
struct AutoTopUpBody {
    enabled: Option<bool>,
    threshold: Option<f64>,
    amount: Option<f64>,
}

/// `GET /api/v1/user/auto-top-up` — the caller's auto top-up settings.
#[get("/user/auto-top-up")]
async fn auto_top_up_get(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let user = users(&db, &req)
        .find_one(doc! { "_id": &auth.user_id })
        .await?
        .ok_or_else(|| AppError::NotFound("user".into()))?;
    Ok(HttpResponse::Ok().json(json!({
        "enabled": user.get_bool("auto_top_up_enabled").unwrap_or(false),
        "threshold": user.get_f64("auto_top_up_threshold").unwrap_or(0.0),
        "amount": user.get_f64("auto_top_up_amount").unwrap_or(0.0),
        "product": product.as_str(),
    })))
}

/// `POST /api/v1/user/auto-top-up` — enable, disable or retune auto top-up.
#[post("/user/auto-top-up")]
async fn auto_top_up_set(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<AutoTopUpBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let enabled = body.enabled.unwrap_or(false);
    let threshold = body.threshold.unwrap_or(50.0).max(0.0);
    let amount = body.amount.unwrap_or(0.0).max(0.0);
    let product = ProductId::from_request(&req);
    users(&db, &req)
        .update_one(
            doc! { "_id": &auth.user_id },
            doc! {
                "$set": {
                    "auto_top_up_enabled": enabled,
                    "auto_top_up_threshold": threshold,
                    "auto_top_up_amount": amount,
                    "updated_at": mongodb::bson::DateTime::from_chrono(Utc::now()),
                }
            },
        )
        .await?;
    Ok(HttpResponse::Ok().json(json!({
        "enabled": enabled,
        "threshold": threshold,
        "amount": amount,
        "product": product.as_str(),
    })))
}

/// `GET /api/v1/user/billing` — the caller's billing/subscription view.
#[get("/user/billing")]
async fn billing(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let user = users(&db, &req)
        .find_one(doc! { "_id": &auth.user_id })
        .await?
        .ok_or_else(|| AppError::NotFound("user".into()))?;
    let orders = coll(&db, &req, "payment_orders")
        .count_documents(doc! { "user_id": &auth.user_id, "status": "provisioned" })
        .await?;
    Ok(HttpResponse::Ok().json(json!({
        "plan": user.get_str("plan").ok(),
        "tier": user.get_str("tier").unwrap_or("free"),
        "credit_balance": user.get_f64("credit_balance").unwrap_or(0.0),
        "bonus_balance": user.get_f64("bonus_balance").unwrap_or(0.0),
        "total": user.get_f64("credit_balance").unwrap_or(0.0)
            + user.get_f64("bonus_balance").unwrap_or(0.0),
        "provisioned_orders": orders,
        "product": product.as_str(),
    })))
}

#[derive(serde::Deserialize)]
struct RefundBody {
    order_id: Option<String>,
    reason: Option<String>,
}

/// `POST /api/v1/user/refund` — record a refund request for an order.
///
/// This is deliberately NOT a direct refund: it opens a ticket the operator
/// must approve, exactly like the bundle's flow. Credits are not touched here.
#[post("/user/refund")]
async fn refund(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<RefundBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let order_id = body.order_id.clone().unwrap_or_default().trim().to_string();
    if order_id.is_empty() {
        return Err(AppError::BadRequest("order_id is required".into()));
    }
    let reason = body.reason.clone().unwrap_or_default().trim().to_string();
    let product = ProductId::from_request(&req);
    let order = coll(&db, &req, "payment_orders")
        .find_one(doc! { "_id": &order_id, "user_id": &auth.user_id })
        .await?
        .ok_or_else(|| AppError::NotFound("order not found".into()))?;
    if order.get_str("status").ok().as_deref() != Some("provisioned") {
        return Err(AppError::Conflict("only provisioned orders can be refunded".into()));
    }
    let id = new_id();
    let document = doc! {
        "_id": &id,
        "order_id": &order_id,
        "user_id": &auth.user_id,
        "product": product.as_str(),
        "reason": reason,
        "status": "pending",
        "created_at": mongodb::bson::DateTime::from_chrono(Utc::now()),
    };
    coll(&db, &req, "refund_requests").insert_one(document).await?;
    Ok(HttpResponse::Created().json(json!({
        "id": id,
        "status": "pending",
        "product": product.as_str(),
    })))
}

/// `GET /api/v1/user/api-keys/list` — the caller's own API keys (hashes only).
///
/// Plaintext keys are never returned; the stored form is an HMAC hash, so this
/// is a list of ids, plans, device bindings and expiry dates only.
#[get("/user/api-keys/list")]
async fn api_keys_list(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let coll = match product {
        ProductId::Secondary => db.db_secondary.collection::<mongodb::bson::Document>("access_keys"),
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("access_keys"),
    };
    let items = coll
        .find(doc! { "user_id": &auth.user_id })
        .await?
        .try_collect::<Vec<_>>()
        .await?;
    let safe: Vec<serde_json::Value> = items
        .iter()
        .map(|k| {
            json!({
                "id": k.get_str("_id").ok(),
                "plan": k.get_str("plan").ok(),
                "device_id": k.get_str("device_id").ok(),
                "active": k.get_bool("active").unwrap_or(false),
                "credits_granted": k.get_f64("credits_granted").unwrap_or(0.0),
                "credits_consumed": k.get_f64("credits_consumed").unwrap_or(0.0),
                "created_at": k.get_datetime("created_at").ok().map(|d| d.try_to_rfc3339_string().unwrap_or_default()),
                "activated_at": k.get_datetime("activated_at").ok().map(|d| d.try_to_rfc3339_string().unwrap_or_default()),
                "expires_at": k.get_datetime("expires_at").ok().map(|d| d.try_to_rfc3339_string().unwrap_or_default()),
            })
        })
        .collect();
    Ok(HttpResponse::Ok().json(json!({
        "keys": safe,
        "product": product.as_str(),
    })))
}

pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(watermark_removal)
        .service(auto_top_up_get)
        .service(auto_top_up_set)
        .service(billing)
        .service(refund)
        .service(api_keys_list);
}

use futures_util::TryStreamExt;