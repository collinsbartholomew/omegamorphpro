use crate::auth::middleware::require_user;
use crate::routes::auth::{hash_token_purpose, CRED_CREDIT};
use crate::config::Config;
use crate::db::{new_id, Db};
use crate::error::{AppError, AppResult};
use crate::models::CreditLedgerEntry;
use crate::product::ProductId;
use actix_web::{get, post, web, HttpRequest, HttpResponse};
use chrono::Utc;
use futures_util::TryStreamExt;
use mongodb::bson::{doc, Document};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use serde_json::json;
use std::sync::Arc;

pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(balance)
        .service(ledger)
        .service(adjust_demo)
        .service(admin_add)
        .service(credits_keys_issue)
        .service(burn_credits);
}

#[get("/credits/balance")]
async fn balance(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let user = match product {
        ProductId::Secondary => {
            db.users_secondary()
                .find_one(doc! { "_id": &auth.user_id })
                .await?
                .ok_or_else(|| AppError::NotFound("user".into()))?
        }
        _ => {
            db.users()
                .find_one(doc! { "_id": &auth.user_id })
                .await?
                .ok_or_else(|| AppError::NotFound("user".into()))?
        }
    };
    Ok(HttpResponse::Ok().json(json!({
        "credit_balance": user.credit_balance,
        "bonus_balance": user.bonus_balance,
        "total": user.total_credits(),
        "credits": user.total_credits(),
        "product": product.as_str(),
        "plan": user.plan,
    })))
}

/// Admin credit add / total override (admin secret gated; product aware).
/// Also accepts a one-time manual `credit_key` (sold via Telegram/email).
#[derive(Deserialize)]
struct AdminAddBody {
    #[serde(default)]
    amount: Option<f64>,
    #[serde(default)]
    set_total: Option<f64>,
    #[serde(default)]
    admin_secret: Option<String>,
    #[serde(default)]
    user_email: Option<String>,
    #[serde(default)]
    credit_key: Option<String>,
}

fn credit_keys_coll(db: &Db, product: ProductId) -> mongodb::Collection<mongodb::bson::Document> {
    match product {
        ProductId::Secondary => db.credit_keys_secondary(),
        ProductId::LiveMorph => db.credit_keys(),
    }
}

fn admin_credit_mutation_allowed(cfg: &Config) -> bool {
    !cfg.is_production()
}

/// Finish an audit write after its balance mutation has already committed.
///
/// Returning an error here would tell an API client that the committed debit /
/// adjustment failed; a normal retry would then mutate the balance a second
/// time. The durable balance mutation is therefore authoritative and the
/// response stays successful while the audit gap is logged for reconciliation.
/// Duplicate audit rows are also successful no-ops.
pub async fn record_committed_audit<F, T, E>(operation: &str, write: F) -> bool
where
    F: std::future::Future<Output = Result<T, E>>,
    E: std::fmt::Display,
{
    match write.await {
        Ok(_) => true,
        Err(error) => {
            let detail = error.to_string();
            if detail.contains("E11000") || detail.contains("duplicate key") {
                return true;
            }
            tracing::error!(error = %detail, operation, "committed balance mutation is missing its audit row");
            false
        }
    }
}

