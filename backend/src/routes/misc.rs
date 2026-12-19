//! Blob upload, prompt suggestions, generation feedback, client API tokens,
//! contact/enterprise contact and the organisation management key.
//!
//! These are the remaining decart-bundle surfaces, all under /api/v1.

use crate::auth::middleware::require_user;
use crate::db::{new_id, Db};
use crate::error::{AppError, AppResult};
use crate::product::ProductId;
use actix_web::{get, patch, post, web, HttpRequest, HttpResponse};
use chrono::Utc;
use mongodb::bson::doc;
use serde_json::json;

fn coll(db: &Db, req: &HttpRequest, name: &str) -> mongodb::Collection<mongodb::bson::Document> {
    match ProductId::from_request(req) {
        ProductId::Secondary => db.db_secondary.collection(name),
        ProductId::LiveMorph => db.db.collection(name),
    }
}

/// Session rows live in `morph_sessions` for the primary slot but `sessions`
/// for the secondary one (see `Db::sessions_secondary`). The generic `coll`
/// helper would resolve `morph_sessions` in the secondary database, a
/// collection nothing writes, so session lookups must use this.
fn session_coll(db: &Db, req: &HttpRequest) -> mongodb::Collection<mongodb::bson::Document> {
    match ProductId::from_request(req) {
        ProductId::Secondary => db.sessions_secondary(),
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("morph_sessions"),
    }
}

/// `POST /api/v1/blob/upload` — accept a base64-encoded source image for restyling.
///
/// The bundle uploads the image it wants to restyle. Storing it under the
/// caller's id in the product DB means the next `set_image` frame can reference
/// it by blob id rather than re-sending the bytes over the WS.
#[post("/blob/upload")]
async fn blob_upload(db: web::Data<Db>, req: HttpRequest, body: web::Bytes) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    if !crate::auth::check_rate_limit(&auth.user_id, "blob-upload", 30, 3600) {
        return Err(AppError::RateLimited(
            "too many uploads — try again later".into(),
            Some(3600),
        ));
    }
    if body.is_empty() {
        return Err(AppError::BadRequest("empty upload".into()));
    }
    if body.len() > 20 * 1024 * 1024 {
        return Err(AppError::BadRequest("upload exceeds the 20 MiB cap".into()));
    }
    // Per-user quota: nothing in the backend ever reads blobs back, so without
    // a cap every upload is a permanent 20 MiB of server storage.
    let blobs = coll(&db, &req, "blobs");
    let existing = blobs
        .count_documents(mongodb::bson::doc! { "user_id": &auth.user_id })
        .await?;
    if existing >= 100 {
        return Err(AppError::BadRequest(
            "blob storage quota reached (100 uploads) — older blobs expire automatically".into(),
        ));
    }
    let id = new_id();
    let document = doc! {
        "_id": &id,
        "user_id": &auth.user_id,
        "product": ProductId::from_request(&req).as_str(),
        "size": body.len() as i64,
        "data": mongodb::bson::Binary {
            subtype: mongodb::bson::spec::BinarySubtype::Generic,
            bytes: body.to_vec(),
        },
        "created_at": mongodb::bson::DateTime::from_chrono(Utc::now()),
    };
    blobs.insert_one(document).await?;
    Ok(HttpResponse::Created().json(json!({
        "blob_id": id,
        "size": body.len(),
    })))
}

#[derive(serde::Deserialize)]
struct PromptBody {
    prompt: Option<String>,
    #[allow(dead_code)]
    model: Option<String>,
}

