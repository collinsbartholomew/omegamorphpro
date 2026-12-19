use crate::auth::jwt::decode_access;
use crate::config::Config;
use crate::db::{new_id, Db};
use crate::models::CreditLedgerEntry;
use actix_web::{web, HttpRequest, HttpResponse};
use chrono::Utc;
use futures_util::{SinkExt, StreamExt};
use mongodb::bson::{doc, Document};
use serde_json::{json, Value};
use std::sync::Arc;
use tokio::sync::{mpsc, watch};
use tokio_tungstenite::{connect_async, tungstenite::Message as WsMessage};
use tracing::{error, info, warn};

struct BudgetReservation {
    budget: ByteBudget,
    bytes: usize,
    committed: bool,
}

impl Drop for BudgetReservation {
    fn drop(&mut self) {
        if !self.committed {
            // select! drops a losing send future: always return its bytes.
            self.budget
                .used
                .fetch_sub(self.bytes, std::sync::atomic::Ordering::SeqCst);
        }
    }
}

#[derive(Clone)]
struct ByteBudget {
    used: Arc<std::sync::atomic::AtomicUsize>,
    cap: usize,
}

impl ByteBudget {
    fn new(cap: usize) -> Self {
        Self {
            used: Arc::new(std::sync::atomic::AtomicUsize::new(0)),
            cap,
        }
    }

    fn reserve(&self, bytes: usize) -> bool {
        let mut current = self.used.load(std::sync::atomic::Ordering::Acquire);
        loop {
            let Some(next) = current.checked_add(bytes) else {
                return false;
            };
            if next > self.cap {
                return false;
            }
            match self.used.compare_exchange_weak(
                current,
                next,
                std::sync::atomic::Ordering::AcqRel,
                std::sync::atomic::Ordering::Acquire,
            ) {
                Ok(_) => return true,
                Err(actual) => current = actual,
            }
        }
    }

    fn try_send_text(&self, tx: &mpsc::Sender<String>, text: String) -> Result<(), ()> {
        let bytes = text.len();
        if !self.reserve(bytes) {
            return Err(());
        }
        match tx.try_send(text) {
            Ok(()) => Ok(()),
            Err(_) => {
                self.used
                    .fetch_sub(bytes, std::sync::atomic::Ordering::SeqCst);
                Err(())
            }
        }
    }

    async fn send_text(&self, tx: &mpsc::Sender<String>, text: String) -> Result<(), ()> {
        let bytes = text.len();
        if !self.reserve(bytes) {
            return Err(());
        }
        let mut reservation = BudgetReservation {
            budget: self.clone(),
            bytes,
            committed: false,
        };
        match tx.send(text).await {
            Ok(()) => {
                // Queue ownership transferred to the receiver; do not release.
                reservation.committed = true;
                Ok(())
            }
            Err(_) => {
                reservation.committed = false;
                Err(())
            }
        }
    }

    async fn recv_text(&self, rx: &mut mpsc::Receiver<String>) -> Option<String> {
        let text = rx.recv().await?;
        self.used
            .fetch_sub(text.len(), std::sync::atomic::Ordering::SeqCst);
        Some(text)
    }

    fn try_recv_text(&self, rx: &mut mpsc::Receiver<String>) -> Option<String> {
        let text = rx.try_recv().ok()?;
        self.used
            .fetch_sub(text.len(), std::sync::atomic::Ordering::SeqCst);
        Some(text)
    }
}

/// Forward a signaling frame with a hard backpressure bound. `false` is a
/// terminal instruction for the proxy loop: continuing would acknowledge (and
/// bill) a session after silently losing SDP/ICE state.
async fn forward_signaling_frame(
    budget: &ByteBudget,
    tx: &mpsc::Sender<String>,
    text: String,
    wait: std::time::Duration,
) -> bool {
    matches!(
        tokio::time::timeout(wait, budget.send_text(tx, text)).await,
        Ok(Ok(()))
    )
}

const CLIENT_WRITE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(2);
const CLIENT_CLOSE_TIMEOUT: std::time::Duration = std::time::Duration::from_millis(250);
const CLIENT_DRAIN_TIMEOUT: std::time::Duration = std::time::Duration::from_millis(500);

async fn client_text(client: &mut actix_ws::Session, text: String, wait: std::time::Duration) -> bool {
    matches!(tokio::time::timeout(wait, client.text(text)).await, Ok(Ok(())))
}

async fn client_pong(client: &mut actix_ws::Session, payload: &[u8]) -> bool {
    matches!(
        tokio::time::timeout(CLIENT_WRITE_TIMEOUT, client.pong(payload)).await,
        Ok(Ok(()))
    )
}

async fn client_ping(client: &mut actix_ws::Session, payload: &[u8]) -> bool {
    matches!(
        tokio::time::timeout(CLIENT_WRITE_TIMEOUT, client.ping(payload)).await,
        Ok(Ok(()))
    )
}

const CLIENT_PING_INTERVAL: std::time::Duration = std::time::Duration::from_secs(30);
const CLIENT_SILENCE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(90);

/// Native Decart 0.3.3 does not originate transport heartbeats. The backend
/// therefore schedules its own bounded pings while EVERY inbound frame,
/// including the corresponding pong, advances the silence deadline.
struct ClientControlLiveness {
    last_activity: tokio::time::Instant,
    next_ping: tokio::time::Instant,
}

impl ClientControlLiveness {
    fn new(now: tokio::time::Instant) -> Self {
        Self {
            last_activity: now,
            next_ping: now + CLIENT_PING_INTERVAL,
        }
    }

    fn frame_received(&mut self, now: tokio::time::Instant) {
        self.last_activity = now;
    }

    fn ping_sent(&mut self, now: tokio::time::Instant) {
        self.next_ping = now + CLIENT_PING_INTERVAL;
    }

    fn silence_deadline(&self) -> tokio::time::Instant {
        self.last_activity + CLIENT_SILENCE_TIMEOUT
    }
}

#[derive(Default)]
struct PromptAckCorrelator {
    pending: std::sync::Mutex<std::collections::VecDeque<String>>,
}

impl PromptAckCorrelator {
    fn track(&self, prompt: &str) -> bool {
        const MAX_PENDING_PROMPT_ACKS: usize = 256;
        let mut pending = self
            .pending
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if pending.len() >= MAX_PENDING_PROMPT_ACKS {
            return false;
        }
        pending.push_back(prompt.to_string());
        true
    }

    /// Decart 0.3.3 `sendPrompt` matches `PromptAck && ack.prompt == text`.
    /// Provider ACKs may omit that field, so correlate them with the accepted
    /// client command before forwarding either a success or a validation error.
    /// Returns true only when the JSON event was changed.
    fn correlate(&self, ack: &mut Value) -> bool {
        if ack.get("type").and_then(Value::as_str) != Some("prompt_ack") {
            return false;
        }
        let supplied = ack
            .get("prompt")
            .and_then(Value::as_str)
            .map(str::to_string);
        let mut pending = self
            .pending
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(supplied) = supplied {
            // Consume a correlated provider ACK too, so it cannot be mistaken
            // for the answer to a later prompt that omitted the field.
            if let Some(position) = pending.iter().position(|prompt| prompt == &supplied) {
                pending.remove(position);
            }
            return false;
        }
        let Some(prompt) = pending.pop_front() else {
            return false;
        };
        drop(pending);
        if let Some(object) = ack.as_object_mut() {
            object.insert("prompt".into(), Value::String(prompt));
            return true;
        }
        false
    }
}

fn nonfatal_validation_event(
    message_type: Option<&str>,
    prompt: Option<&str>,
    code: &'static str,
) -> Value {
    // Decart 0.3.3 treats every type:error as a terminal WEBRTC_SERVER_ERROR.
    // Command validation is recoverable, so answer on the same ack channel the
    // pinned SDK already understands. Unknown/malformed commands use an ignored
    // nonfatal validation event rather than poisoning the whole control socket.
    let mut event = match message_type {
        Some("prompt") => json!({ "type": "prompt_ack", "success": false, "error": code }),
        Some("set_image") => json!({ "type": "set_image_ack", "success": false, "error": code }),
        _ => json!({ "type": "validation_ack", "success": false, "error": code }),
    };
    if message_type == Some("prompt") {
        if let Some(prompt) = prompt {
            event["prompt"] = Value::String(prompt.to_string());
        }
    }
    event
}

async fn next_client_frame<S, F, Fut>(
    stream: &mut S,
    liveness: &mut ClientControlLiveness,
    mut send_ping: F,
) -> Option<S::Item>
where
    S: futures_util::Stream + Unpin,
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = bool>,
{
    loop {
        let silence = tokio::time::sleep_until(liveness.silence_deadline());
        let ping = tokio::time::sleep_until(liveness.next_ping);
        tokio::pin!(silence);
        tokio::pin!(ping);
        tokio::select! {
            biased;
            frame = stream.next() => {
                liveness.frame_received(tokio::time::Instant::now());
                return frame;
            }
            _ = &mut ping => {
                if !send_ping().await {
                    return None;
                }
                liveness.ping_sent(tokio::time::Instant::now());
            }
            _ = &mut silence => return None,
        }
    }
}

pub struct LiveKitHandshake {
    pub user_id: String,
    pub product: crate::product::ProductId,
    pub intent_id: String,
    pub token_version: i64,
}

pub async fn claim_livekit_handshake(
    db: &Db,
    token: &str,
    model: Option<&str>,
) -> Result<LiveKitHandshake, actix_web::Error> {
    livekit_handshake(db, token, model, true).await
}

/// Read-only preview used to apply all handshake throttles before consuming a
/// one-time credential. The real atomic claim is repeated after throttling.
async fn preview_livekit_handshake(
    db: &Db,
    token: &str,
    model: Option<&str>,
) -> Result<LiveKitHandshake, actix_web::Error> {
    livekit_handshake(db, token, model, false).await
}

async fn livekit_handshake(
    db: &Db,
    token: &str,
    model: Option<&str>,
    consume: bool,
) -> Result<LiveKitHandshake, actix_web::Error> {
    let token_hash = crate::routes::auth::hash_token_purpose(crate::routes::auth::CRED_HANDSHAKE, token);
    for product in [crate::product::ProductId::LiveMorph, crate::product::ProductId::Secondary] {
        let mut filter = doc! {
            "handshake_token_hash": &token_hash,
            "handshake_expires_at": { "$gt": Utc::now() },
            "handshake_consumed_at": { "$exists": false },
            "status": "live",
        };
        if let Some(model) = model {
            filter.insert("model", model);
        }
        let sessions = session_coll(db, product);
        let row = if consume {
            sessions
                .find_one_and_update(
                    filter,
                    doc! { "$set": { "handshake_consumed_at": Utc::now() } },
                )
                .await
        } else {
            sessions.find_one(filter).await
        }
        .map_err(|e| {
            tracing::warn!(error = %e, "LiveKit handshake lookup failed");
            actix_web::error::ErrorInternalServerError("database error")
        })?;
        let Some(row) = row else {
            continue;
        };
        let user_id = row
            .get_str("user_id")
            .map_err(|_| actix_web::error::ErrorUnauthorized("invalid session intent"))?
            .to_string();
        let intent_id = row
            .get_str("_id")
            .map_err(|_| actix_web::error::ErrorUnauthorized("invalid session intent"))?
            .to_string();
        let users = match product {
            crate::product::ProductId::Secondary => db.users_secondary(),
            crate::product::ProductId::LiveMorph => db.users(),
        };
        let token_version = users
            .find_one(doc! { "_id": &user_id })
            .await
            .map_err(|e| {
                tracing::warn!(error = %e, "LiveKit handshake user lookup failed");
                actix_web::error::ErrorInternalServerError("database error")
            })?
            .ok_or_else(|| actix_web::error::ErrorUnauthorized("user not found"))?
            .token_version;
        return Ok(LiveKitHandshake {
            user_id,
            product,
            intent_id,
            token_version,
        });
    }
    Err(actix_web::error::ErrorUnauthorized(
        "invalid, expired, or already-used realtime credential",
    ))
}

fn livekit_claims(cfg: &Config, intent: &LiveKitHandshake) -> crate::auth::Claims {
    crate::auth::Claims {
        sub: intent.user_id.clone(),
        email: String::new(),
        typ: "access".into(),
        iss: cfg.jwt_issuer.clone(),
        exp: (Utc::now() + chrono::Duration::seconds(300)).timestamp(),
        iat: Utc::now().timestamp(),
        jti: new_id(),
        aud: Some(intent.product.as_str().to_string()),
        ver: intent.token_version,
    }
}

#[derive(Debug, Default, PartialEq, Eq)]
struct LiveKitProtocolAuth {
    credential: Option<String>,
    negotiate: Option<&'static str>,
}

/// Parse a credential carried as a WebSocket subprotocol. Supported forms are
/// `livemorph-auth.<credential>` (preferred), `api_key.<credential>` (SDK
/// compatibility), or a raw credential alongside the `livekit` marker. Only a
/// non-secret marker is ever selected in the server response.
fn parse_livekit_protocols(header: Option<&str>) -> Result<LiveKitProtocolAuth, &'static str> {
    let mut parsed = LiveKitProtocolAuth::default();
    for item in header.into_iter().flat_map(|value| value.split(',')) {
        let protocol = item.trim();
        if protocol.is_empty() {
            continue;
        }
        match protocol {
            "livekit" => {
                parsed.negotiate = Some("livekit");
                continue;
            }
            "livemorph.realtime" => {
                if parsed.negotiate.is_none() {
                    parsed.negotiate = Some("livemorph.realtime");
                }
                continue;
            }
            _ => {}
        }
        let credential = protocol
            .strip_prefix("livemorph-auth.")
            .or_else(|| protocol.strip_prefix("api_key."))
            .or_else(|| protocol.strip_prefix("bearer."))
            .unwrap_or(protocol);
        if credential.is_empty()
            || credential.len() > 512
            || !credential
                .bytes()
                .all(|byte| (33..=126).contains(&byte))
        {
            return Err("invalid realtime subprotocol credential");
        }
        if parsed
            .credential
            .as_deref()
            .map(|existing| existing != credential)
            .unwrap_or(false)
        {
            return Err("ambiguous realtime subprotocol credentials");
        }
        parsed.credential = Some(credential.to_string());
    }
    Ok(parsed)
}