#[post("/credits/add")]
async fn admin_add(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Json<AdminAddBody>,
) -> AppResult<HttpResponse> {
    let product = ProductId::from_request(&req);
    let ip = crate::auth::client_ip(&req);
    if !crate::auth::check_rate_limit(&ip, "credits-add", 10, 60) {
        return Err(AppError::RateLimited(
            "too many credit redemption attempts — try again in 60 seconds".into(), None));
    }

    // Manual credit-key redemption (no admin secret needed — the key is the credential).
    if let Some(ref key) = body.credit_key {
        let key = key.trim().to_uppercase();
        if key.is_empty() {
            return Err(AppError::BadRequest("credit_key is empty".into()));
        }
        let auth = require_user(&req)?;
        let (users_coll, ledger_coll) = match product {
            ProductId::Secondary => (db.users_secondary(), db.ledger_secondary()),
            _ => (db.users(), db.ledger()),
        };
        let user = users_coll
            .find_one(doc! { "_id": &auth.user_id })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?;
        let key_hash = hash_token_purpose(CRED_CREDIT, &key);
        let keys = credit_keys_coll(&db, product);
        let kd = keys
            .find_one(doc! { "key_hash": &key_hash, "product": product.as_str() })
            .await?
            .ok_or_else(|| AppError::Conflict(
                "credit key is invalid or has already been used".into(),
            ))?;
        let used = kd.get_bool("used").unwrap_or(false);
        let owner = kd.get_str("user_id").ok();
        if used && owner != Some(user.id.as_str()) {
            return Err(AppError::Conflict(
                "credit key is invalid or has already been used".into(),
            ));
        }
        if !used {
            // Atomic claim: a key can only be redeemed once, and only by the
            // product it was issued for.
            let claimed = keys
                .find_one_and_update(
                    doc! { "key_hash": &key_hash, "product": product.as_str(), "used": false },
                    doc! {
                        "$set": {
                            "used": true,
                            "user_id": &user.id,
                            "redeemed_at": Utc::now(),
                        }
                    },
                )
                .await?;
            if claimed.is_none() {
                return Err(AppError::Conflict(
                    "credit key is invalid or has already been used".into(),
                ));
            }
        }
        let credits = kd
            .get_f64("credits")
            .ok()
            .or_else(|| kd.get("credits").and_then(|b| match b {
                mongodb::bson::Bson::Int32(i) => Some(*i as f64),
                mongodb::bson::Bson::Int64(i) => Some(*i as f64),
                _ => None,
            }))
            .unwrap_or(0.0);
        if !credits.is_finite() || credits <= 0.0 {
            return Err(AppError::Internal("credit key has no balance".into()));
        }
        // Exactly-once credit anchored on the USER document: the key claim
        // above may succeed and the process crash before the increment — a
        // retry then resumes here (the key is owned by this user) and the
        // redeemed_credit_keys marker guarantees the increment lands once.
        use mongodb::options::{FindOneAndUpdateOptions, ReturnDocument};
        let updated = users_coll
            .find_one_and_update(
                doc! { "_id": &user.id, "redeemed_credit_keys": { "$ne": &key_hash } },
                doc! {
                    "$inc": { "credit_balance": credits },
                    "$push": { "redeemed_credit_keys": &key_hash },
                    "$set": { "updated_at": Utc::now() },
                },
            )
            .with_options(
                FindOneAndUpdateOptions::builder()
                    .return_document(ReturnDocument::After)
                    .build(),
            )
            .await?;
        let (fresh, already) = match updated {
            Some(u) => (u, false),
            None => {
                // Marker already present: this key was fully redeemed before
                // (not a crash-resume) — preserve the original 409 contract.
                return Err(AppError::Conflict(
                    "credit key is invalid or has already been used".into(),
                ));
            }
        };
        if let Err(e) = ledger_coll
            .insert_one(CreditLedgerEntry {
                id: new_id(),
                user_id: user.id.clone(),
                delta: credits,
                balance_after: fresh.total_credits(),
                kind: "credit_key".into(),
                // Store only the hash — a DB dump must not reveal redeemable keys.
                ref_id: Some(key_hash.clone()),
                note: Some("manual credit key redemption".into()),
                created_at: bson::DateTime::from_chrono(Utc::now()),
            })
            .await
        {
            if !e.to_string().contains("E11000") {
                tracing::warn!(error = %e, "credit-key ledger insert failed");
            }
        }
        return Ok(HttpResponse::Ok().json(json!({
            "ok": true,
            "already": already,
            "credits_added": if already { 0.0 } else { credits },
            "credit_balance": fresh.credit_balance,
            "bonus_balance": fresh.bonus_balance,
            "total": fresh.total_credits(),
            "balance": fresh.public_view(),
            "product": product.as_str(),
        })));
    }

    if !admin_credit_mutation_allowed(&cfg) {
        return Err(AppError::Forbidden(
            "admin credit mutations are disabled in production".into(),
        ));
    }
    if !crate::auth::check_rate_limit(&ip, "admin-secret", 5, 60) {
        return Err(AppError::RateLimited(
            "too many admin attempts — try again in 60 seconds".into(), None));
    }
    let expected = cfg.admin_secret.as_deref().unwrap_or("");
    let provided = body.admin_secret.as_deref().unwrap_or("");
    let authed = !expected.is_empty() && subtle::ConstantTimeEq::ct_eq(expected.as_bytes(), provided.as_bytes()).into();
    // Admin secret is ALWAYS required for credit mutations — the
    // allow_credits_adjust dev flag must never open an admin mint path.
    if !authed {
        return Err(AppError::Forbidden(
            "admin secret required for credit mutations".into(),
        ));
    }

    let (users_coll, ledger_coll) = match product {
        ProductId::Secondary => (db.users_secondary(), db.ledger_secondary()),
        _ => (db.users(), db.ledger()),
    };

    // Target user: explicit user_email or authenticated user.
    let target = if let Some(ref email) = body.user_email {
        users_coll
            .find_one(doc! { "email": email })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?
    } else {
        let auth = require_user(&req)?;
        users_coll
            .find_one(doc! { "_id": &auth.user_id })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?
    };

    if let Some(total) = body.set_total {
        // set_total is a TRUE set: a negative or non-finite value would push
        // bonus_balance/credit_balance negative via the $min/$max pipeline.
        if !total.is_finite() || total < 0.0 {
            return Err(AppError::BadRequest(
                "set_total must be a finite value >= 0".into(),
            ));
        }
    }

    for v in [body.amount, body.set_total].into_iter().flatten() {
        if !v.is_finite() || v.abs() > 1_000_000.0 {
            return Err(AppError::BadRequest(
                "amount/set_total must be finite and within ±1000000".into(),
            ));
        }
    }
    let (delta, label) = if let Some(total) = body.set_total {
        (total - target.total_credits(), "admin_set_total".to_string())
    } else if let Some(amount) = body.amount {
        (amount, "admin_add".to_string())
    } else {
        return Err(AppError::BadRequest(
            "send `amount` or `set_total`".into(),
        ));
    };

    use mongodb::options::{FindOneAndUpdateOptions, ReturnDocument};
    let mut fresh = target.clone();
    let mut ledger_delta = delta;
    if let Some(total) = body.set_total {
        // set_total is a true in-DB set, not a stale-delta $inc. Returning the
        // pre-image also gives the ledger the delta of THIS operation even if
        // the earlier target lookup was stale.
        let set_pipeline = vec![doc! {
            "$set": {
                "bonus_balance": { "$min": [{ "$ifNull": ["$bonus_balance", 0] }, total] },
                "credit_balance": { "$max": [{ "$subtract": [total, { "$ifNull": ["$bonus_balance", 0] }] }, 0.0] },
                "updated_at": Utc::now(),
            }
        }];
        let before = users_coll
            .find_one_and_update(doc! { "_id": &target.id }, set_pipeline)
            .with_options(
                FindOneAndUpdateOptions::builder()
                    .return_document(ReturnDocument::Before)
                    .build(),
            )
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?;
        ledger_delta = total - before.total_credits();
        fresh.bonus_balance = before.bonus_balance.min(total);
        fresh.credit_balance = (total - before.bonus_balance).max(0.0);
    } else if delta > 0.0 {
        fresh = users_coll
            .find_one_and_update(
                doc! { "_id": &target.id },
                doc! {
                    "$inc": { "credit_balance": delta },
                    "$set": { "updated_at": Utc::now() },
                },
            )
            .with_options(
                FindOneAndUpdateOptions::builder()
                    .return_document(ReturnDocument::After)
                    .build(),
            )
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?;
    } else if delta < 0.0 {
        // Atomic debit + split via a single aggregation-pipeline update:
        // bonus-first then credit, each clamped at zero. The returned document
        // is the exact post-image of this mutation, not a later stale read.
        let need = -delta;
        let filter = doc! {
            "_id": &target.id,
            "$expr": {
                "$gte": [
                    { "$add": [
                        { "$ifNull": ["$credit_balance", 0] },
                        { "$ifNull": ["$bonus_balance", 0] }
                    ]},
                    need
                ]
            }
        };
        let pipeline = vec![doc! {
            "$set": {
                "bonus_balance": {
                    "$max": [{ "$subtract": [{ "$ifNull": ["$bonus_balance", 0] }, need] }, 0.0]
                },
                "credit_balance": {
                    "$max": [
                        { "$subtract": [
                            { "$ifNull": ["$credit_balance", 0] },
                            { "$subtract": [need, { "$min": [{ "$ifNull": ["$bonus_balance", 0] }, need] }] }
                        ]},
                        0.0,
                    ]
                },
                "updated_at": Utc::now(),
            }
        }];
        fresh = users_coll
            .find_one_and_update(filter, pipeline)
            .with_options(
                FindOneAndUpdateOptions::builder()
                    .return_document(ReturnDocument::After)
                    .build(),
            )
            .await?
            .ok_or(AppError::InsufficientCredits)?;
    }

    let entry = CreditLedgerEntry {
        id: new_id(),
        user_id: target.id.clone(),
        delta: ledger_delta,
        balance_after: fresh.total_credits(),
        kind: label,
        ref_id: None,
        note: Some("admin operation".into()),
        created_at: bson::DateTime::from_chrono(Utc::now()),
    };
    record_committed_audit("admin credit mutation", async {
        ledger_coll.insert_one(&entry).await
    })
    .await;

    Ok(HttpResponse::Ok().json(json!({
        "ok": true,
        "credit_balance": fresh.credit_balance,
        "bonus_balance": fresh.bonus_balance,
        "total": fresh.total_credits(),
        "balance": fresh.public_view(),
        "product": product.as_str(),
    })))
}