/// `POST /api/v1/prompt-suggestions` — turn a short idea into a restyling prompt.
///
/// Deliberately deterministic and offline: the backend has no LLM of its own,
/// so this is a curated expansion of the supplied idea into the prompt shapes
/// the restyling templates use, not an invented model call.
#[post("/prompt-suggestions")]
async fn prompt_suggestions(req: HttpRequest, body: web::Json<PromptBody>) -> AppResult<HttpResponse> {
    let idea: String = body
        .prompt
        .clone()
        .unwrap_or_default()
        .trim()
        .chars()
        .take(500)
        .collect();
    if idea.is_empty() {
        return Err(AppError::BadRequest("prompt is required".into()));
    }
    let suggestions = vec![
        format!("{idea}, cinematic lighting, shallow depth of field, 4k"),
        format!("{idea}, soft natural light, 35mm photograph, muted colors"),
        format!("{idea}, dramatic low-key lighting, film noir style"),
        format!("{idea}, vibrant neon accents, cyberpunk city background"),
        format!("{idea}, soft watercolor wash, visible brush strokes"),
    ];
    Ok(HttpResponse::Ok().json(json!({
        "suggestions": suggestions,
        "product": ProductId::from_request(&req).as_str(),
    })))
}

#[derive(serde::Deserialize)]
struct FeedbackBody {
    #[serde(rename = "generationId")]
    generation_id: Option<String>,
    feedback: Option<String>,
}

/// `PATCH /api/v1/generations/feedback` — thumbs up/down on a generation.
#[patch("/generations/feedback")]
async fn generation_feedback(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<FeedbackBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let id: String = body
        .generation_id
        .clone()
        .unwrap_or_default()
        .trim()
        .chars()
        .take(128)
        .collect();
    if id.is_empty() {
        return Err(AppError::BadRequest("generationId is required".into()));
    }
    let value = body.feedback.clone().unwrap_or_default().trim().to_lowercase();
    if !matches!(value.as_str(), "up" | "down" | "positive" | "negative") {
        return Err(AppError::BadRequest("feedback must be up/down/positive/negative".into()));
    }
    let positive = matches!(value.as_str(), "up" | "positive");
    let res = session_coll(&db, &req)
        .update_one(
            doc! { "_id": &id, "user_id": &auth.user_id },
            doc! { "$set": { "feedback_positive": positive, "feedback_at": mongodb::bson::DateTime::from_chrono(Utc::now()) } },
        )
        .await?;
    if res.matched_count == 0 {
        return Err(AppError::NotFound("generation not found".into()));
    }
    Ok(HttpResponse::Ok().json(json!({ "ok": true })))
}

#[derive(serde::Deserialize)]
struct TokenBody {
    #[serde(rename = "expiresIn")]
    expires_in: Option<i64>,
}

/// `POST /api/v1/client/tokens` — mint a programmatic API token for the caller.
///
/// Distinct from a realtime token: this is a long-lived, revocable credential
/// for server-to-server use, stored hashed at rest exactly like access keys.
#[post("/client/tokens")]
async fn client_token(db: web::Data<Db>, req: HttpRequest, body: web::Json<TokenBody>) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    if !crate::auth::check_rate_limit(&auth.user_id, "client-token", 30, 3600) {
        return Err(AppError::RateLimited(
            "too many client tokens created — try again later".into(),
            Some(3600),
        ));
    }
    let ttl = body.expires_in.unwrap_or(2_592_000).clamp(60, 31_536_000);
    let token = format!("lm-{}", crate::models::access_key::random_key_part());
    let hash = crate::routes::auth::hash_token_purpose(crate::routes::auth::CRED_CLIENT, &token);
    let id = new_id();
    let product = ProductId::from_request(&req);
    let document = doc! {
        "_id": &id,
        "user_id": &auth.user_id,
        "product": product.as_str(),
        "token_hash": hash,
        "expires_at": mongodb::bson::DateTime::from_chrono(Utc::now() + chrono::Duration::seconds(ttl)),
        "created_at": mongodb::bson::DateTime::from_chrono(Utc::now()),
        "revoked": false,
    };
    coll(&db, &req, "client_tokens").insert_one(document).await?;
    Ok(HttpResponse::Created().json(json!({
        "id": id,
        "token": token,
        "expires_in": ttl,
        "product": product.as_str(),
    })))
}

#[derive(serde::Deserialize)]
struct ContactBody {
    subject: Option<String>,
    message: Option<String>,
    company: Option<String>,
}

