//! Backend-issued realtime session tokens.
//!
//! The decart bundle calls `POST /api/realtime-token` before opening its
//! WebSocket. Our equivalent is `POST /api/v1/realtime/token`: an HS256 JWT
//! bound to the caller's product, with a short TTL, that the realtime proxy
//! accepts on the WS handshake exactly like a normal access token.
//!
//! This is deliberately NOT a fresh credential: it is the same `issue()` the
//! auth layer uses, so revocation, `aud` binding and `token_version` all still
//! apply. TTL is 15 minutes, matching the access-token default.

use crate::auth::jwt::issue_pair_for;
use crate::auth::middleware::require_user;
use crate::config::Config;
use crate::db::Db;
use crate::error::{AppError, AppResult};
use crate::product::ProductId;
use actix_web::{post, web, HttpRequest, HttpResponse};
use serde_json::json;
use std::sync::Arc;

#[post("/realtime/token")]
async fn realtime_token(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let user = match product {
        ProductId::Secondary => db.users_secondary(),
        ProductId::LiveMorph => db.users(),
    }
    .find_one(mongodb::bson::doc! { "_id": &auth.user_id })
    .await?
    .ok_or_else(|| AppError::NotFound("user".into()))?;

    let tokens = issue_pair_for(
        &cfg,
        &auth.user_id,
        &auth.email,
        product.as_str(),
        user.token_version,
    )?;
    Ok(HttpResponse::Ok().json(json!({
        "token": tokens.access_token,
        "expires_in": tokens.expires_in,
        "product": product.as_str(),
    })))
}
pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(realtime_token);
}