/// Admin mints one-time manual credit keys (sold via Telegram/email). Secret gated.
#[derive(Deserialize)]
struct CreditKeyIssueBody {
    #[serde(default)]
    admin_secret: Option<String>,
    /// Credits each key carries (default 1000).
    #[serde(default)]
    credits: Option<f64>,
    /// Product to bind keys to (livemorph | secondary). Default from header.
    #[serde(default)]
    product: Option<String>,
    /// Number of keys to mint (default 1, max 100).
    #[serde(default)]
    count: Option<u32>,
}

#[post("/credits/keys/issue")]
async fn credits_keys_issue(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Json<CreditKeyIssueBody>,
) -> AppResult<HttpResponse> {
    let product = body
        .product
        .as_deref()
        .and_then(ProductId::parse)
        .unwrap_or_else(|| ProductId::from_request(&req));
    {
        let ip = crate::auth::client_ip(&req);
        if !crate::auth::check_rate_limit(&ip, "admin-secret", 5, 60) {
            return Err(AppError::RateLimited("too many admin attempts".into(), None));
        }
    }
    let expected = cfg.admin_secret.as_deref().unwrap_or("");
    let provided = body.admin_secret.as_deref().unwrap_or("");
    if expected.is_empty() || !bool::from(subtle::ConstantTimeEq::ct_eq(expected.as_bytes(), provided.as_bytes())) {
        return Err(AppError::Forbidden("admin secret required".into()));
    }
    if !body.credits.unwrap_or(1000.0).is_finite() {
        return Err(AppError::BadRequest("credits must be finite".into()));
    }
    let credits = body.credits.unwrap_or(1000.0).clamp(10.0, 500_000.0);
    let count = body.count.unwrap_or(1).clamp(1, 100);
    let coll = credit_keys_coll(&db, product);
    let mut keys = Vec::new();
    let mut docs = Vec::with_capacity(count as usize);
    for _ in 0..count {
        let key = crate::models::access_key::random_key_part();
        let full = format!("CK-{}-{}", key, crate::models::access_key::random_key_part());
        let doc = doc! {
            "_id": new_id(),
            "key_hash": hash_token_purpose(CRED_CREDIT, &full),
            "credits": credits,
            "product": product.as_str(),
            "used": false,
            "created_at": Utc::now(),
        };
        docs.push(doc);
        keys.push(full);
    }
    coll.insert_many(docs).await?;
    Ok(HttpResponse::Created().json(json!({
        "ok": true,
        "keys": keys,
        "credits": credits,
        "product": product.as_str(),
    })))
}