/// `POST /api/v1/contact` — a general contact request from an authenticated user.
#[post("/contact")]
async fn contact(db: web::Data<Db>, req: HttpRequest, body: web::Json<ContactBody>) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    if !crate::auth::check_rate_limit(&auth.user_id, "contact", 10, 3600) {
        return Err(AppError::RateLimited(
            "too many messages — try again later".into(),
            Some(3600),
        ));
    }
    let product = ProductId::from_request(&req);
    let subject: String = body
        .subject
        .clone()
        .unwrap_or_else(|| "General".into())
        .chars()
        .take(200)
        .collect();
    let message: String = body
        .message
        .clone()
        .unwrap_or_default()
        .trim()
        .chars()
        .take(4000)
        .collect();
    if message.is_empty() {
        return Err(AppError::BadRequest("message is required".into()));
    }
    let id = new_id();
    let document = doc! {
        "_id": &id,
        "user_id": &auth.user_id,
        "email": &auth.email,
        "product": product.as_str(),
        "subject": subject,
        "message": message,
        "kind": "general",
        "status": "open",
        "created_at": mongodb::bson::DateTime::from_chrono(Utc::now()),
    };
    coll(&db, &req, "support_tickets").insert_one(document).await?;
    Ok(HttpResponse::Created().json(json!({ "id": id })))
}

/// `POST /api/v1/contact/enterprise` — an enterprise/sales enquiry.
#[post("/contact/enterprise")]
async fn contact_enterprise(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<ContactBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    if !crate::auth::check_rate_limit(&auth.user_id, "contact", 10, 3600) {
        return Err(AppError::RateLimited(
            "too many messages — try again later".into(),
            Some(3600),
        ));
    }
    let product = ProductId::from_request(&req);
    let message: String = body
        .message
        .clone()
        .unwrap_or_default()
        .trim()
        .chars()
        .take(4000)
        .collect();
    if message.is_empty() {
        return Err(AppError::BadRequest("message is required".into()));
    }
    let id = new_id();
    let document = doc! {
        "_id": &id,
        "user_id": &auth.user_id,
        "email": &auth.email,
        "product": product.as_str(),
        "company": body.company.clone().unwrap_or_default().chars().take(200).collect::<String>(),
        "subject": body.subject.clone().unwrap_or_else(|| "Enterprise enquiry".into()).chars().take(200).collect::<String>(),
        "message": message,
        "kind": "enterprise",
        "status": "open",
        "created_at": mongodb::bson::DateTime::from_chrono(Utc::now()),
    };
    coll(&db, &req, "support_tickets").insert_one(document).await?;
    Ok(HttpResponse::Created().json(json!({ "id": id })))
}

/// `GET /api/v1/org/management-key` — the organisation management key for admins.
///
/// This is the same `ADMIN_SECRET` the admin routes already require, exposed to
/// the operator UI the way the bundle expects. Never returned to a normal user.
#[get("/org/management-key")]
async fn management_key(req: HttpRequest, cfg: web::Data<std::sync::Arc<crate::config::Config>>) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    // Only an admin may read this; a normal user gets 403, not the secret.
    let supplied = req
        .headers()
        .get("x-admin-secret")
        .and_then(|v| v.to_str().ok())
        .unwrap_or_default();
    let expected = cfg.admin_secret.as_deref().unwrap_or_default();
    // Compare the admin secret in constant time, matching every other admin
    // route: a plain `!=` leaks length and prefix information through timing.
    if expected.is_empty()
        || !bool::from(subtle::ConstantTimeEq::ct_eq(expected.as_bytes(), supplied.as_bytes()))
    {
        return Err(AppError::Forbidden("admin secret required".into()));
    }
    let _ = auth;
    Ok(HttpResponse::Ok().json(json!({
        "management_key": expected,
        "product": ProductId::from_request(&req).as_str(),
    })))
}

pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(blob_upload)
        .service(prompt_suggestions)
        .service(generation_feedback)
        .service(client_token)
        .service(contact)
        .service(contact_enterprise)
        .service(management_key);
}