/// Actix WebSocket entry — upgrades the HTTP request then runs the proxy loop.
pub async fn realtime_ws(
    req: HttpRequest,
    stream: web::Payload,
    cfg: web::Data<Arc<Config>>,
    db: web::Data<Db>,
) -> Result<HttpResponse, actix_web::Error> {
    // Query params
    let q = web::Query::<std::collections::HashMap<String, String>>::from_query(req.query_string())
        .map_err(|_| actix_web::error::ErrorBadRequest("bad query"))?;

    let model_req = q.get("model").map(|s| s.as_str());
    let model = cfg
        .resolve_model(model_req)
        .map_err(actix_web::error::ErrorBadRequest)?;
    let livekit_sdk_path = req.path().ends_with("/realtime/v1/stream");

    // All request-level availability/origin/IP gates run BEFORE a one-time
    // LiveKit credential is consumed or a realtime session slot is claimed.
    if !crate::auth::ratelimit::ws_origin_ok(&req, &cfg) {
        return Err(actix_web::error::ErrorForbidden(
            "cross-origin websocket rejected",
        ));
    }
    if crate::services::streaming::streaming_disabled_by_operator() {
        return Err(actix_web::error::ErrorServiceUnavailable(
            "streaming is temporarily unavailable",
        ));
    }
    let ip = crate::auth::client_ip(&req);
    if !crate::auth::check_rate_limit(&ip, "ws-realtime-ip", 40, 60) {
        return Err(actix_web::error::ErrorTooManyRequests(
            "too many realtime connections",
        ));
    }

    // Validate the real WS upgrade BEFORE any one-time credential is consumed.
    // Ordinary GETs and malformed handshakes fail here without touching Mongo.
    let (mut res, mut session, msg_stream) = actix_ws::handle(&req, stream)?;

    let mut negotiated_protocol = None;
    let (preview_claims, preview_product, preview_intent, livekit_credential) =
        if livekit_sdk_path {
            let protocol_auth = parse_livekit_protocols(
                req.headers()
                    .get(actix_web::http::header::SEC_WEBSOCKET_PROTOCOL)
                    .and_then(|value| value.to_str().ok()),
            )
            .map_err(actix_web::error::ErrorBadRequest)?;
            negotiated_protocol = protocol_auth.negotiate;
            let credential = protocol_auth
                .credential
                .or_else(|| {
                    // Decart C++ SDK 0.3.3 has no header hook: buildStreamUrl()
                    // unconditionally emits ?api_key= and SignalingChannel only
                    // appends user_agent. Keep that short-lived, single-use WSS
                    // credential path working in production; newer clients can
                    // use the header form above. Application access logs use %U
                    // (path only), and no request URI is logged by this handler.
                    q.get("api_key").cloned()
                })
                .ok_or_else(|| {
                    actix_web::error::ErrorUnauthorized("missing realtime credential")
                })?;
            // This read-only lookup supplies the rate-limit subject. It does
            // NOT consume the credential; the atomic claim happens below.
            let intent = preview_livekit_handshake(&db, &credential, model_req).await?;
            let claims = livekit_claims(&cfg, &intent);
            (claims, intent.product, Some(intent.intent_id), Some(credential))
        } else {
            // Prefer Authorization: Bearer (avoids JWT in logs/proxies); query token still accepted
            let token = req
                .headers()
                .get(actix_web::http::header::AUTHORIZATION)
                .and_then(|v| v.to_str().ok())
                .and_then(crate::auth::parse_bearer_token)
                // Query-string tokens land in access logs — header-only in production.
                .or_else(|| {
                    if cfg.is_production() {
                        None
                    } else {
                        q.get("token").cloned()
                    }
                })
                .ok_or_else(|| actix_web::error::ErrorUnauthorized("missing token"))?;
            let claims = decode_access(&cfg, &token).map_err(|e| {
                tracing::warn!(error = %e, "WS token decode failed");
                actix_web::error::ErrorUnauthorized("invalid token")
            })?;
            // Product binding: the WS product comes from the same headers as REST.
            // Require an explicit aud (matching the REST middleware) — an aud-less
            // token must not be accepted by any product's WS.
            let product = crate::product::ProductId::from_request(&req);
            let Some(aud) = &claims.aud else {
                return Err(actix_web::error::ErrorUnauthorized(
                    "token missing product binding",
                ));
            };
            if aud != product.as_str() {
                warn!(user = %claims.sub, aud = %aud, "cross-product realtime token rejected");
                return Err(actix_web::error::ErrorUnauthorized(
                    "token bound to another product",
                ));
            }
            (claims, product, q.get("session_id").cloned(), None)
        };

    // Apply the per-user limit after the read-only preview but BEFORE the
    // consuming claim. A throttled reconnect can therefore retry the same
    // credential after its Retry-After interval.
    let user_rate_key = format!("{}:{}", preview_claims.sub, ip);
    if !crate::auth::check_rate_limit(&user_rate_key, "ws-realtime", 20, 60) {
        return Err(actix_web::error::ErrorTooManyRequests(
            "too many realtime connections",
        ));
    }

    let (claims, product_hdr, intent_session_id) =
        (preview_claims, preview_product, preview_intent);

    // HD tier selection: client passes ?tier=hd or ?tier=standard (default).
    // The BILLED tier is overridden below from the server-side session-start
    // row, so a hand-crafted WS can't stream HD while being billed standard.
    let mut tier = q
        .get("tier")
        .map(|s| s.as_str())
        .unwrap_or("standard")
        .to_string();
    if tier != "hd" {
        tier = "standard".into();
    }

    // Credit gate — product-aware user store. Product resolution is shared with
    // every other route: X-Frontend-Id header first, then ?product=/?frontend_id=,
    // then default LiveMorph (same semantics as /api/v1/ws).
    let product = product_hdr;
    let user = match product {
        crate::product::ProductId::Secondary => db
            .users_secondary()
            .find_one(doc! { "_id": &claims.sub })
            .await
            .map_err(|e| {
                tracing::error!(error = %e, "db error");
                actix_web::error::ErrorInternalServerError("database error")
            })?
            .ok_or_else(|| actix_web::error::ErrorUnauthorized("user not found"))?,
        crate::product::ProductId::LiveMorph => db
            .users()
            .find_one(doc! { "_id": &claims.sub })
            .await
            .map_err(|e| {
                tracing::error!(error = %e, "db error");
                actix_web::error::ErrorInternalServerError("database error")
            })?
            .ok_or_else(|| actix_web::error::ErrorUnauthorized("user not found"))?,
    };

    if !user.is_active || user.token_version != claims.ver {
        return Err(actix_web::error::ErrorUnauthorized("token revoked"));
    }
    // Bind the billed tier to the EXACT REST session-start intent when the
    // client supplies session_id. Older clients get a short-window fallback;
    // an arbitrary older "live" row can no longer change this stream's tier.
    let intent_tier = if let Some(intent_id) = intent_session_id.as_ref() {
        let row = session_coll(&db, product)
            .find_one(doc! {
                "_id": intent_id,
                "user_id": &claims.sub,
                "status": "live",
            })
            .await
            .map_err(|e| {
                tracing::error!(error = %e, "session intent lookup failed");
                actix_web::error::ErrorInternalServerError("database error")
            })?
            .ok_or_else(|| actix_web::error::ErrorBadRequest("unknown session intent"))?;
        row.get_str("tier").ok().map(str::to_string)
    } else {
        let recent = Utc::now() - chrono::Duration::seconds(60);
        session_coll(&db, product)
            .find_one(doc! {
                "user_id": &claims.sub,
                "status": "live",
                "started_at": { "$gte": recent },
            })
            .with_options(
                mongodb::options::FindOneOptions::builder()
                    .sort(doc! { "started_at": -1 })
                    .build(),
            )
            .await
            .map_err(|e| {
                tracing::error!(error = %e, "recent session intent lookup failed");
                actix_web::error::ErrorInternalServerError("database error")
            })?
            .and_then(|row| row.get_str("tier").ok().map(str::to_string))
    };
    let requested_tier = intent_tier.unwrap_or(tier);
    // HD is a request that requires entitlement. An HD-entitled user choosing
    // standard pays the standard rate; a non-entitled user requesting HD is
    // rejected instead of silently receiving HD service or an HD surcharge.
    if requested_tier == "hd" && !user.hd_entitled() {
        return Err(actix_web::error::ErrorForbidden(
            "HD tier requires an eligible paid plan",
        ));
    }
    tier = if requested_tier == "hd" {
        "hd".into()
    } else {
        "standard".into()
    };
    let tier_multiplier = if tier == "hd" {
        cfg.hd_credit_multiplier
    } else {
        1.0
    };
    if !crate::routes::streaming::admission_credits_sufficient(
        user.total_credits(),
        &cfg,
        &tier,
    ) {
        return Err(actix_web::error::ErrorPaymentRequired(
            "insufficient credits for first billing tick",
        ));
    }

    // Concurrent session limit (edge case: double-start from two windows).
    // Counts in the product's own session store so Secondary sessions are
    // never counted against LiveMorph (and vice versa).
    //
    // IMPORTANT: clients call REST /streaming/session-start first (which stamps
    // a "live" intent row) and then connect here — ONE logical session, two
    // rows. Counting "live" would self-collide with our own REST row, so only
    // rows that actually own a Decart stream ("connecting"/"generating") count.
    let session_id = new_id();
    // Session record is written to the product's own DB (LM vs secondary isolation).
    let session_doc = doc! {
        "_id": &session_id,
        "user_id": &claims.sub,
        "model": &model,
        "intent_id": intent_session_id.clone(),
        "decart_session_id": None::<String>,
        "status": "connecting",
        // Slot ownership is committed separately from row creation, so an
        // unclaimed/failed handshake can never release another session's slot.
        "slot_claimed": false,
        "started_at": Utc::now(),
        "last_activity_at": bson::DateTime::from_chrono(Utc::now()),
        "ended_at": None::<bson::DateTime>,
        "generation_seconds": 0.0_f64,
        "credits_charged": 0.0_f64,
        "end_reason": None::<String>,
        "prompt": None::<String>,
        "character_id": None::<String>,
        "tier": tier,
        "tier_multiplier": tier_multiplier,
        "product": product.as_str(),
        "instance_id": crate::INSTANCE_ID.as_str(),
    };
    // Insert the session row BEFORE claiming the slot: a concurrent connect's
    // liveness probe must be able to see this row. Claiming first left a window
    // where another connection could mistake an in-flight claim for a stale
    // counter and zero it, letting two connections hold one slot.
    if let Err(e) = session_coll(&db, product).insert_one(&session_doc).await {
        // Never echo the Mongo error text to the client — log it server-side.
        tracing::error!(error = %e, session = %session_id, "session row insert failed");
        return Err(actix_web::error::ErrorInternalServerError("internal error"));
    }

    // Atomic session claim on the user doc: a single conditional $inc lets
    // exactly one racing connection win the slot. The loser sees the winner's
    // freshly-inserted row in the probe below and is rejected cleanly.
    if cfg.max_concurrent_sessions > 0 {
        let users = match product {
            crate::product::ProductId::Secondary => db.users_secondary(),
            crate::product::ProductId::LiveMorph => db.users(),
        };
        let mut claimed = crate::routes::streaming::claim_session_slot(
            &users,
            &claims.sub,
            cfg.max_concurrent_sessions as i64,
        )
        .await
        .map_err(|e| {
            tracing::warn!(error = %e, "WS session claim failed");
            actix_web::error::ErrorInternalServerError("internal error")
        })?;
        if claimed.matched_count == 0 {
            // Reconnect race: the counter may be stale (the previous session's
            // slot was never released even though its row is ended). The counter
            // is only provably stale if NO other session row owns a Decart stream
            // ("connecting"/"generating" — "live" REST intent rows never own a
            // slot). Exclude our own just-inserted row, and fail closed on a
            // probe error instead of guessing and clobbering a live claim.
            let live_rows = match session_coll(&db, product)
                .count_documents(doc! {
                    "user_id": &claims.sub,
                    "_id": { "$ne": &session_id },
                    "status": { "$in": ["connecting", "generating"] },
                })
                .await
            {
                Ok(n) => n,
                Err(e) => {
                    tracing::warn!(error = %e, "WS session liveness probe failed — rejecting");
                    let _ = session_coll(&db, product)
                        .update_one(
                            doc! { "_id": &session_id },
                            doc! { "$set": { "status": "ended", "ended_at": Utc::now(), "end_reason": "probe_error" } },
                        )
                        .await;
                    return Err(actix_web::error::ErrorTooManyRequests(
                        "maximum concurrent morph sessions reached",
                    ));
                }
            };
            if live_rows == 0 {
                // No other row owns a slot, so the counter is stale (the prior
                // holder's row is already ended). Do NOT zero the counter
                // unconditionally: in the window where the prior holder flipped
                // its row to "ended" but has not yet released its slot, a
                // `$set: 0` would clobber that pending release and later
                // double-decrement, over-admitting past MAX_CONCURRENT_SESSIONS.
                // Instead retry the conditional claim briefly — the legitimate
                // holder releases within milliseconds of flipping its row, so
                // the claim wins without clobbering. (A holder that died without
                // releasing is healed by the startup reset / reaper.)
                for attempt in 0..5u32 {
                    claimed = crate::routes::streaming::claim_session_slot(
                        &users,
                        &claims.sub,
                        cfg.max_concurrent_sessions as i64,
                    )
                    .await
                    .map_err(|e| {
                        tracing::warn!(error = %e, "WS session reclaim failed");
                        actix_web::error::ErrorInternalServerError("internal error")
                    })?;
                    if claimed.matched_count > 0 {
                        break;
                    }
                    if attempt < 4 {
                        tokio::time::sleep(std::time::Duration::from_millis(50u64 << attempt))
                            .await;
                    }
                }
            }
        }
        if claimed.matched_count == 0 {
            // Slot genuinely held by another live session: end our row WITHOUT
            // releasing a slot (we never claimed one) and reject.
            let _ = session_coll(&db, product)
                .update_one(
                    doc! { "_id": &session_id },
                    doc! { "$set": { "status": "ended", "ended_at": Utc::now(), "end_reason": "concurrent_limit" } },
                )
                .await;
            return Err(actix_web::error::ErrorTooManyRequests(
                "maximum concurrent morph sessions reached",
            ));
        }
        // Commit slot ownership only AFTER the conditional claim succeeds.
        // If this write fails, undo the counter increment and reject instead
        // of creating an unowned slot that a later release could double-count.
        let commit = crate::routes::streaming::commit_connecting_slot(
            &session_coll(&db, product),
            &claims.sub,
            &session_id,
        )
        .await;
        if !matches!(&commit, Ok(true)) {
            match &commit {
                Err(e) => tracing::error!(error = %e, "slot ownership commit failed — rolling back claim"),
                Ok(_) => tracing::warn!(session = %session_id, "session ended before slot commit — rolling back claim"),
            }
            let _ = users
                .update_one(
                    doc! { "_id": &claims.sub },
                    vec![doc! { "$set": { "active_sessions": { "$max": [
                        { "$subtract": [{ "$ifNull": ["$active_sessions", 0] }, 1] }, 0
                    ] } } }],
                )
                .await;
            let _ = session_coll(&db, product)
                .update_one(
                    doc! { "_id": &session_id, "status": "connecting" },
                    doc! { "$set": { "status": "ended", "ended_at": Utc::now(), "end_reason": "claim_commit_failed" } },
                )
                .await;
            return match commit {
                Err(_) => Err(actix_web::error::ErrorInternalServerError("internal error")),
                Ok(_) => Err(actix_web::error::ErrorConflict(
                    "session ended before realtime registration",
                )),
            };
        }
    }

    // Consume the one-time credential only after every pre-execution gate has
    // passed. Credit, tier, intent and concurrency failures therefore leave it
    // available for a corrected retry. Concurrent valid upgrades still have a
    // single atomic winner here.
    if let Some(credential) = livekit_credential {
        let claimed_intent = match claim_livekit_handshake(&db, &credential, model_req).await {
            Ok(intent) => intent,
            Err(error) => {
                mark_session_ended(&db, &claims.sub, &session_id, "handshake_claim_failed", product).await;
                return Err(error);
            }
        };
        if claimed_intent.user_id != claims.sub
            || claimed_intent.product != product
            || Some(claimed_intent.intent_id.as_str()) != intent_session_id.as_deref()
            || claimed_intent.token_version != claims.ver
        {
            mark_session_ended(&db, &claims.sub, &session_id, "handshake_identity_changed", product).await;
            return Err(actix_web::error::ErrorUnauthorized(
                "realtime credential changed during handshake; retry",
            ));
        }
    }

    info!(
        user_id = %claims.sub,
        session = %session_id,
        %model,
        "realtime WS accepting client"
    );

    // The upgrade was validated before credential/session claims above.
    if let Some(protocol) = negotiated_protocol {
        // Negotiate only the public marker, never the credential-bearing
        // subprotocol (which would reflect the secret into response logs).
        res.headers_mut().insert(
            actix_web::http::header::SEC_WEBSOCKET_PROTOCOL,
            actix_web::http::header::HeaderValue::from_static(protocol),
        );
    }
    // Raise the per-frame cap to MAX_BODY_BYTES (actix-ws defaults to 64 KiB,
    // which would kill the session on a large set_image) and aggregate
    // continuation frames so fragmented messages are reassembled.
    let max_frame = cfg.max_body_bytes;
    let mut msg_stream = msg_stream
        .max_frame_size(max_frame)
        .aggregate_continuations()
        .max_continuation_size(max_frame);

    let cfg = cfg.clone();
    let db = db.clone();
    let user_id = claims.sub.clone();
    let product_for_bill = product;
    let tasks = req.app_data::<web::Data<ProxyTasks>>().cloned();
    // Register the session clone BEFORE the task moves `session`.
    let session_for_registry = session.clone();
    let tasks_for_task = tasks.clone();
    let (stop_tx, stop_rx) = watch::channel(false);
    if let Some(tasks) = &tasks {
        if !tasks.register(session_id.clone(), session_for_registry, stop_tx.clone()) {
            mark_session_ended(&db, &claims.sub, &session_id, "server_capacity", product).await;
            let _ = tokio::time::timeout(
                CLIENT_CLOSE_TIMEOUT,
                session.close(Some(actix_ws::CloseReason {
                    code: actix_ws::CloseCode::Policy,
                    description: Some("server session capacity reached".into()),
                })),
            )
            .await;
            return Ok(res);
        }
    }

    let registration_live = crate::routes::streaming::registration_is_live(
        &session_coll(&db, product),
        &claims.sub,
        &session_id,
        intent_session_id.as_deref(),
    )
    .await
    .unwrap_or(false);
    if !registration_live {
        if let Some(tasks) = &tasks {
            tasks.close_session(&session_id).await;
        }
        mark_session_ended(&db, &claims.sub, &session_id, "registration_ended", product).await;
        let _ = tokio::time::timeout(
            std::time::Duration::from_millis(250),
            session.close(Some(actix_ws::CloseReason {
                code: actix_ws::CloseCode::Policy,
                description: Some("session ended during registration".into()),
            })),
        )
        .await;
        return Ok(res);
    }

    let _handle = actix_web::rt::spawn(async move {
        // Keep one sender alive even when no registry is installed (unit/loopback
        // apps); a closed control channel is treated as a stop request.
        let _stop_tx = stop_tx;
        let ctx = ProxySessionCtx {
            user_id: &user_id,
            session_id: &session_id,
            model: &model,
            product: product_for_bill,
            tier_multiplier,
            token_version: claims.ver,
            intent_id: intent_session_id,
        };
        let proxy_result =
            run_proxy(&cfg, &db, ctx, &mut session, &mut msg_stream, stop_rx).await;
        let reason = match &proxy_result {
            Ok(()) => "client_or_upstream_closed",
            Err(e) => {
                warn!(error = %e, session = %session_id, "proxy ended with error");
                let _ = client_text(
                    &mut session,
                    json!({ "type": "error", "error": "proxy_error" }).to_string(),
                    CLIENT_CLOSE_TIMEOUT,
                )
                .await;
                "error"
            }
        };
        mark_session_ended(&db, &user_id, &session_id, reason, product_for_bill).await;
        // Drop the registry entry now that the task is ending — otherwise the
        // registry leaks one handle per WS connection for the process lifetime.
        if let Some(t) = &tasks_for_task {
            t.unregister(&session_id);
        }

        let _ = tokio::time::timeout(
            CLIENT_CLOSE_TIMEOUT,
            session.close(Some(actix_ws::CloseReason {
                code: actix_ws::CloseCode::Normal,
                description: Some(reason.to_string()),
            })),
        )
        .await;
    });
    // (session was registered above, before the move into the task)

    Ok(res)
}