#[get("/credits/ledger")]
async fn ledger(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let opts = mongodb::options::FindOptions::builder()
        .sort(doc! { "created_at": -1 })
        .limit(50)
        .build();
    let ledger_coll = match product {
        ProductId::Secondary => db.ledger_secondary(),
        _ => db.ledger(),
    };
    let mut cursor = ledger_coll
        .find(doc! { "user_id": &auth.user_id })
        .with_options(opts)
        .await?;
    let mut items = Vec::new();
    while let Some(e) = cursor.try_next().await? {
        items.push(e);
    }
    Ok(HttpResponse::Ok().json(items))
}

/// Demo-only top-up for local testing (no payment provider).
/// Disable or protect in production behind admin role if needed.
#[derive(Deserialize)]
struct AdjustBody {
    amount: f64,
    note: Option<String>,
}

#[post("/credits/adjust")]
async fn adjust_demo(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Json<AdjustBody>,
) -> AppResult<HttpResponse> {
    if !cfg.allow_credits_adjust || cfg.is_production() {
        return Err(AppError::Forbidden(
            "credits adjust disabled in this environment".into(),
        ));
    }
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    if body.amount == 0.0 {
        return Err(AppError::BadRequest("amount must be non-zero".into()));
    }
    let amount = body.amount;
    if !amount.is_finite() {
        return Err(AppError::BadRequest("amount must be finite".into()));
    }
    let users_coll = match product {
        ProductId::Secondary => db.users_secondary(),
        _ => db.users(),
    };
    let ledger_coll = match product {
        ProductId::Secondary => db.ledger_secondary(),
        _ => db.ledger(),
    };
    let user = users_coll
        .find_one(doc! { "_id": &auth.user_id })
        .await?
        .ok_or_else(|| AppError::NotFound("user".into()))?;
    use mongodb::options::{FindOneAndUpdateOptions, ReturnDocument};
    let fresh = if amount > 0.0 {
        // Return the actual post-image. Computing `stale_user + amount` here
        // used to erase concurrent grants/burns from both the response and the
        // ledger's balance_after value.
        users_coll
            .find_one_and_update(
                doc! { "_id": &user.id },
                doc! {
                    "$inc": { "credit_balance": amount },
                    "$set": { "updated_at": Utc::now() },
                },
            )
            .with_options(
                FindOneAndUpdateOptions::builder()
                    .return_document(ReturnDocument::After)
                    .build(),
            )
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?
    } else {
        let need = -amount;
        let filter = doc! {
            "_id": &user.id,
            "$expr": {
                "$gte": [
                    { "$add": [
                        { "$ifNull": ["$credit_balance", 0] },
                        { "$ifNull": ["$bonus_balance", 0] }
                    ]},
                    need
                ]
            }
        };
        let pipeline = vec![doc! {
            "$set": {
                "bonus_balance": {
                    "$max": [{ "$subtract": [{ "$ifNull": ["$bonus_balance", 0] }, need] }, 0.0]
                },
                "credit_balance": {
                    "$max": [
                        { "$subtract": [
                            { "$ifNull": ["$credit_balance", 0] },
                            { "$subtract": [need, { "$min": [{ "$ifNull": ["$bonus_balance", 0] }, need] }] }
                        ]},
                        0.0,
                    ]
                },
                "updated_at": Utc::now(),
            }
        }];
        users_coll
            .find_one_and_update(filter, pipeline)
            .with_options(
                FindOneAndUpdateOptions::builder()
                    .return_document(ReturnDocument::After)
                    .build(),
            )
            .await?
            .ok_or(AppError::InsufficientCredits)?
    };
    let credit_balance = fresh.credit_balance;
    let bonus_balance = fresh.bonus_balance;
    let balance_after = fresh.total_credits();
    let entry = CreditLedgerEntry {
        id: new_id(),
        user_id: user.id.clone(),
        delta: amount,
        balance_after,
        kind: if body.amount > 0.0 {
            "purchase"
        } else {
            "adjustment"
        }
        .into(),
        ref_id: None,
        note: body.note.clone(),
        created_at: bson::DateTime::from_chrono(Utc::now()),
    };
    record_committed_audit("credit adjustment", async {
        ledger_coll.insert_one(&entry).await
    })
    .await;
    Ok(HttpResponse::Ok().json(json!({
        "credit_balance": credit_balance,
        "bonus_balance": bonus_balance,
        "total": balance_after,
    })))
}

/// Shared burn — used by Secondary client and any product session meter.
#[derive(Deserialize)]
struct BurnBody {
    #[serde(default)]
    amount: f64,
    #[serde(default)]
    reason: Option<String>,
    #[serde(default)]
    session_id: Option<String>,
    #[serde(default)]
    product: Option<String>,
}

/// Bind an idempotency key to the normalized amount and reason. Length-prefix
/// the optional reason so distinct request tuples cannot have ambiguous hashes.
pub fn burn_request_hash(amount: f64, reason: Option<&str>) -> String {
    let mut hash = Sha256::new();
    hash.update(b"livemorph-credit-burn-v1\0");
    hash.update(amount.to_bits().to_be_bytes());
    match reason {
        Some(reason) => {
            hash.update([1]);
            hash.update((reason.len() as u64).to_be_bytes());
            hash.update(reason.as_bytes());
        }
        None => hash.update([0]),
    }
    hex::encode(hash.finalize())
}

/// Session IDs are client-scoped, not globally unique. Namespace their ledger
/// refs by the authenticated account so the existing unique (ref_id, kind)
/// index cannot suppress another user's audit row. The byte-length prefix
/// keeps the encoding unambiguous even if an imported user ID contains ':'.
pub fn burn_ledger_ref_id(user_id: &str, session_id: &str) -> String {
    format!("burn:v1:{}:{}:{}", user_id.len(), user_id, session_id)
}