/// Immutable per-connection metadata passed through the proxy loop.
struct ProxySessionCtx<'a> {
    user_id: &'a str,
    session_id: &'a str,
    model: &'a str,
    product: crate::product::ProductId,
    tier_multiplier: f64,
    token_version: i64,
    intent_id: Option<String>,
}

/// Registry of live realtime proxy sessions so shutdown can close them with a
/// coded frame (1001 GoingAway) and let each task run its billing tail +
/// mark_session_ended before the process exits.
struct RegisteredProxy {
    session_id: String,
    session: Option<actix_ws::Session>,
    stop: watch::Sender<bool>,
}

#[derive(Default)]
pub struct ProxyTasks {
    sessions: std::sync::Mutex<Vec<RegisteredProxy>>,
}

impl ProxyTasks {
    pub fn register(
        &self,
        session_id: String,
        session: actix_ws::Session,
        stop: watch::Sender<bool>,
    ) -> bool {
        const MAX_PROXY_SESSIONS: usize = 1024;
        if let Ok(mut sessions) = self.sessions.lock() {
            // Hard resource bound: a reconnect loop cannot grow the registry
            // without limit. The caller closes the rejected socket and row.
            if sessions.len() >= MAX_PROXY_SESSIONS {
                return false;
            }
            sessions.push(RegisteredProxy {
                session_id,
                session: Some(session),
                stop,
            });
            return true;
        }
        false
    }

    /// Register only the cancellation half of a session. This is useful for
    /// loopback lifecycle tests that do not construct an Actix socket actor.
    #[doc(hidden)]
    pub fn register_stop_only(&self, session_id: &str, stop: watch::Sender<bool>) {
        // Never panic on a poisoned registry lock: a poisoned mutex here just
        // means a proxy task unwound mid-registration; recover the guard like
        // every other accessor in this module instead of wedging the caller.
        let mut sessions = self
            .sessions
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        sessions.push(RegisteredProxy {
            session_id: session_id.into(),
            session: None,
            stop,
        });
    }

    /// Stop the proxy task first, then close its socket with a bounded wait.
    /// The watch signal interrupts upstream dial/read and billing immediately;
    /// socket backpressure cannot hold the REST /streaming/end response open.
    pub async fn close_session(&self, session_id: &str) {
        let taken = match self.sessions.lock() {
            Ok(mut sessions) => sessions
                .iter()
                .position(|entry| entry.session_id == session_id)
                .map(|index| sessions.remove(index)),
            Err(_) => None,
        };
        if let Some(entry) = taken {
            let _ = entry.stop.send(true);
            if let Some(session) = entry.session {
                let _ = tokio::time::timeout(
                    std::time::Duration::from_millis(250),
                    session.close(Some(actix_ws::CloseReason {
                        code: actix_ws::CloseCode::Normal,
                        description: Some("session ended".into()),
                    })),
                )
                .await;
            }
        }
    }
    /// Remove a session from the registry (called when its proxy task ends
    /// for ANY reason — otherwise the registry leaks one handle per connection
    /// for the life of the process).
    pub fn unregister(&self, session_id: &str) {
        if let Ok(mut sessions) = self.sessions.lock() {
            sessions.retain(|entry| entry.session_id != session_id);
        }
    }
    pub async fn close_all(&self) {
        let sessions = match self.sessions.lock() {
            Ok(mut sessions) => std::mem::take(&mut *sessions),
            Err(_) => return,
        };
        for entry in &sessions {
            let _ = entry.stop.send(true);
        }
        for entry in sessions {
            if let Some(session) = entry.session {
                let _ = tokio::time::timeout(
                    std::time::Duration::from_millis(250),
                    session.close(Some(actix_ws::CloseReason {
                        code: actix_ws::CloseCode::Away,
                        description: Some("server shutdown".into()),
                    })),
                )
                .await;
            }
        }
    }
}

/// Product-aware session collection (LiveMorph `morph_sessions` | Secondary `sessions`).
fn session_coll(db: &Db, product: crate::product::ProductId) -> mongodb::Collection<Document> {
    match product {
        crate::product::ProductId::Secondary => db.sessions_secondary(),
        crate::product::ProductId::LiveMorph => db.db.collection("morph_sessions"),
    }
}

/// Provider events may race a REST end on another replica. Promote only a row
/// that is still active; otherwise the late event would resurrect `ended` back
/// to `generating` and the periodic revocation check would wrongly continue.
/// A false result is a terminal signal to the upstream forwarding loop.
#[doc(hidden)]
pub async fn note_upstream_generation(
    db: &Db,
    product: crate::product::ProductId,
    session_id: &str,
    decart_session_id: Option<&str>,
) -> Result<bool, mongodb::error::Error> {
    let mut set = doc! { "status": "generating" };
    if let Some(decart_session_id) = decart_session_id {
        set.insert("decart_session_id", decart_session_id);
    }
    let updated = session_coll(db, product)
        .update_one(
            doc! {
                "_id": session_id,
                "status": { "$in": ["connecting", "generating"] },
            },
            doc! { "$set": set },
        )
        .await?;
    Ok(updated.matched_count > 0)
}

async fn previous_billing_watermark(
    db: &Db,
    product: crate::product::ProductId,
    user_id: &str,
    current_session_id: &str,
    decart_session_id: &str,
) -> Option<f64> {
    // A Decart room identifier is not a user identity. Without the owner
    // predicate, another user's watermark could suppress this user's charges.
    let previous = session_coll(db, product)
        .find_one(doc! {
            "decart_session_id": decart_session_id,
            "user_id": user_id,
            "_id": { "$ne": current_session_id },
        })
        .with_options(
            mongodb::options::FindOneOptions::builder()
                .sort(doc! { "started_at": -1 })
                .build(),
        )
        .await
        .ok()
        .flatten()?;
    previous
        .get_f64("billed_watermark")
        .ok()
        .or_else(|| previous.get_f64("generation_seconds").ok())
        .filter(|seconds| seconds.is_finite())
}

async fn wait_for_stop(stop: &mut watch::Receiver<bool>) {
    if *stop.borrow() {
        return;
    }
    while stop.changed().await.is_ok() {
        if *stop.borrow_and_update() {
            return;
        }
    }
    // A dropped control plane must fail closed rather than leave an orphaned
    // billable upstream session behind.
}