/// Resolve a previously stored burn without changing user state. Exact retries
/// return the original response, not the user's later balance. Changed requests
/// and unverifiable legacy session-only markers return HTTP 409 through the
/// normal AppError mapping; no matching stored burn returns `Ok(None)`.
pub fn burn_replay_response(
    user: Option<&Document>,
    session_id: &str,
    request_hash: &str,
) -> AppResult<Option<serde_json::Value>> {
    let Some(user) = user else {
        return Ok(None);
    };
    let receipt = user
        .get_array("burn_receipts")
        .ok()
        .and_then(|entries| {
            entries.iter().find_map(|entry| {
                let receipt = entry.as_document()?;
                (receipt.get_str("session_id").ok() == Some(session_id)).then_some(receipt)
            })
        });
    if let Some(receipt) = receipt {
        let stored_hash = receipt
            .get_str("request_hash")
            .map_err(|_| AppError::Internal("burn receipt has no request hash".into()))?;
        if stored_hash != request_hash {
            return Err(AppError::Conflict(
                "session_id was already used with a different burn request".into(),
            ));
        }
        let response = receipt
            .get_document("response")
            .map_err(|_| AppError::Internal("burn receipt has no original response".into()))?;
        let response = serde_json::to_value(response)
            .map_err(|e| AppError::Internal(format!("burn receipt response: {e}")))?;
        return Ok(Some(response));
    }
    let legacy_marker = user
        .get_array("burn_sessions")
        .map(|sessions| sessions.iter().any(|s| s.as_str() == Some(session_id)))
        .unwrap_or(false);
    if legacy_marker {
        return Err(AppError::Conflict(
            "session_id predates burn request binding; use a new session_id".into(),
        ));
    }
    Ok(None)
}

#[post("/credits/burn")]
async fn burn_credits(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<BurnBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    if !crate::auth::check_rate_limit(&auth.user_id, "credits-burn", 30, 60) {
        return Err(AppError::RateLimited("too many burn requests".into(), None));
    }
    let product = ProductId::from_request(&req);
    let amount = body.amount;
    // Minimum charge quantum: sub-quantum f64 burns would round back to an
    // unchanged balance while still appending ledger rows (free DB spam).
    if !amount.is_finite() || amount < 0.001 {
        return Err(AppError::BadRequest(
            "amount must be finite and >= 0.001 credits".into(),
        ));
    }
    if amount > 1_000_000.0 {
        return Err(AppError::BadRequest("amount too large".into()));
    }
    let reason = body
        .reason
        .as_deref()
        .or(body.product.as_deref())
        .map(|s| s.chars().take(256).collect::<String>());
    let session_id = body
        .session_id
        .as_deref()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .map(|s| s.chars().take(128).collect::<String>());
    let ledger_coll = match product {
        ProductId::Secondary => db.ledger_secondary(),
        _ => db.ledger(),
    };
    let users_coll = match product {
        ProductId::Secondary => db.users_secondary(),
        _ => db.users(),
    };
    let balance_filter = doc! {
        "_id": &auth.user_id,
        "$expr": {
            "$gte": [
                { "$add": [
                    { "$ifNull": ["$credit_balance", 0] },
                    { "$ifNull": ["$bonus_balance", 0] }
                ]},
                amount
            ]
        }
    };
    let new_bonus_balance = doc! {
        "$max": [
            { "$subtract": ["$bonus_balance", amount] },
            0.0,
        ]
    };
    let new_credit_balance = doc! {
        "$max": [
            {
                "$subtract": [
                    "$credit_balance",
                    {
                        "$subtract": [
                            amount,
                            { "$min": ["$bonus_balance", amount] },
                        ]
                    },
                ]
            },
            0.0,
        ]
    };
    let mut debit_stage = doc! {
        "bonus_balance": new_bonus_balance.clone(),
        "credit_balance": new_credit_balance.clone(),
        "updated_at": chrono::Utc::now(),
    };

    if let Some(sid) = session_id.clone() {
        let ledger_ref = burn_ledger_ref_id(&auth.user_id, &sid);
        // Exactly-once burn keyed by session_id + normalized request hash. The
        // user document anchors the debit, request binding, and original HTTP
        // response in one atomic write. A loser in a concurrent retry therefore
        // cannot debit before its hash is compared with the stored receipt.
        use mongodb::options::{FindOneAndUpdateOptions, ReturnDocument};
        let request_hash = burn_request_hash(amount, reason.as_deref());
        let original_response = doc! {
            "ok": true,
            "credit_balance": new_credit_balance.clone(),
            "bonus_balance": new_bonus_balance.clone(),
            "total": { "$add": [new_credit_balance.clone(), new_bonus_balance.clone()] },
            // Preserve User's serde default for legacy rows without `product`.
            "product": { "$ifNull": ["$product", "livemorph"] },
        };
        let receipt = doc! {
            "session_id": sid.clone(),
            "request_hash": &request_hash,
            "response": original_response,
            "created_at": chrono::Utc::now(),
        };
        let mut filter = balance_filter.clone();
        filter.insert("burn_sessions", doc! { "$ne": &sid });
        filter.insert("burn_receipts.session_id", doc! { "$ne": &sid });
        debit_stage.insert(
            "burn_sessions",
            doc! { "$concatArrays": [ { "$ifNull": ["$burn_sessions", []] }, [sid.clone()] ] },
        );
        debit_stage.insert(
            "burn_receipts",
            doc! { "$concatArrays": [ { "$ifNull": ["$burn_receipts", []] }, [receipt] ] },
        );
        let updated = users_coll
            .find_one_and_update(filter, vec![doc! { "$set": debit_stage }])
            .with_options(
                FindOneAndUpdateOptions::builder()
                    .return_document(ReturnDocument::After)
                    .build(),
            )
            .await?;
        let Some(fresh) = updated else {
            // No debit occurred. Return the stored original only when amount
            // and reason match; a changed request or an unverifiable legacy
            // marker is a 409, never a second debit or an insufficient-funds
            // response based on today's balance.
            let users_docs = match product {
                ProductId::Secondary => db.db_secondary.collection::<Document>("users"),
                ProductId::LiveMorph => db.db.collection::<Document>("users"),
            };
            let existing = users_docs
                .find_one(doc! {
                    "_id": &auth.user_id,
                    "$or": [
                        { "burn_receipts.session_id": &sid },
                        { "burn_sessions": &sid },
                    ],
                })
                .await?;
            if let Some(response) =
                burn_replay_response(existing.as_ref(), &sid, &request_hash)?
            {
                // The receipt is the committed mutation record. If the original
                // post-commit audit insert failed (including the historical
                // cross-account bare-session collision), repair that row without
                // touching balances. A legacy bare ref owned by THIS user also
                // satisfies the audit; a bare ref owned by another user does not.
                if let Some(balance_after) =
                    response.get("total").and_then(serde_json::Value::as_f64)
                {
                    let entry = crate::models::CreditLedgerEntry {
                        id: crate::db::new_id(),
                        user_id: auth.user_id.clone(),
                        delta: -amount,
                        balance_after,
                        kind: "burn".into(),
                        ref_id: Some(ledger_ref.clone()),
                        note: reason.clone(),
                        created_at: bson::DateTime::from_chrono(chrono::Utc::now()),
                    };
                    record_committed_audit("credit burn replay audit repair", async {
                        let existing = ledger_coll
                            .count_documents(doc! {
                                "user_id": &auth.user_id,
                                "kind": "burn",
                                "ref_id": { "$in": [&ledger_ref, &sid] },
                            })
                            .await?;
                        if existing == 0 {
                            ledger_coll.insert_one(&entry).await?;
                        }
                        Ok::<(), mongodb::error::Error>(())
                    })
                    .await;
                } else {
                    tracing::warn!(session_id = %sid, "burn receipt has no numeric total; audit repair skipped");
                }
                return Ok(HttpResponse::Ok().json(response));
            }
            return Err(AppError::InsufficientCredits);
        };
        let entry = crate::models::CreditLedgerEntry {
            id: crate::db::new_id(),
            user_id: auth.user_id.clone(),
            delta: -amount,
            balance_after: fresh.total_credits(),
            kind: "burn".into(),
            ref_id: Some(ledger_ref),
            note: reason,
            created_at: bson::DateTime::from_chrono(chrono::Utc::now()),
        };
        // Audit-only: a duplicate ledger row must never fail the (already
        // committed, exactly-once) debit.
        if let Err(e) = ledger_coll.insert_one(&entry).await {
            if !e.to_string().contains("E11000") {
                tracing::warn!(error = %e, "burn ledger insert failed");
            }
        }
        return Ok(HttpResponse::Ok().json(serde_json::json!({
            "ok": true,
            "credit_balance": fresh.credit_balance,
            "bonus_balance": fresh.bonus_balance,
            "total": fresh.total_credits(),
            "product": fresh.product,
        })));
    }

    // No idempotency key supplied: retain the legacy atomic-debit API, but use
    // its exact post-image for the response and never turn a post-commit audit
    // failure into an error that invites a second debit on retry.
    use mongodb::options::{FindOneAndUpdateOptions, ReturnDocument};
    let fresh = users_coll
        .find_one_and_update(balance_filter, vec![doc! { "$set": debit_stage }])
        .with_options(
            FindOneAndUpdateOptions::builder()
                .return_document(ReturnDocument::After)
                .build(),
        )
        .await?
        .ok_or(AppError::InsufficientCredits)?;
    let balance_after = fresh.total_credits();
    let entry = crate::models::CreditLedgerEntry {
        id: crate::db::new_id(),
        user_id: auth.user_id.clone(),
        delta: -amount,
        balance_after,
        kind: "burn".into(),
        ref_id: None,
        note: reason,
        created_at: bson::DateTime::from_chrono(chrono::Utc::now()),
    };
    record_committed_audit("credit burn without session id", async {
        ledger_coll.insert_one(&entry).await
    })
    .await;
    Ok(HttpResponse::Ok().json(serde_json::json!({
        "ok": true,
        "credit_balance": fresh.credit_balance,
        "bonus_balance": fresh.bonus_balance,
        "total": balance_after,
        "product": fresh.product,
    })))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn admin_credit_mutation_requires_nonproduction() {
        let mut cfg = crate::config::Config::from_env().expect("test env loads");
        cfg.rust_env = "production".into();
        assert!(!admin_credit_mutation_allowed(&cfg));
        cfg.rust_env = "development".into();
        assert!(admin_credit_mutation_allowed(&cfg));
    }

    #[test]
    fn burn_ledger_refs_are_unambiguous_and_account_scoped() {
        let first = burn_ledger_ref_id("user-a", "shared-session");
        assert_eq!(first, burn_ledger_ref_id("user-a", "shared-session"));
        assert_ne!(first, burn_ledger_ref_id("user-b", "shared-session"));
        assert_ne!(
            burn_ledger_ref_id("a", "b:c"),
            burn_ledger_ref_id("a:b", "c")
        );
    }
}