async fn run_proxy(
    cfg: &Config,
    db: &Db,
    ctx: ProxySessionCtx<'_>,
    client: &mut actix_ws::Session,
    client_stream: &mut actix_ws::AggregatedMessageStream,
    mut stop: watch::Receiver<bool>,
) -> anyhow::Result<()> {
    let ProxySessionCtx {
        user_id,
        session_id,
        model,
        product,
        tier_multiplier,
        token_version,
        intent_id,
    } = ctx;
    // Clone session handles up front so protocol ping/pong writes do not hold
    // a borrow on `client` across the proxy's async branches.
    let mut session_ping = client.clone();
    let session_keepalive = client.clone();
    // API key must be query-encoded (keys can contain + / =)
    let upstream_url = format!(
        "{}?api_key={}&model={}",
        cfg.decart_signaling_url.trim_end_matches('/'),
        urlencoding::encode(&cfg.decart_api_key),
        urlencoding::encode(model)
    );
    // Never log the full URL: tungstenite error variants can embed the request
    // URI, which carries ?api_key=… — strip the query for any log output.
    let upstream_log = upstream_url
        .split('?')
        .next()
        .unwrap_or(&upstream_url)
        .to_string();

    // Bound the upstream dial: while it hangs the claimed slot is held with no
    // stream and no billing (and client Pings keep the 90s silence break from
    // firing), so an unbounded connect would self-lock the user out with 429s.
    info!(session = %session_id, "run_proxy: connecting to decart upstream");
    let connected = tokio::select! {
        biased;
        _ = wait_for_stop(&mut stop) => return Ok(()),
        result = tokio::time::timeout(
            std::time::Duration::from_secs(15),
            connect_async(&upstream_url),
        ) => result,
    };
    let (upstream, _) = connected
        .map_err(|_| {
            error!(session = %session_id, "decart upstream connect timed out after 15s");
            std::io::Error::new(std::io::ErrorKind::TimedOut, "upstream connect timed out")
        })?
        .inspect_err(|e| {
            // Log only the error KIND plus the query-stripped URL — never the raw
            // Display, which can contain the api_key query parameter.
            let kind = match e {
                tokio_tungstenite::tungstenite::Error::Io(ioe) => format!("io:{:?}", ioe.kind()),
                other => format!("{:?}", std::mem::discriminant(other)),
            };
            error!(session = %session_id, url = %upstream_log, error_kind = %kind, "decart upstream connect failed");
        })?;
    info!(session = %session_id, "run_proxy: decart upstream connected");
    let (mut up_write, mut up_read) = upstream.split();

    // Message count alone is not a memory bound: each queue is also capped at
    // 4 request bodies, so stalled peers cannot accumulate unbounded strings.
    let budget_up = ByteBudget::new(cfg.max_body_bytes.saturating_mul(4));
    let budget_client = ByteBudget::new(cfg.max_body_bytes.saturating_mul(4));
    let (tx_up, mut rx_up) = mpsc::channel::<String>(256);
    let (tx_client, mut rx_client) = mpsc::channel::<String>(256);

    // Writer tasks
    let budget_up_writer = budget_up.clone();
    let mut up_writer = {
        tokio::spawn(async move {
            while let Some(text) = budget_up_writer.recv_text(&mut rx_up).await {
                // A stalled upstream must not park this task forever with the
                // session slot held. Bound each write; select!/abort below
                // guarantees cancellation when any other branch ends.
                if tokio::time::timeout(
                    std::time::Duration::from_secs(10),
                    up_write.send(WsMessage::Text(text.into())),
                )
                .await
                .is_err()
                {
                    break;
                }
            }
        })
    };

    // Client → upstream
    let tx_up_c = tx_up.clone();
    let prompt_acks = Arc::new(PromptAckCorrelator::default());
    let prompt_acks_client = prompt_acks.clone();
    let prompt_acks_upstream = prompt_acks.clone();
    let db_touch = db.clone();
    let sid = session_id.to_string();
    let uid_touch = user_id.to_string();
    let intent_touch = intent_id.clone();
    let client_to_up = async {
        // Decart 0.3.3 leaves transport heartbeat disabled. Originate a ping
        // every 30s and count its pong (like every other inbound frame) as
        // activity, so a quiet but healthy SDK survives well beyond 90s.
        let mut liveness = ClientControlLiveness::new(tokio::time::Instant::now());
        let mut last_touch = std::time::Instant::now();
        loop {
            let msg = match next_client_frame(client_stream, &mut liveness, || {
                let mut session = session_keepalive.clone();
                async move { client_ping(&mut session, b"livemorph-rtc").await }
            })
            .await
            {
                Some(m) => m,
                None => break, // ping write failure or 90s without a frame/pong
            };
            let msg = match msg {
                Ok(m) => m,
                Err(e) => {
                    // Frame-level error (e.g. overflow past the configured cap):
                    // tell the client why, then end — don't silently kill a
                    // healthy billing session.
                    warn!(error = %e, "client WS frame error — ending session");
                    let _ = budget_client.try_send_text(
                        &tx_client,
                        json!({ "type": "error", "error": "frame_too_large" }).to_string(),
                    );
                    break;
                }
            };
            if last_touch.elapsed() >= std::time::Duration::from_secs(1) {
                last_touch = std::time::Instant::now();
                let _ = crate::routes::streaming::touch_linked_session_activity(
                    &db_touch,
                    product,
                    &uid_touch,
                    &sid,
                    intent_touch.as_deref(),
                    bson::DateTime::from_chrono(Utc::now()),
                )
                .await;
            }
            match msg {
                actix_ws::AggregatedMessage::Text(t) => {
                    // Cap inbound control frames (set_image base64 can be huge) —
                    // anything past the API body limit is rejected, not forwarded.
                    if t.len() > cfg.max_body_bytes {
                        warn!(len = t.len(), "oversized client frame rejected");
                        let command = serde_json::from_str::<Value>(&t).ok();
                        let message_type = command
                            .as_ref()
                            .and_then(|value| value.get("type"))
                            .and_then(Value::as_str);
                        let prompt = command
                            .as_ref()
                            .and_then(|value| value.get("prompt"))
                            .and_then(Value::as_str);
                        let _ = budget_client.try_send_text(
                            &tx_client,
                            nonfatal_validation_event(message_type, prompt, "frame_too_large")
                                .to_string(),
                        );
                        // Drop the frame but KEEP the session: one oversized
                        // image must not end an otherwise healthy stream.
                        continue;
                    }
                    if let Ok(v) = serde_json::from_str::<Value>(&t) {
                        let typ = v.get("type").and_then(|x| x.as_str()).unwrap_or("");
                        match typ {
                            "prompt" | "set_image" => {
                                // Cap prompt text server-side too (chars, not bytes,
                                // to match the REST 4000-char cap on characters).
                                if let Some(p) = v.get("prompt").and_then(|x| x.as_str()) {
                                    if p.chars().count() > 4000 {
                                        let _ = budget_client.try_send_text(
                                            &tx_client,
                                            nonfatal_validation_event(
                                                Some(typ),
                                                Some(p),
                                                "prompt_too_long",
                                            )
                                            .to_string(),
                                        );
                                        continue;
                                    }
                                }
                                // Register before enqueueing: a fast provider ACK
                                // cannot overtake the correlation state. Native
                                // set_image waiters match only their ACK type, so
                                // they require no prompt/image correlation field.
                                if typ == "prompt" {
                                    if let Some(prompt) = v.get("prompt").and_then(Value::as_str) {
                                        if !prompt_acks_client.track(prompt) {
                                            // Raw clients cannot use missing
                                            // provider ACKs to grow correlation
                                            // state without bound.
                                            let _ = budget_client.try_send_text(
                                                &tx_client,
                                                json!({
                                                    "type": "error",
                                                    "error": "too_many_pending_prompts",
                                                })
                                                .to_string(),
                                            );
                                            break;
                                        }
                                    }
                                }
                                // Bounded send: a full/closed upstream channel must
                                // terminate the session, never drop state and keep billing.
                                if !forward_signaling_frame(
                                    &budget_up,
                                    &tx_up_c,
                                    t.to_string(),
                                    std::time::Duration::from_secs(5),
                                )
                                .await
                                {
                                    warn!("upstream channel unavailable — ending signaling session");
                                    let _ = budget_client.try_send_text(&tx_client,json!({ "type": "error", "error": "upstream_backpressure" }).to_string());
                                    break;
                                }
                            }
                            "offer" | "ice-candidate" | "livekit_join" => {
                                if !forward_signaling_frame(
                                    &budget_up,
                                    &tx_up_c,
                                    t.to_string(),
                                    std::time::Duration::from_secs(5),
                                )
                                .await
                                {
                                    warn!("upstream channel unavailable for offer/ICE — ending session instead of dropping signaling");
                                    let _ = budget_client.try_send_text(&tx_client,json!({ "type": "error", "error": "upstream_backpressure" }).to_string());
                                    break;
                                }
                            }
                            "ping" => {
                                let _ = budget_client.try_send_text(
                                    &tx_client,
                                    json!({ "type": "pong" }).to_string(),
                                );
                            }
                            other => {
                                // Allowlist only the known signaling/prompt types —
                                // never relay unknown client JSON upstream.
                                warn!(%other, "unknown client message type — rejected");
                                let _ = budget_client.try_send_text(
                                    &tx_client,
                                    nonfatal_validation_event(
                                        Some(other),
                                        None,
                                        "unknown_message_type",
                                    )
                                    .to_string(),
                                );
                            }
                        }
                    } else {
                        // Non-JSON input is rejected explicitly instead of
                        // disappearing silently into the signaling channel.
                        let _ = budget_client.try_send_text(
                            &tx_client,
                            nonfatal_validation_event(None, None, "invalid_json").to_string(),
                        );
                    }
                }
                actix_ws::AggregatedMessage::Close(_) => break,
                // Protocol-level keepalive: answer Ping with Pong so clients
                // that rely on transport pings don't drop the connection.
                actix_ws::AggregatedMessage::Ping(p) => {
                    if !client_pong(&mut session_ping, &p).await {
                        break;
                    }
                }
                actix_ws::AggregatedMessage::Pong(_) => {}
                _ => {}
            }
        }
    };

    // Upstream → client + billing
    let mut last_billed_seconds: f64 = 0.0;
    // Billing identity starts as this WS row, then becomes Decart's stable
    // session id once known, so reconnects with a new WS row cannot re-bill.
    let mut billing_epoch = session_id.to_string();
    let cps = cfg.credits_per_second;
    let effective_cps = cps * tier_multiplier;
    let db_bill = db.clone();
    let cfg_bill = cfg.clone();
    let uid = user_id.to_string();
    let sid = session_id.to_string();
    let intent_bill = intent_id.clone();
    // The per-tick row write is both reporting and the reconnect-safe billing
    // watermark. It is written only after a successful debit, never before.

    let upstream_to_client = async {
        let mut last_upstream_touch = std::time::Instant::now();
        while let Some(Ok(msg)) = up_read.next().await {
            if last_upstream_touch.elapsed() >= std::time::Duration::from_secs(1) {
                last_upstream_touch = std::time::Instant::now();
                let _ = crate::routes::streaming::touch_linked_session_activity(
                    &db_bill,
                    product,
                    &uid,
                    &sid,
                    intent_bill.as_deref(),
                    bson::DateTime::from_chrono(Utc::now()),
                )
                .await;
            }
            match msg {
                WsMessage::Text(text) => {
                    let mut text_str = text.to_string();
                    if let Ok(mut v) = serde_json::from_str::<Value>(&text_str) {
                        let typ = v
                            .get("type")
                            .and_then(|x| x.as_str())
                            .unwrap_or("")
                            .to_string();
                        if prompt_acks_upstream.correlate(&mut v) {
                            text_str = v.to_string();
                        }
                        match typ.as_str() {
                            "session_id" | "livekit_room_info" => {
                                if let Some(dsid) = v
                                    .get("session_id")
                                    .and_then(|x| x.as_str())
                                    .or_else(|| v.get("room_name").and_then(|x| x.as_str()))
                                {
                                    billing_epoch = dsid.to_string();
                                    // Resume the watermark from the previous WS row for
                                    // THIS Decart session (not a different/new upstream
                                    // session). Duplicate ticks after reconnect become 0.
                                    if let Some(previous_secs) = previous_billing_watermark(
                                        &db_bill,
                                        product,
                                        &uid,
                                        &sid,
                                        dsid,
                                    )
                                    .await
                                    {
                                        last_billed_seconds =
                                            last_billed_seconds.max(previous_secs);
                                    }
                                    if matches!(
                                        note_upstream_generation(
                                            &db_bill,
                                            product,
                                            &sid,
                                            Some(dsid),
                                        )
                                        .await,
                                        Ok(false)
                                    ) {
                                        // REST won the active→ended race while
                                        // this provider event was in flight.
                                        break;
                                    }
                                }
                            }
                            "generation_started" => {
                                if matches!(
                                    note_upstream_generation(&db_bill, product, &sid, None).await,
                                    Ok(false)
                                ) {
                                    break;
                                }
                            }
                            "generation_tick" => {
                                let secs = v.get("seconds").and_then(|x| x.as_f64()).unwrap_or(0.0);
                                // The local watermark advances only with the telemetry commit.
                                // Each unrecorded whole second has a stable billing-epoch key,
                                // so a later tick replays an orphaned debit instead of charging
                                // the entire cumulative delta under a new event-specific id.
                                if secs > last_billed_seconds {
                                    match charge_generation_seconds(
                                        &db_bill,
                                        &cfg_bill,
                                        &uid,
                                        &billing_epoch,
                                        last_billed_seconds,
                                        secs,
                                        false,
                                        effective_cps,
                                        product,
                                    )
                                    .await
                                    {
                                        Ok(billed) => {
                                            let billed_watermark =
                                                last_billed_seconds.max(billed.watermark);
                                            // Reporting and watermark are one commit: a
                                            // telemetry failure leaves the watermark
                                            // unchanged so a retry replays the same seconds.
                                            match session_coll(&db_bill, product)
                                                .update_one(
                                                    doc! { "_id": &sid },
                                                    doc! {
                                                        "$set": {
                                                            "generation_seconds": secs,
                                                            "billed_watermark": billed_watermark,
                                                        },
                                                        "$inc": { "credits_charged": billed.charge },
                                                    },
                                                )
                                                .await
                                            {
                                                Ok(_) => {
                                                    last_billed_seconds = billed_watermark;
                                                }
                                                Err(e) => {
                                                    warn!(error = %e, "billing telemetry failed — watermark not advanced");
                                                }
                                            }
                                        }
                                        Err(e) => {
                                            let err_msg = e.to_string();
                                            // Classify by stable machine-readable prefixes,
                                            // never by prose substring.
                                            let (code, terminal) = if err_msg
                                                == "insufficient_credits"
                                            {
                                                ("insufficient_credits", true)
                                            } else if err_msg
                                                .starts_with("platform_budget_exhausted")
                                            {
                                                ("platform_budget_exhausted", true)
                                            } else {
                                                // Transient (DB/IO) — do NOT advance the
                                                // watermark and do NOT kill the session;
                                                // the next tick retries the same delta.
                                                warn!(error = %e, "billing transient error — will retry next tick");
                                                ("billing_error", false)
                                            };
                                            if terminal {
                                                warn!(error = %e, "billing failed — forcing disconnect");
                                                let _ = tokio::time::timeout(
                                                    std::time::Duration::from_secs(2),
                                                    budget_client.send_text(
                                                        &tx_client,
                                                        json!({
                                                            "type": "error",
                                                            "error": code,
                                                            "code": code
                                                        })
                                                        .to_string(),
                                                    ),
                                                )
                                                .await;
                                                break;
                                            }
                                        }
                                    }
                                }
                            }
                            "generation_ended" => {
                                let secs = v
                                    .get("seconds")
                                    .and_then(|x| x.as_f64())
                                    .unwrap_or(last_billed_seconds);
                                // Final charging uses the SAME per-second ids as ticks. The
                                // terminal fractional tail also has a deterministic endpoint
                                // id, so repeating generation_ended is a replay, not a new fee.
                                match charge_generation_seconds(
                                    &db_bill,
                                    &cfg_bill,
                                    &uid,
                                    &billing_epoch,
                                    last_billed_seconds,
                                    secs,
                                    true,
                                    effective_cps,
                                    product,
                                )
                                .await
                                {
                                    Err(e) => {
                                        // Surface the failure on the session row so the
                                        // unbilled tail is auditable, not just a log line.
                                        tracing::error!(error = %e, session = %sid, "final generation charge failed — tail unbilled");
                                        let _ = session_coll(&db_bill, product)
                                            .update_one(
                                                doc! { "_id": &sid },
                                                doc! { "$set": { "billing_tail_error": true } },
                                            )
                                            .await;
                                    }
                                    Ok(billed) => {
                                        let billed_watermark =
                                            last_billed_seconds.max(billed.watermark);
                                        // Commit the terminal telemetry and watermark
                                        // together. If this write fails, the charge ids
                                        // remain retryable instead of double-debiting.
                                        match session_coll(&db_bill, product)
                                            .update_one(
                                                doc! { "_id": &sid },
                                                doc! {
                                                    "$set": {
                                                        "generation_seconds": secs,
                                                        "billed_watermark": billed_watermark,
                                                    },
                                                    "$inc": { "credits_charged": billed.charge },
                                                },
                                            )
                                            .await
                                        {
                                            Ok(_) => {
                                                last_billed_seconds = billed_watermark;
                                            }
                                            Err(e) => {
                                                tracing::error!(error = %e, session = %sid, "final billing telemetry failed — watermark not advanced");
                                                let _ = session_coll(&db_bill, product)
                                                    .update_one(
                                                        doc! { "_id": &sid },
                                                        doc! { "$set": { "billing_tail_error": true } },
                                                    )
                                                    .await;
                                            }
                                        }
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                    // Bounded send: a full client channel means a stalled client —
                    // apply brief backpressure instead of tearing down a healthy,
                    // billing session. Only give up if the client is truly stuck.
                    if tokio::time::timeout(
                        std::time::Duration::from_secs(10),
                        budget_client.send_text(&tx_client, text_str),
                    )
                    .await
                    .is_err()
                    {
                        warn!("client channel full for 10s — ending session");
                        break;
                    }
                }
                WsMessage::Close(_) => break,
                _ => {}
            }
        }
    };

    // Periodic revocation + intent revalidation: logout_all/password reset or
    // an ended REST intent must stop generation and billing, not just future
    // handshakes. Checked every 10s alongside the existing liveness timeouts.
    let db_revoke = db.clone();
    let uid_revoke = user_id.to_string();
    let intent_revoke = intent_id.clone();
    let sid_revoke = session_id.to_string();
    let budget_revoke = budget_client.clone();
    let tx_revoke = tx_client.clone();
    let revocation = async move {
        let mut interval = tokio::time::interval(std::time::Duration::from_secs(1));
        let mut identity_tick = 0u32;
        loop {
            interval.tick().await;
            // Only a successful terminal lookup can stop this proxy. Mongo
            // failures use a short retry budget inside the shared check and
            // otherwise leave a healthy session running until the next tick.
            match crate::routes::streaming::check_session_revocation(
                &db_revoke,
                product,
                &uid_revoke,
                &sid_revoke,
                intent_revoke.as_deref(),
                token_version,
                identity_tick % 10 == 0,
            )
            .await
            {
                crate::routes::streaming::SessionRevocation::Continue => {}
                crate::routes::streaming::SessionRevocation::End(code) => {
                    let _ = budget_revoke.try_send_text(
                        &tx_revoke,
                        json!({ "type": "error", "error": code }).to_string(),
                    );
                    break;
                }
            }
            identity_tick = identity_tick.wrapping_add(1);
        }
    };

    // Client writer from channel
    let client_writer = async {
        while let Some(text) = budget_client.recv_text(&mut rx_client).await {
            if !client_text(client, text, CLIENT_WRITE_TIMEOUT).await {
                break;
            }
        }
    };

    let select_result = tokio::select! {
        biased;
        _ = wait_for_stop(&mut stop) => "rest_or_server_stop",
        _ = client_to_up => "client_to_up",
        _ = upstream_to_client => "upstream_to_client",
        _ = client_writer => "client_writer",
        _ = &mut up_writer => "up_writer",
        _ = revocation => "revocation",
    };
    info!(session = %session_id, "run_proxy: select! returned, branch={}", select_result);
    // No writer is allowed to outlive the proxy loop: abort even if the
    // upstream socket is blocked in send(), then drain the client error tail.
    up_writer.abort();
    let _ = up_writer.await;

    // Drain queued client-bound messages (e.g. a terminal billing error queued
    // right before teardown) so the client sees why the session ended instead
    // of a bare close. The uncompleted select! branches were dropped above,
    // releasing their borrows on rx_client / client.
    let _ = tokio::time::timeout(CLIENT_DRAIN_TIMEOUT, async {
        while let Some(text) = budget_client.try_recv_text(&mut rx_client) {
            if !client_text(client, text, CLIENT_CLOSE_TIMEOUT).await {
                break;
            }
        }
    })
    .await;

    // NOTE: do NOT mark the session ended here — the WS handler's spawned task
    // always calls mark_session_ended() right after run_proxy returns, and that
    // is the ONLY place allowed to flip the row (its conditional transition is
    // what releases the active_sessions slot). Ending the row directly here
    // made the outer call a no-op, leaking the slot on every disconnect.

    Ok(())
}

#[derive(Clone, Debug, PartialEq)]
struct SecondCharge {
    charge_id: String,
    delta_secs: f64,
}

#[derive(Clone, Debug, PartialEq)]
struct GenerationChargePlan {
    watermark: f64,
    charges: Vec<SecondCharge>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct CompletedGenerationCharge {
    watermark: f64,
    charge: f64,
}

/// Split an unrecorded range into canonical, replay-safe per-second charges.
///
/// Non-terminal ticks bill complete seconds only. This matters for fractional
/// telemetry: charging 10.5 and later 11 must not replace the already-attempted
/// `[10, 10.5]` tail with a new `[10, 11]` charge. `generation_ended` is the
/// terminal event that bills the exact fractional tail; repeating that event
/// uses the same endpoint id. Full-second ids are shared by ticks and finals.
fn generation_charge_plan(
    billing_epoch: &str,
    recorded_watermark: f64,
    reported_seconds: f64,
    terminal: bool,
) -> GenerationChargePlan {
    if !recorded_watermark.is_finite() || !reported_seconds.is_finite() {
        return GenerationChargePlan {
            watermark: recorded_watermark,
            charges: Vec::new(),
        };
    }

    let watermark = if terminal {
        reported_seconds.max(0.0)
    } else {
        reported_seconds.max(0.0).floor()
    };
    let mut charges = Vec::new();
    let mut start = recorded_watermark.max(0.0);
    while start < watermark {
        // Align every full-second boundary independently of tick/final event
        // kind. Only generation_ended can end in a fractional boundary.
        let end = watermark.min(start.floor() + 1.0);
        let delta_secs = end - start;
        if !delta_secs.is_finite() || delta_secs <= 0.0 {
            break;
        }
        charges.push(SecondCharge {
            charge_id: format!("{billing_epoch}:second:{end}"),
            delta_secs,
        });
        start = end;
    }
    GenerationChargePlan { watermark, charges }
}

#[allow(clippy::too_many_arguments)]
async fn charge_generation_seconds(
    db: &Db,
    cfg: &Config,
    user_id: &str,
    billing_epoch: &str,
    recorded_watermark: f64,
    reported_seconds: f64,
    terminal: bool,
    effective_cps: f64,
    product: crate::product::ProductId,
) -> anyhow::Result<CompletedGenerationCharge> {
    let plan = generation_charge_plan(
        billing_epoch,
        recorded_watermark,
        reported_seconds,
        terminal,
    );
    let mut charge = 0.0;
    for second in plan.charges {
        let second_charge = second.delta_secs * effective_cps;
        // `billing_epoch`, not the reconnect-specific WS row id, is the durable
        // operation/ledger namespace. Together with the per-second charge id,
        // this lets charge_user replay its exact original bonus/credit split.
        charge_user(
            db,
            cfg,
            user_id,
            second_charge,
            second.delta_secs,
            billing_epoch,
            &second.charge_id,
            product,
        )
        .await?;
        charge += second_charge;
    }
    Ok(CompletedGenerationCharge {
        watermark: plan.watermark,
        charge,
    })
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct ChargeSplit {
    bonus: f64,
    credit: f64,
}

impl ChargeSplit {
    fn bonus_first(bonus_balance: f64, amount: f64) -> Self {
        let bonus = bonus_balance.max(0.0).min(amount);
        Self {
            bonus,
            credit: amount - bonus,
        }
    }

    fn amount(self) -> f64 {
        self.bonus + self.credit
    }

    #[cfg(test)]
    fn restore(self, credit_balance: f64, bonus_balance: f64) -> (f64, f64) {
        (credit_balance + self.credit, bonus_balance + self.bonus)
    }
}

fn charge_operation_id(user_id: &str, session_id: &str, charge_id: &str) -> String {
    format!("{user_id}:{session_id}:{charge_id}")
}

fn charge_ledger_ref(session_id: &str, charge_id: &str) -> String {
    format!("{session_id}:{charge_id}")
}

fn stored_charge_operation<'a>(user: &'a Document, operation_id: &str) -> Option<&'a Document> {
    user.get_array("charge_operations")
        .ok()?
        .iter()
        .filter_map(mongodb::bson::Bson::as_document)
        .find(|operation| operation.get_str("_id").ok() == Some(operation_id))
}

fn stored_charge_split(user: &Document, operation_id: &str) -> anyhow::Result<ChargeSplit> {
    let operation = stored_charge_operation(user, operation_id)
        .ok_or_else(|| anyhow::anyhow!("missing durable charge operation {operation_id}"))?;
    let split = ChargeSplit {
        bonus: operation.get_f64("bonus_debit")?,
        credit: operation.get_f64("credit_debit")?,
    };
    if !split.bonus.is_finite()
        || !split.credit.is_finite()
        || split.bonus < 0.0
        || split.credit < 0.0
    {
        anyhow::bail!("invalid durable charge operation {operation_id}");
    }
    Ok(split)
}

fn document_total_credits(user: &Document) -> f64 {
    user.get_f64("credit_balance").unwrap_or(0.0) + user.get_f64("bonus_balance").unwrap_or(0.0)
}

fn refund_ledger_entry(
    user_id: &str,
    operation_id: &str,
    ledger_ref: &str,
    split: ChargeSplit,
    balance_after: f64,
) -> CreditLedgerEntry {
    CreditLedgerEntry {
        // The deterministic primary key is a second idempotency guard alongside
        // the ledger's unique (ref_id, kind) index.
        id: format!("{operation_id}:refund"),
        user_id: user_id.to_string(),
        delta: split.amount(),
        balance_after,
        kind: "refund".into(),
        ref_id: Some(ledger_ref.to_string()),
        note: Some("decart budget failure: original bonus/credit split restored".into()),
        created_at: bson::DateTime::from_chrono(Utc::now()),
    }
}

async fn insert_refund_ledger(
    db: &Db,
    product: crate::product::ProductId,
    entry: &CreditLedgerEntry,
) -> anyhow::Result<()> {
    let result = match product {
        crate::product::ProductId::Secondary => db.ledger_secondary().insert_one(entry).await,
        crate::product::ProductId::LiveMorph => db.ledger().insert_one(entry).await,
    };
    match result {
        Ok(_) => Ok(()),
        Err(e)
            if e.to_string().contains("E11000")
                || e.to_string().contains("11000")
                || e.to_string().contains("duplicate key") =>
        {
            Ok(())
        }
        Err(e) => Err(e.into()),
    }
}

async fn write_stored_refund_ledger(
    db: &Db,
    users: &mongodb::Collection<Document>,
    user_id: &str,
    operation_id: &str,
    ledger_ref: &str,
    product: crate::product::ProductId,
) -> anyhow::Result<()> {
    let user = users
        .find_one(doc! { "_id": user_id })
        .await?
        .ok_or_else(|| anyhow::anyhow!("user disappeared before refund audit"))?;
    let split = stored_charge_split(&user, operation_id)?;
    let balance_after = stored_charge_operation(&user, operation_id)
        .and_then(|operation| operation.get_f64("refund_balance_after").ok())
        .unwrap_or_else(|| document_total_credits(&user));
    let entry = refund_ledger_entry(user_id, operation_id, ledger_ref, split, balance_after);
    insert_refund_ledger(db, product, &entry).await
}

async fn refund_user_charge(
    users: &mongodb::Collection<Document>,
    user_id: &str,
    operation_id: &str,
    charge_id: &str,
    split: ChargeSplit,
) -> anyhow::Result<f64> {
    let now = bson::DateTime::from_chrono(Utc::now());
    // The balance restoration, idempotency marker, and durable refund receipt
    // are one atomic update. The receipt lets a retry recreate a missing audit
    // row without applying the bonus/credit restoration a second time.
    let updated = users
        .find_one_and_update(
            doc! {
                "_id": user_id,
                "refunded_charges": { "$ne": charge_id },
                "charge_operations._id": operation_id,
            },
            vec![doc! {
                "$set": {
                    "bonus_balance": {
                        "$add": [{ "$ifNull": ["$bonus_balance", 0.0] }, split.bonus]
                    },
                    "credit_balance": {
                        "$add": [{ "$ifNull": ["$credit_balance", 0.0] }, split.credit]
                    },
                    "refunded_charges": { "$slice": [
                        { "$concatArrays": [{ "$ifNull": ["$refunded_charges", []] }, [charge_id]] },
                        -10_000
                    ] },
                    "charge_operations": {
                        "$map": {
                            "input": { "$ifNull": ["$charge_operations", []] },
                            "as": "operation",
                            "in": {
                                "$cond": [
                                    { "$eq": ["$$operation._id", operation_id] },
                                    { "$mergeObjects": [
                                        "$$operation",
                                        {
                                            "status": "refunded",
                                            "refunded_at": now,
                                            "refund_balance_after": { "$add": [
                                                { "$ifNull": ["$credit_balance", 0.0] },
                                                split.credit,
                                                { "$ifNull": ["$bonus_balance", 0.0] },
                                                split.bonus,
                                            ] },
                                        }
                                    ] },
                                    "$$operation",
                                ]
                            },
                        }
                    },
                    "updated_at": now,
                }
            }],
        )
        .with_options(
            mongodb::options::FindOneAndUpdateOptions::builder()
                .return_document(mongodb::options::ReturnDocument::After)
                .build(),
        )
        .await?;
    if let Some(user) = updated {
        return Ok(document_total_credits(&user));
    }

    // Another attempt may have committed the same compensation. Accept only a
    // real refund marker; an absent operation must never turn into a credit-only
    // fallback that changes the user's bonus/paid composition.
    let user = users
        .find_one(doc! { "_id": user_id })
        .await?
        .ok_or_else(|| anyhow::anyhow!("user disappeared during refund"))?;
    let refunded = user
        .get_array("refunded_charges")
        .map(|charges| charges.iter().any(|id| id.as_str() == Some(charge_id)))
        .unwrap_or(false);
    if !refunded {
        anyhow::bail!("durable charge operation {operation_id} was not refunded");
    }
    let balance_after = stored_charge_operation(&user, operation_id)
        .and_then(|operation| operation.get_f64("refund_balance_after").ok())
        .unwrap_or_else(|| document_total_credits(&user));
    Ok(balance_after)
}

fn is_confirmed_platform_budget_exhaustion(error: &crate::error::AppError) -> bool {
    // debit_decart_budget uses PaymentRequired only after its atomic wallet
    // update and idempotency checks prove insufficient funds. Mongo/IO failures
    // remain retryable storage errors and must not inherit that terminal label.
    matches!(error, crate::error::AppError::PaymentRequired(_))
}

#[allow(clippy::too_many_arguments)]
async fn charge_user(
    db: &Db,
    cfg: &Config,
    user_id: &str,
    amount: f64,
    delta_secs: f64,
    session_id: &str,
    charge_id: &str,
    product: crate::product::ProductId,
) -> anyhow::Result<()> {
    if amount <= 0.0 {
        return Ok(());
    }
    let users_coll = match product {
        crate::product::ProductId::Secondary => db.users_secondary(),
        crate::product::ProductId::LiveMorph => db.users(),
    };
    let user_documents = match product {
        crate::product::ProductId::Secondary => db.db_secondary.collection::<Document>("users"),
        crate::product::ProductId::LiveMorph => db.db.collection::<Document>("users"),
    };
    let operation_id = charge_operation_id(user_id, session_id, charge_id);
    let ledger_ref = charge_ledger_ref(session_id, charge_id);
    let already_refunded = users_coll
        .count_documents(doc! { "_id": user_id, "refunded_charges": charge_id })
        .await?
        > 0;
    if already_refunded {
        // A crash can leave the committed refund without its audit row. Repair
        // only that row: never debit or burn budget for this operation again.
        if let Err(audit_error) = write_stored_refund_ledger(
            db,
            &user_documents,
            user_id,
            &operation_id,
            &ledger_ref,
            product,
        )
        .await
        {
            tracing::warn!(error = %audit_error, session = %session_id, "refund ledger repair failed");
        }
        anyhow::bail!("platform_budget_exhausted: charge was already refunded");
    }

    let already_billed = users_coll
        .count_documents(doc! { "_id": user_id, "billed_charges": charge_id })
        .await?
        > 0;
    let mut split = None;
    if !already_billed {
        // Exactly-once debit: the charge id, balance guard, and original
        // bonus/credit split are committed in the SAME atomic update. The
        // operation's deterministic key makes its split available after a
        // crash or a lost MongoDB response.
        let filter = doc! {
            "_id": user_id,
            "billed_charges": { "$ne": charge_id },
            "charge_operations._id": { "$ne": &operation_id },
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
        let now = bson::DateTime::from_chrono(Utc::now());
        let bonus_debit = doc! {
            "$min": [{ "$ifNull": ["$bonus_balance", 0.0] }, amount]
        };
        let credit_debit = doc! { "$subtract": [amount, bonus_debit.clone()] };
        let pipeline = vec![doc! {
            "$set": {
                "bonus_balance": {
                    "$max": [{ "$subtract": [{ "$ifNull": ["$bonus_balance", 0.0] }, amount] }, 0.0]
                },
                "credit_balance": {
                    "$max": [{
                        "$subtract": [{ "$ifNull": ["$credit_balance", 0.0] }, credit_debit.clone()]
                    }, 0.0]
                },
                "billed_charges": { "$slice": [
                    { "$concatArrays": [{ "$ifNull": ["$billed_charges", []] }, [charge_id]] },
                    -10_000
                ] },
                "charge_operations": { "$slice": [
                    { "$concatArrays": [
                        { "$ifNull": ["$charge_operations", []] },
                        [{
                            "_id": &operation_id,
                            "charge_id": charge_id,
                            "session_id": session_id,
                            "status": "debited",
                            "amount": amount,
                            "bonus_debit": bonus_debit,
                            "credit_debit": credit_debit,
                            "created_at": now,
                        }]
                    ] },
                    -10_000
                ] },
                "updated_at": now,
            }
        }];
        let updated = users_coll
            .find_one_and_update(filter, pipeline)
            .with_options(
                mongodb::options::FindOneAndUpdateOptions::builder()
                    .return_document(mongodb::options::ReturnDocument::Before)
                    .build(),
            )
            .await?;
        if let Some(before) = updated {
            split = Some(ChargeSplit::bonus_first(before.bonus_balance, amount));
        } else if users_coll
            .count_documents(doc! { "_id": user_id, "billed_charges": charge_id })
            .await?
            == 0
        {
            anyhow::bail!("insufficient_credits");
        }
    }

    if split.is_none() {
        let user = user_documents
            .find_one(doc! { "_id": user_id })
            .await?
            .ok_or_else(|| anyhow::anyhow!("user disappeared before budget debit"))?;
        split = Some(stored_charge_split(&user, &operation_id)?);
    }
    let split = split.expect("charge split initialized above");

    // Close the retry window between the initial marker check and wallet burn.
    if user_documents
        .count_documents(doc! { "_id": user_id, "refunded_charges": charge_id })
        .await?
        > 0
    {
        if let Err(audit_error) = write_stored_refund_ledger(
            db,
            &user_documents,
            user_id,
            &operation_id,
            &ledger_ref,
            product,
        )
        .await
        {
            tracing::warn!(error = %audit_error, session = %session_id, "refund ledger repair failed");
        }
        anyhow::bail!("platform_budget_exhausted: charge was already refunded");
    }

    // The platform budget uses the SAME deterministic charge id, so a crash
    // after the user debit but before/after the wallet burn is replay-safe.
    if let Err(e) =
        crate::services::billing::debit_decart_budget(db, cfg, delta_secs, charge_id).await
    {
        if !is_confirmed_platform_budget_exhaustion(&e) {
            // Storage/IO outcomes are uncertain: keep the durable user debit so
            // the next tick can replay the SAME wallet charge id. Refunding here
            // would both mislabel the failure and make a successful wallet retry
            // impossible. No user-facing budget-exhaustion event is emitted.
            tracing::warn!(error = %e, session = %session_id, "platform wallet storage failed; charge remains retryable");
            anyhow::bail!("platform_budget_error: {e}");
        }
        // Only a confirmed insufficient-wallet result is compensated as budget
        // exhaustion. Restore the exact bonus-first split persisted by the debit.
        // Both the balance update and ledger insert are idempotent.
        let mut refund_applied = false;
        let mut refund_complete = false;
        for attempt in 0..3 {
            match refund_user_charge(&user_documents, user_id, &operation_id, charge_id, split)
                .await
            {
                Ok(balance_after) => {
                    refund_applied = true;
                    let entry = refund_ledger_entry(
                        user_id,
                        &operation_id,
                        &ledger_ref,
                        split,
                        balance_after,
                    );
                    match insert_refund_ledger(db, product, &entry).await {
                        Ok(()) => {
                            refund_complete = true;
                            break;
                        }
                        Err(re) => {
                            tracing::warn!(error = %re, attempt, "billing refund ledger attempt failed");
                        }
                    }
                }
                Err(re) => {
                    tracing::warn!(error = %re, attempt, "billing refund attempt failed");
                }
            }
            tokio::time::sleep(std::time::Duration::from_millis(50u64 << attempt)).await;
        }
        if !refund_complete {
            tracing::error!(
                amount,
                refund_applied,
                session = %session_id,
                "billing refund/audit FAILED after retries — durable operation retained for retry"
            );
        }
        anyhow::bail!("platform_budget_exhausted: {e}");
    }

    let balance_after = users_coll
        .find_one(doc! { "_id": user_id })
        .await?
        .map(|u| u.total_credits())
        .unwrap_or(0.0);
    let entry_id = crate::db::new_id();
    let entry = CreditLedgerEntry {
        id: entry_id,
        user_id: user_id.to_string(),
        delta: -amount,
        balance_after,
        kind: "usage".into(),
        // Deterministic id: the unique (ref_id, kind) index deduplicates audit
        // rows, while billed_charges above is authoritative for the debit.
        ref_id: Some(ledger_ref),
        note: Some("decart generation_tick".into()),
        created_at: bson::DateTime::from_chrono(chrono::Utc::now()),
    };
    let ledger_res = match product {
        crate::product::ProductId::Secondary => db.ledger_secondary().insert_one(&entry).await,
        crate::product::ProductId::LiveMorph => db.ledger().insert_one(&entry).await,
    };
    if let Err(e) = ledger_res {
        if !e.to_string().contains("E11000") {
            tracing::error!(error = %e, session = %session_id, "ledger insert failed after debit");
        }
    }
    Ok(())
}

async fn mark_session_ended(
    db: &Db,
    user_id: &str,
    session_id: &str,
    reason: &str,
    product: crate::product::ProductId,
) {
    // Transition to ended exactly once, and ONLY from a slot-owning live
    // state. `$ne: ended` allowed a reaper-ended row to be resurrected and
    // released a second time; a terminal row must stay terminal.
    let ended = session_coll(db, product)
        .find_one_and_update(
            doc! { "_id": session_id, "status": { "$in": ["connecting", "generating"] } },
            doc! { "$set": {
                "status": "ended",
                "ended_at": chrono::Utc::now(),
                "end_reason": reason,
            }},
        )
        .await;
    match ended {
        Ok(Some(row)) => {
            // Legacy rows predate the marker and are presumed claimed; new
            // unclaimed rows (claim failed/rollback) must never decrement.
            if !row.get_bool("slot_claimed").unwrap_or(true) {
                return;
            }
        }
        // Already ended by another writer. If REST marked stop_pending, this
        // proxy still owes its one-time acknowledgement so new claims remain
        // blocked until upstream teardown actually completed.
        Ok(None) => {
            if let Err(e) = crate::routes::streaming::finish_pending_session_stop(
                &session_coll(db, product),
                &match product {
                    crate::product::ProductId::Secondary => db.users_secondary(),
                    crate::product::ProductId::LiveMorph => db.users(),
                },
                user_id,
                session_id,
            )
            .await
            {
                tracing::warn!(error = %e, session = session_id, "pending session stop acknowledgement failed");
            }
            return;
        }
        Err(e) => {
            // Transition error: the slot is NOT released. Log loudly — a
            // transient Mongo blip here would otherwise leak the claim until
            // the next restart (the startup reset is the only other self-heal).
            tracing::error!(error = %e, session = session_id, "mark_session_ended: transition failed, slot NOT released");
            return;
        }
    }
    // Release the atomic session slot (clamped at 0 so double-release can't
    // drive the counter negative). Retry a bounded number of times: this is
    // the only release path besides a restart, so a transient failure must not
    // leak the claim permanently.
    let users = match product {
        crate::product::ProductId::Secondary => db.users_secondary(),
        crate::product::ProductId::LiveMorph => db.users(),
    };
    let release = vec![doc! { "$set": { "active_sessions": { "$max": [
    { "$subtract": [{ "$ifNull": ["$active_sessions", 0] }, 1] }, 0 ] } } }];
    for attempt in 0..3u32 {
        match users
            .update_one(doc! { "_id": user_id }, release.clone())
            .await
        {
            Ok(_) => return,
            Err(e) => {
                tracing::error!(error = %e, attempt, session = session_id, "active_sessions slot release failed");
                if attempt == 2 {
                    return;
                }
                tokio::time::sleep(std::time::Duration::from_millis(100u64 << attempt)).await;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn byte_budget_rejects_overfill_and_recovers_after_receive() {
        let (tx, mut rx) = mpsc::channel::<String>(8);
        let budget = ByteBudget::new(10);
        assert!(budget.try_send_text(&tx, "12345".into()).is_ok());
        assert!(budget.try_send_text(&tx, "67890".into()).is_ok());
        assert!(budget.try_send_text(&tx, "x".into()).is_err());
        assert_eq!(budget.recv_text(&mut rx).await.unwrap(), "12345");
        assert_eq!(budget.recv_text(&mut rx).await.unwrap(), "67890");
        assert!(budget.try_send_text(&tx, "ok".into()).is_ok());
    }

    #[test]
    fn byte_budget_never_accepts_an_oversized_single_frame() {
        let (tx, _rx) = mpsc::channel::<String>(8);
        let budget = ByteBudget::new(4);
        assert!(budget.try_send_text(&tx, "12345".into()).is_err());
    }

    struct MemoryGenerationStore {
        credit: f64,
        bonus: f64,
        operations: std::collections::HashMap<String, ChargeSplit>,
        budget_seconds: std::collections::HashMap<String, f64>,
        usage_ledger: std::collections::HashSet<String>,
        watermarks: std::collections::HashMap<String, f64>,
        reported_charge: f64,
        debit_writes: usize,
    }

    impl MemoryGenerationStore {
        fn new(credit: f64, bonus: f64) -> Self {
            Self {
                credit,
                bonus,
                operations: std::collections::HashMap::new(),
                budget_seconds: std::collections::HashMap::new(),
                usage_ledger: std::collections::HashSet::new(),
                watermarks: std::collections::HashMap::new(),
                reported_charge: 0.0,
                debit_writes: 0,
            }
        }

        /// Provider-free model of charge_user's three idempotency domains:
        /// wallet split, platform budget, and the deterministic usage ref.
        fn replay_safe_charge(&mut self, billing_epoch: &str, second: &SecondCharge, cps: f64) {
            let amount = second.delta_secs * cps;
            let operation_id = charge_operation_id("user-1", billing_epoch, &second.charge_id);
            let ledger_ref = charge_ledger_ref(billing_epoch, &second.charge_id);
            if !self.operations.contains_key(&operation_id) {
                let split = ChargeSplit::bonus_first(self.bonus, amount);
                self.credit -= split.credit;
                self.bonus -= split.bonus;
                self.operations.insert(operation_id, split);
                self.debit_writes += 1;
            }
            self.budget_seconds
                .entry(second.charge_id.clone())
                .or_insert(second.delta_secs);
            self.usage_ledger.insert(ledger_ref);
        }

        /// Drive the same charge plan as the proxy. A telemetry failure happens
        /// after every debit/budget burn, leaving the recorded watermark intact.
        fn generation_event(
            &mut self,
            billing_epoch: &str,
            ws_row: &str,
            recovered_watermark: f64,
            reported_seconds: f64,
            terminal: bool,
            telemetry_fails: bool,
            cps: f64,
        ) -> f64 {
            let recorded = self
                .watermarks
                .get(ws_row)
                .copied()
                .unwrap_or(recovered_watermark);
            let plan = generation_charge_plan(billing_epoch, recorded, reported_seconds, terminal);
            let mut event_charge = 0.0;
            for second in &plan.charges {
                self.replay_safe_charge(billing_epoch, second, cps);
                event_charge += second.delta_secs * cps;
            }
            if telemetry_fails {
                return recorded;
            }
            let watermark = recorded.max(plan.watermark);
            self.watermarks.insert(ws_row.to_string(), watermark);
            self.reported_charge += event_charge;
            watermark
        }

        fn budget_seconds(&self) -> f64 {
            self.budget_seconds.values().sum()
        }
    }

    struct MemoryProductStores {
        livemorph: MemoryGenerationStore,
        secondary: MemoryGenerationStore,
    }

    impl MemoryProductStores {
        fn new() -> Self {
            Self {
                livemorph: MemoryGenerationStore::new(100.0, 3.5),
                secondary: MemoryGenerationStore::new(100.0, 3.5),
            }
        }

        fn for_product(
            &mut self,
            product: crate::product::ProductId,
        ) -> &mut MemoryGenerationStore {
            match product {
                crate::product::ProductId::LiveMorph => &mut self.livemorph,
                crate::product::ProductId::Secondary => &mut self.secondary,
            }
        }

        fn assert_other_store_untouched(&self, product: crate::product::ProductId) {
            let other = match product {
                crate::product::ProductId::LiveMorph => &self.secondary,
                crate::product::ProductId::Secondary => &self.livemorph,
            };
            assert_eq!(other.debit_writes, 0);
            assert_eq!((other.credit, other.bonus), (100.0, 3.5));
        }
    }

    fn assert_only_seconds_ten_and_eleven_were_charged(store: &MemoryGenerationStore) {
        assert_eq!(store.operations.len(), 2);
        assert_eq!(store.debit_writes, 2);
        assert_eq!(store.budget_seconds.len(), 2);
        assert_eq!(store.usage_ledger.len(), 2);
        assert_eq!(store.budget_seconds(), 2.0);
        assert_eq!(store.reported_charge, 4.0);
        assert!((store.credit - 99.5).abs() < 1e-9);
        assert!(store.bonus.abs() < 1e-9);
        assert!(store.budget_seconds.contains_key("decart-1:second:10"));
        assert!(store.budget_seconds.contains_key("decart-1:second:11"));
        let restored = store
            .operations
            .values()
            .fold((0.0, 0.0), |(credit, bonus), split| {
                (credit + split.credit, bonus + split.bonus)
            });
        assert!((restored.0 - 0.5).abs() < 1e-9);
        assert!((restored.1 - 3.5).abs() < 1e-9);
    }

    #[test]
    fn tick_telemetry_failure_replays_seconds_instead_of_cumulative_overcharge() {
        for product in [
            crate::product::ProductId::LiveMorph,
            crate::product::ProductId::Secondary,
        ] {
            let mut stores = MemoryProductStores::new();
            {
                let store = stores.for_product(product);
                store.watermarks.insert("ws-1".into(), 9.0);

                // Second 10 is durably debited, but its session write fails.
                assert_eq!(
                    store.generation_event("decart-1", "ws-1", 9.0, 10.0, false, true, 2.0),
                    9.0
                );
                assert_eq!(store.debit_writes, 1);
                assert_eq!(store.budget_seconds(), 1.0);
                assert_eq!(store.reported_charge, 0.0);

                // Tick 11 retries second 10 under the SAME id and adds only 11.
                // A cumulative two-second charge under `tick:11` would debit 3
                // seconds in total; the correct total here is exactly two.
                assert_eq!(
                    store.generation_event("decart-1", "ws-1", 9.0, 11.0, false, false, 2.0),
                    11.0
                );
                assert_only_seconds_ten_and_eleven_were_charged(store);
                assert_eq!(store.watermarks["ws-1"], 11.0);
            }
            stores.assert_other_store_untouched(product);
        }
    }

    #[test]
    fn generation_ended_replays_orphaned_tick_and_final_charges_exactly_once() {
        for product in [
            crate::product::ProductId::LiveMorph,
            crate::product::ProductId::Secondary,
        ] {
            let mut stores = MemoryProductStores::new();
            {
                let store = stores.for_product(product);
                store.watermarks.insert("ws-1".into(), 9.0);
                assert_eq!(
                    store.generation_event("decart-1", "ws-1", 9.0, 10.0, false, true, 2.0),
                    9.0
                );
                // The first final also loses telemetry after both seconds debit.
                assert_eq!(
                    store.generation_event("decart-1", "ws-1", 9.0, 11.0, true, true, 2.0),
                    9.0
                );
                assert_eq!(store.debit_writes, 2);
                assert_eq!(store.reported_charge, 0.0);

                // Repeating generation_ended replays 10 and 11; neither creates
                // another wallet debit, budget burn, or usage ledger row.
                assert_eq!(
                    store.generation_event("decart-1", "ws-1", 9.0, 11.0, true, false, 2.0),
                    11.0
                );
                assert_only_seconds_ten_and_eleven_were_charged(store);
            }
            stores.assert_other_store_untouched(product);
        }
    }

    #[test]
    fn reconnect_recovers_watermark_without_changing_charge_or_ledger_identity() {
        for product in [
            crate::product::ProductId::LiveMorph,
            crate::product::ProductId::Secondary,
        ] {
            let mut stores = MemoryProductStores::new();
            {
                let store = stores.for_product(product);
                store.watermarks.insert("ws-old".into(), 9.0);
                assert_eq!(
                    store.generation_event("decart-1", "ws-old", 9.0, 10.0, false, true, 2.0),
                    9.0
                );

                // A new WS row resumes only the last successfully committed
                // watermark. Billing identity remains Decart's stable epoch.
                let recovered = store.watermarks["ws-old"];
                assert_eq!(recovered, 9.0);
                assert_eq!(
                    store
                        .generation_event("decart-1", "ws-new", recovered, 11.0, false, false, 2.0),
                    11.0
                );
                assert_only_seconds_ten_and_eleven_were_charged(store);
                assert_eq!(store.watermarks["ws-old"], 9.0);
                assert_eq!(store.watermarks["ws-new"], 11.0);
                assert!(store.operations.keys().all(|id| {
                    id.starts_with("user-1:decart-1:decart-1:second:")
                        && !id.contains("ws-old")
                        && !id.contains("ws-new")
                }));
                assert!(store.usage_ledger.contains("decart-1:decart-1:second:10"));
                assert!(store.usage_ledger.contains("decart-1:decart-1:second:11"));
            }
            stores.assert_other_store_untouched(product);
        }
    }

    #[test]
    fn fractional_ticks_do_not_create_overlapping_retry_ranges() {
        let mut store = MemoryGenerationStore::new(100.0, 3.5);
        store.watermarks.insert("ws-1".into(), 9.0);
        // Non-terminal 10.5 bills only complete second 10. Its telemetry fails.
        assert_eq!(
            store.generation_event("decart-1", "ws-1", 9.0, 10.5, false, true, 2.0),
            9.0
        );
        assert_eq!(store.budget_seconds(), 1.0);
        assert!(!store.budget_seconds.contains_key("decart-1:second:10.5"));

        // Tick 11 therefore has no fractional [10,10.5] charge to overlap;
        // it replays second 10 and adds the canonical [10,11] second.
        assert_eq!(
            store.generation_event("decart-1", "ws-1", 9.0, 11.0, false, false, 2.0),
            11.0
        );
        assert_only_seconds_ten_and_eleven_were_charged(&store);

        let final_plan = generation_charge_plan("decart-1", 10.0, 10.5, true);
        assert_eq!(final_plan.watermark, 10.5);
        assert_eq!(final_plan.charges.len(), 1);
        assert_eq!(final_plan.charges[0].charge_id, "decart-1:second:10.5");
        assert_eq!(final_plan.charges[0].delta_secs, 0.5);
        assert_eq!(
            final_plan,
            generation_charge_plan("decart-1", 10.0, 10.5, true),
            "an exact terminal retry has a deterministic tail id"
        );
    }

    struct MemoryChargeStore {
        credit: f64,
        bonus: f64,
        operations: std::collections::HashMap<String, ChargeSplit>,
        refunded: std::collections::HashSet<String>,
        ledger: Vec<CreditLedgerEntry>,
        debit_writes: usize,
        refund_writes: usize,
        budget_attempts: usize,
    }

    impl MemoryChargeStore {
        fn new(credit: f64, bonus: f64) -> Self {
            Self {
                credit,
                bonus,
                operations: std::collections::HashMap::new(),
                refunded: std::collections::HashSet::new(),
                ledger: Vec::new(),
                debit_writes: 0,
                refund_writes: 0,
                budget_attempts: 0,
            }
        }

        fn record_refund_ledger(&mut self, operation_id: &str, ledger_ref: &str) {
            let split = self.operations[operation_id];
            let entry = refund_ledger_entry(
                "user-1",
                operation_id,
                ledger_ref,
                split,
                self.credit + self.bonus,
            );
            // Model both production idempotency guards: deterministic _id and
            // the unique (ref_id, kind) ledger index.
            if !self.ledger.iter().any(|existing| {
                existing.id == entry.id
                    || (existing.kind == entry.kind && existing.ref_id == entry.ref_id)
            }) {
                self.ledger.push(entry);
            }
        }

        /// Exercise the charge/compensation state machine with a budget double
        /// that always fails; no MongoDB or external provider is involved.
        fn failing_budget_charge(
            &mut self,
            operation_id: &str,
            charge_id: &str,
            ledger_ref: &str,
            amount: f64,
        ) -> Result<(), &'static str> {
            if self.refunded.contains(charge_id) {
                self.record_refund_ledger(operation_id, ledger_ref);
                return Err("already_refunded");
            }

            let split = if let Some(split) = self.operations.get(operation_id) {
                *split
            } else {
                let split = ChargeSplit::bonus_first(self.bonus, amount);
                self.credit -= split.credit;
                self.bonus -= split.bonus;
                self.operations.insert(operation_id.to_string(), split);
                self.debit_writes += 1;
                split
            };

            // The injected platform-budget debit always fails here.
            self.budget_attempts += 1;
            if self.refunded.insert(charge_id.to_string()) {
                let (credit, bonus) = split.restore(self.credit, self.bonus);
                self.credit = credit;
                self.bonus = bonus;
                self.refund_writes += 1;
            }
            self.record_refund_ledger(operation_id, ledger_ref);
            Err("platform_budget_exhausted")
        }
    }

    fn mixed_balance_operation() -> (MemoryChargeStore, String, String) {
        let operation_id = charge_operation_id("user-1", "session-1", "epoch:tick:5");
        let ledger_ref = charge_ledger_ref("session-1", "epoch:tick:5");
        (MemoryChargeStore::new(12.5, 4.25), operation_id, ledger_ref)
    }

    #[test]
    fn mixed_balance_refund_restores_the_exact_original_split() {
        let (mut store, operation_id, ledger_ref) = mixed_balance_operation();
        let error = store
            .failing_budget_charge(&operation_id, "epoch:tick:5", &ledger_ref, 6.0)
            .unwrap_err();

        assert_eq!(error, "platform_budget_exhausted");
        assert_eq!(
            store.operations[&operation_id],
            ChargeSplit {
                bonus: 4.25,
                credit: 1.75,
            }
        );
        assert_eq!((store.credit, store.bonus), (12.5, 4.25));
        assert_eq!((store.debit_writes, store.refund_writes), (1, 1));
    }

    #[test]
    fn budget_failure_creates_only_one_refund_ledger_entry() {
        let (mut store, operation_id, ledger_ref) = mixed_balance_operation();
        for _ in 0..3 {
            assert!(store
                .failing_budget_charge(&operation_id, "epoch:tick:5", &ledger_ref, 6.0)
                .is_err());
        }

        assert_eq!(store.ledger.len(), 1);
        let refund = &store.ledger[0];
        assert_eq!(refund.kind, "refund");
        assert_eq!(refund.delta, 6.0);
        assert_eq!(refund.balance_after, 16.75);
        assert_eq!(refund.ref_id.as_deref(), Some(ledger_ref.as_str()));
        assert_eq!(refund.id, format!("{operation_id}:refund"));
        assert_eq!((store.credit, store.bonus), (12.5, 4.25));
    }

    #[test]
    fn refunded_retry_repairs_audit_without_another_debit_refund_cycle() {
        let (mut store, operation_id, ledger_ref) = mixed_balance_operation();
        assert!(store
            .failing_budget_charge(&operation_id, "epoch:tick:5", &ledger_ref, 6.0)
            .is_err());

        // Simulate a crash that lost the audit row after the atomic refund.
        store.ledger.clear();
        for _ in 0..4 {
            assert_eq!(
                store
                    .failing_budget_charge(&operation_id, "epoch:tick:5", &ledger_ref, 6.0)
                    .unwrap_err(),
                "already_refunded"
            );
        }

        assert_eq!((store.debit_writes, store.refund_writes), (1, 1));
        assert_eq!(store.budget_attempts, 1);
        assert_eq!(store.operations.len(), 1);
        assert_eq!(store.refunded.len(), 1);
        assert_eq!(store.ledger.len(), 1);
        assert_eq!((store.credit, store.bonus), (12.5, 4.25));
    }
}

/// Focused execution regressions for the realtime remediations. These are kept
/// separate from the broader billing state-machine suite above.
#[cfg(test)]
mod auth_realtime_remediation_tests {
    use super::*;

    #[test]
    fn livekit_subprotocol_carries_credential_without_negotiating_the_secret() {
        let credential = "a".repeat(64);
        let parsed = parse_livekit_protocols(Some(&format!(
            "livekit, livemorph-auth.{credential}"
        )))
        .unwrap();
        assert_eq!(parsed.credential.as_deref(), Some(credential.as_str()));
        assert_eq!(parsed.negotiate, Some("livekit"));

        let sdk_form = parse_livekit_protocols(Some(&format!("api_key.{credential}"))).unwrap();
        assert_eq!(sdk_form.credential.as_deref(), Some(credential.as_str()));
        assert_eq!(sdk_form.negotiate, None);
        assert!(parse_livekit_protocols(Some("livemorph-auth.one, api_key.two")).is_err());
    }

    #[test]
    fn wallet_storage_errors_are_not_confirmed_budget_exhaustion() {
        let storage = crate::error::AppError::Internal("database error".into());
        assert!(!is_confirmed_platform_budget_exhaustion(&storage));
        let exhausted = crate::error::AppError::PaymentRequired("wallet empty".into());
        assert!(is_confirmed_platform_budget_exhaustion(&exhausted));
    }

    #[tokio::test]
    async fn signaling_backpressure_returns_terminal_failure() {
        let (tx, mut rx) = mpsc::channel::<String>(1);
        let budget = ByteBudget::new(1024);
        assert!(forward_signaling_frame(
            &budget,
            &tx,
            "offer-first".into(),
            std::time::Duration::from_millis(20),
        )
        .await);
        assert!(!forward_signaling_frame(
            &budget,
            &tx,
            "ice-would-be-lost".into(),
            std::time::Duration::from_millis(20),
        )
        .await);
        assert_eq!(rx.recv().await.unwrap(), "offer-first");

        let (closed_tx, closed_rx) = mpsc::channel::<String>(1);
        drop(closed_rx);
        assert!(!forward_signaling_frame(
            &ByteBudget::new(1024),
            &closed_tx,
            "offer-closed".into(),
            std::time::Duration::from_millis(20),
        )
        .await);
    }

    #[tokio::test]
    async fn rest_close_signals_proxy_stop_promptly() {
        let tasks = ProxyTasks::default();
        let (stop_tx, mut stop_rx) = watch::channel(false);
        tasks.register_stop_only("session-stop", stop_tx);
        tokio::time::timeout(
            std::time::Duration::from_millis(100),
            tasks.close_session("session-stop"),
        )
        .await
        .expect("close must not wait on socket backpressure");
        tokio::time::timeout(
            std::time::Duration::from_millis(100),
            wait_for_stop(&mut stop_rx),
        )
        .await
        .expect("proxy stop branch wakes immediately");
    }

    #[tokio::test]
    #[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
    async fn watermark_recovery_cannot_read_another_users_session() {
        let suffix = uuid::Uuid::new_v4().simple().to_string();
        let mut cfg: Config = serde_json::from_value(json!({
            "mongodb_uri": "mongodb://127.0.0.1:27017",
            "jwt_secret": "watermark-regression-secret-not-for-production",
            "decart_api_key": "not-used",
            "rust_env": "test"
        }))
        .unwrap();
        cfg.mongodb_uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI").unwrap();
        cfg.mongodb_db = format!("watermark_primary_{suffix}");
        cfg.mongodb_db_secondary = format!("watermark_secondary_{suffix}");
        cfg.seed_starter_catalog = false;
        let db = Db::connect(&cfg).await.unwrap();
        let sessions = session_coll(&db, crate::product::ProductId::LiveMorph);
        sessions
            .insert_many(vec![
                doc! {
                    "_id": "owner-old", "user_id": "owner", "decart_session_id": "shared-room",
                    "billed_watermark": 12.0, "started_at": Utc::now() - chrono::Duration::seconds(2),
                },
                doc! {
                    "_id": "other-new", "user_id": "other", "decart_session_id": "shared-room",
                    "billed_watermark": 99.0, "started_at": Utc::now(),
                },
            ])
            .await
            .unwrap();
        assert_eq!(
            previous_billing_watermark(
                &db,
                crate::product::ProductId::LiveMorph,
                "owner",
                "owner-new",
                "shared-room",
            )
            .await,
            Some(12.0)
        );
        db.db.drop().await.unwrap();
        db.db_secondary.drop().await.unwrap();
    }

    #[tokio::test]
    #[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
    async fn production_billing_replay_persists_debit_wallet_and_ledger_only_once() {
        let suffix = uuid::Uuid::new_v4().simple().to_string();
        let mut cfg: Config = serde_json::from_value(json!({
            "mongodb_uri": "mongodb://127.0.0.1:27017",
            "jwt_secret": "billing-replay-secret-not-for-production",
            "decart_api_key": "not-used",
            "rust_env": "test"
        }))
        .unwrap();
        cfg.mongodb_uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI").unwrap();
        cfg.mongodb_db = format!("billing_replay_primary_{suffix}");
        cfg.mongodb_db_secondary = format!("billing_replay_secondary_{suffix}");
        cfg.seed_starter_catalog = false;
        cfg.allow_credits_adjust = false;
        let db = Db::connect(&cfg).await.unwrap();
        let mut user = crate::models::User::new(
            "billing-replay@example.test".into(),
            None,
            2.0,
        );
        user.id = "billing-replay-user".into();
        user.credit_balance = 100.0;
        db.users().insert_one(&user).await.unwrap();
        let wallet = db.db.collection::<Document>("platform_wallet");
        wallet
            .insert_one(doc! {
                "_id": "platform",
                "decart_budget_usd": 10.0,
                "revenue_usd": 0.0,
                "updated_at": Utc::now(),
            })
            .await
            .unwrap();

        for _ in 0..2 {
            let completed = charge_generation_seconds(
                &db,
                &cfg,
                &user.id,
                "decart-replay",
                9.0,
                11.0,
                false,
                2.0,
                crate::product::ProductId::LiveMorph,
            )
            .await
            .expect("production charge and exact replay succeed");
            assert_eq!(completed.watermark, 11.0);
            assert_eq!(completed.charge, 4.0);
        }

        let persisted_user = db.users().find_one(doc! { "_id": &user.id }).await.unwrap().unwrap();
        assert_eq!(persisted_user.total_credits(), 98.0);
        assert_eq!(persisted_user.bonus_balance, 0.0);
        let wallet = wallet.find_one(doc! { "_id": "platform" }).await.unwrap().unwrap();
        let expected_budget = 10.0 - 2.0 * cfg.decart_usd_per_second;
        assert!((wallet.get_f64("decart_budget_usd").unwrap() - expected_budget).abs() < 1e-9);
        assert_eq!(wallet.get_array("billed_charges").unwrap().len(), 2);
        assert_eq!(
            db.ledger()
                .count_documents(doc! { "user_id": &user.id, "kind": "usage" })
                .await
                .unwrap(),
            2
        );
        db.db.drop().await.unwrap();
        db.db_secondary.drop().await.unwrap();
    }
}

#[cfg(test)]
mod verified_rtc_defect_tests {
    use super::*;

    #[test]
    fn quiet_native_sdk_pongs_keep_session_alive_beyond_ninety_seconds() {
        // Drive the production liveness schedule with synthetic timestamps:
        // no wall-clock sleep, no Tokio test-util feature, and no shortened
        // production timeout. Each ping is followed only by its protocol pong.
        let started = tokio::time::Instant::now();
        let mut liveness = ClientControlLiveness::new(started);
        for seconds in [30_u64, 60, 90, 120] {
            let ping_at = started + std::time::Duration::from_secs(seconds);
            assert_eq!(liveness.next_ping, ping_at);
            assert!(ping_at < liveness.silence_deadline());
            liveness.ping_sent(ping_at);
            assert_eq!(
                liveness.next_ping,
                ping_at + std::time::Duration::from_secs(30)
            );
            // AggregatedMessage::Pong follows this same frame_received path.
            liveness.frame_received(ping_at);
            assert_eq!(
                liveness.silence_deadline(),
                ping_at + std::time::Duration::from_secs(90)
            );
        }
        let quiet_duration = std::time::Duration::from_secs(121);
        assert!(quiet_duration > std::time::Duration::from_secs(90));
        assert!(started + quiet_duration < liveness.silence_deadline());

        let without_pongs = ClientControlLiveness::new(started);
        assert_eq!(
            without_pongs.silence_deadline(),
            started + std::time::Duration::from_secs(90)
        );
    }

    #[tokio::test]
    async fn control_read_originates_due_ping_and_accepts_its_pong_without_sleeping() {
        let (frame_tx, frame_rx) = mpsc::channel::<Result<actix_ws::AggregatedMessage, actix_ws::ProtocolError>>(1);
        let mut frames = Box::pin(futures_util::stream::unfold(frame_rx, |mut rx| async {
            rx.recv().await.map(|frame| (frame, rx))
        }));
        let started = tokio::time::Instant::now();
        let mut liveness = ClientControlLiveness::new(started);
        // Make the production 30-second timer due synthetically. The ping
        // callback supplies only a protocol pong, just like the quiet native SDK.
        liveness.next_ping = started - std::time::Duration::from_nanos(1);
        let pings = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let pings_in_callback = pings.clone();
        let frame = tokio::time::timeout(
            std::time::Duration::from_millis(100),
            next_client_frame(&mut frames, &mut liveness, || {
                pings_in_callback.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                frame_tx
                    .try_send(Ok(actix_ws::AggregatedMessage::Pong(
                        bytes::Bytes::from_static(b"livemorph-rtc"),
                    )))
                    .unwrap();
                async { true }
            }),
        )
        .await
        .expect("a due ping and immediate pong must not wait for the 90-second timeout")
        .expect("pong keeps the control read open");

        assert!(matches!(
            frame,
            Ok(actix_ws::AggregatedMessage::Pong(_))
        ));
        assert_eq!(pings.load(std::sync::atomic::Ordering::SeqCst), 1);
        assert!(liveness.last_activity >= started);
        assert!(liveness.next_ping >= started + std::time::Duration::from_secs(30));
        assert!(liveness.next_ping < started + std::time::Duration::from_secs(31));
        assert_eq!(
            liveness.silence_deadline(),
            liveness.last_activity + std::time::Duration::from_secs(90)
        );
    }

    #[tokio::test]
    async fn failed_control_ping_is_terminal_without_waiting_for_silence_timeout() {
        let mut frames = futures_util::stream::pending::<
            Result<actix_ws::AggregatedMessage, actix_ws::ProtocolError>,
        >();
        let started = tokio::time::Instant::now();
        let mut liveness = ClientControlLiveness::new(started);
        liveness.next_ping = started - std::time::Duration::from_nanos(1);
        let result = tokio::time::timeout(
            std::time::Duration::from_millis(100),
            next_client_frame(&mut frames, &mut liveness, || async { false }),
        )
        .await
        .expect("failed bounded ping write must finish the read promptly");
        assert!(result.is_none());
    }

    #[test]
    fn decart_033_validation_failures_use_correlated_nonfatal_command_acks() {
        let original = "x".repeat(4001);
        assert_eq!(
            nonfatal_validation_event(Some("prompt"), Some(&original), "prompt_too_long"),
            json!({
                "type": "prompt_ack",
                "prompt": original,
                "success": false,
                "error": "prompt_too_long",
            })
        );
        // The pinned setImageData/setImageRef waiters match SetImageAck by
        // type alone. No synthetic prompt or image identifier is required.
        assert_eq!(
            nonfatal_validation_event(
                Some("set_image"),
                Some(&original),
                "prompt_too_long",
            ),
            json!({ "type": "set_image_ack", "success": false, "error": "prompt_too_long" })
        );
        for event in [
            nonfatal_validation_event(None, None, "invalid_json"),
            nonfatal_validation_event(Some("unexpected"), None, "unknown_message_type"),
            nonfatal_validation_event(Some("prompt"), Some("original"), "frame_too_large"),
        ] {
            assert_ne!(event.get("type").and_then(Value::as_str), Some("error"));
            assert_eq!(event.get("success").and_then(Value::as_bool), Some(false));
        }
    }

    #[test]
    fn decart_033_prompt_correlator_repairs_success_and_error_acks() {
        let correlator = PromptAckCorrelator::default();
        assert!(correlator.track("first prompt"));
        let mut success = json!({ "type": "prompt_ack", "success": true });
        assert!(correlator.correlate(&mut success));
        assert_eq!(
            success,
            json!({ "type": "prompt_ack", "prompt": "first prompt", "success": true })
        );

        assert!(correlator.track("rejected prompt"));
        let mut failure = json!({
            "type": "prompt_ack",
            "success": false,
            "error": "provider_validation",
        });
        assert!(correlator.correlate(&mut failure));
        assert_eq!(failure["prompt"], "rejected prompt");
        assert_eq!(failure["error"], "provider_validation");

        // set_image_ack is already compatible and must pass through untouched.
        let mut image = json!({ "type": "set_image_ack", "success": true });
        assert!(!correlator.correlate(&mut image));
        assert_eq!(image, json!({ "type": "set_image_ack", "success": true }));
    }
}
