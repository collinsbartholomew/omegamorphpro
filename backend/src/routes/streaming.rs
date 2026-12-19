//! Unified streaming routes – product aware via headers.
//! Single canonical registration under /api/v1.

use crate::auth::middleware::require_user;
use crate::config::Config;
use crate::db::{new_id, Db};
use crate::error::{AppError, AppResult};
use crate::product::ProductId;
use actix_web::{get, post, web, HttpRequest, HttpResponse};
use chrono::Utc;
use mongodb::bson::doc;
use serde::Deserialize;
use serde_json::json;
use std::sync::Arc;

pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(session_start)
        .service(session_end)
        .service(background_presets)
        .service(background_select);
}

fn product(req: &HttpRequest) -> ProductId {
    ProductId::from_request(req)
}

fn users_coll(db: &Db, p: ProductId) -> mongodb::Collection<crate::models::User> {
    match p {
        ProductId::Secondary => db.users_secondary(),
        ProductId::LiveMorph => db.users(),
    }
}

/// Admission must fund the first complete billing tick, not merely satisfy the
/// operator's lower minimum-balance floor. Keep this calculation shared by REST
/// and WS so an HD intent cannot pass one gate and fail only after generation.
pub fn required_credits_to_start(cfg: &Config, tier: &str) -> f64 {
    let multiplier = if tier == "hd" { cfg.hd_credit_multiplier } else { 1.0 };
    cfg.min_credits_to_start.max(cfg.credits_per_second * multiplier)
}

pub fn admission_credits_sufficient(balance: f64, cfg: &Config, tier: &str) -> bool {
    balance >= required_credits_to_start(cfg, tier)
}

fn activity_stale_filter(cutoff: chrono::DateTime<Utc>) -> mongodb::bson::Document {
    doc! {
        "$or": [
            { "last_activity_at": { "$lt": cutoff } },
            { "last_activity_at": { "$exists": false }, "started_at": { "$lt": cutoff } },
        ],
    }
}

pub fn stale_session_filter(cutoff: chrono::DateTime<Utc>) -> mongodb::bson::Document {
    doc! {
        "status": { "$in": ["connecting", "generating", "live"] },
        "$or": activity_stale_filter(cutoff).get_array("$or").unwrap().clone(),
    }
}

/// Startup has two different kinds of lifecycle evidence. WS rows can be
/// declared orphaned after the heartbeat-aware inactivity cutoff, while an
/// unconnected REST intent remains usable until its 300-second credential (or
/// the legacy intent-timeout fallback) expires. A consumed intent is reaped by
/// activity, not by its already-consumed credential's expiry.
pub fn startup_orphan_session_filter(
    now: chrono::DateTime<Utc>,
    instance_id: &str,
    single_instance: bool,
) -> mongodb::bson::Document {
    let ws_inactive = now - chrono::Duration::seconds(90);
    let intent_stale = now - chrono::Duration::seconds(300);
    // Rows without an instance id must be judged by the same heartbeat
    // evidence as every other replica. `activity_stale_filter` falls back to
    // started_at only when last_activity_at is absent, so legacy rows still
    // expire without allowing an old-but-heartbeating WS to be killed.
    let mut ws_orphans = vec![
        doc! { "instance_id": instance_id },
        activity_stale_filter(ws_inactive),
    ];
    if single_instance {
        ws_orphans.push(doc! { "started_at": { "$lt": now } });
    }
    let ws_filter = doc! {
        "status": { "$in": ["connecting", "generating"] },
        "$or": ws_orphans,
    };
    // The activity guard also protects a legacy JWT-linked intent whose
    // credential was never consumed: its quiet native WS refreshes this row on
    // every pong, so startup cannot confuse it with an unconnected intent.
    let expired_unconnected = doc! {
        "status": "live",
        "handshake_consumed_at": { "$exists": false },
        "handshake_expires_at": { "$lte": now },
        "$or": activity_stale_filter(ws_inactive).get_array("$or").unwrap().clone(),
    };
    let legacy_unconnected = doc! {
        "status": "live",
        "handshake_consumed_at": { "$exists": false },
        "handshake_expires_at": { "$exists": false },
        "$or": activity_stale_filter(intent_stale).get_array("$or").unwrap().clone(),
    };
    let inactive_connected = doc! {
        "status": "live",
        "handshake_consumed_at": { "$exists": true },
        "$or": activity_stale_filter(intent_stale).get_array("$or").unwrap().clone(),
    };
    doc! { "$or": [ws_filter, expired_unconnected, legacy_unconnected, inactive_connected] }
}

/// Touch both rows of the REST-intent/WS topology, scoped to their owner and
/// current live states. Upstream-only traffic therefore keeps the parent intent
/// alive too, and an ended/reused intent id can never be resurrected.
pub async fn touch_linked_session_activity(
    db: &Db,
    product_id: ProductId,
    user_id: &str,
    ws_session_id: &str,
    intent_id: Option<&str>,
    now: bson::DateTime,
) -> Result<(), mongodb::error::Error> {
    let sessions = match product_id {
        ProductId::Secondary => db.sessions_secondary(),
        ProductId::LiveMorph => db.db.collection("morph_sessions"),
    };
    let touched_ws = sessions
        .update_one(
            doc! {
                "_id": ws_session_id,
                "user_id": user_id,
                "status": { "$in": ["connecting", "generating"] },
            },
            doc! { "$set": { "last_activity_at": now } },
        )
        .await?;
    if touched_ws.matched_count == 0 {
        return Ok(());
    }
    if let Some(intent_id) = intent_id {
        sessions
            .update_one(
                doc! { "_id": intent_id, "user_id": user_id, "status": "live" },
                doc! { "$set": { "last_activity_at": now } },
            )
            .await?;
    }
    Ok(())
}

pub async fn claim_session_slot(
    users: &mongodb::Collection<crate::models::User>,
    user_id: &str,
    max_concurrent: i64,
) -> Result<mongodb::results::UpdateResult, mongodb::error::Error> {
    users
        .update_one(
            doc! {
                "_id": user_id,
                "$expr": { "$and": [
                    { "$lt": [{ "$ifNull": ["$active_sessions", 0] }, max_concurrent] },
                    { "$eq": [{ "$size": { "$ifNull": ["$stopping_session_ids", []] } }, 0] },
                ] },
            },
            doc! { "$inc": { "active_sessions": 1, "session_claim_epoch": 1 } },
        )
        .await
}

/// Commit ownership only while the row is still connecting. A REST end that
/// wins before this write makes it match zero rows; callers must roll back the
/// corresponding user counter increment instead of running an ended session.
pub async fn commit_connecting_slot(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    user_id: &str,
    ws_session_id: &str,
) -> Result<bool, mongodb::error::Error> {
    let result = sessions
        .update_one(
            doc! { "_id": ws_session_id, "user_id": user_id, "status": "connecting" },
            doc! { "$set": { "slot_claimed": true } },
        )
        .await?;
    Ok(result.matched_count > 0)
}

/// Rechecked AFTER registry insertion. If REST end raced the pre-registration
/// window, either this check fails or the registered stop channel is already
/// signaled before `run_proxy` can dial upstream.
pub async fn registration_is_live(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    user_id: &str,
    ws_session_id: &str,
    intent_id: Option<&str>,
) -> Result<bool, mongodb::error::Error> {
    let ws_live = sessions
        .count_documents(doc! {
            "_id": ws_session_id,
            "user_id": user_id,
            "status": "connecting",
        })
        .await?
        > 0;
    if !ws_live {
        return Ok(false);
    }
    if let Some(intent_id) = intent_id {
        return Ok(sessions
            .count_documents(doc! {
                "_id": intent_id,
                "user_id": user_id,
                "status": "live",
            })
            .await?
            > 0);
    }
    Ok(true)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionRevocation {
    Continue,
    End(&'static str),
}

const REVOCATION_LOOKUP_ATTEMPTS: usize = 3;
const REVOCATION_LOOKUP_TIMEOUT: std::time::Duration = std::time::Duration::from_millis(750);

/// A failed Mongo lookup is not evidence of revocation. Retry a small, bounded
/// budget and return the error to the caller, which keeps the healthy proxy
/// alive and tries again on its next scheduled check.
async fn revocation_lookup_with_retry<T, F, Fut>(
    label: &'static str,
    mut operation: F,
) -> anyhow::Result<T>
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = Result<T, mongodb::error::Error>>,
{
    let mut last_error = "lookup did not run".to_string();
    for attempt in 0..REVOCATION_LOOKUP_ATTEMPTS {
        match tokio::time::timeout(REVOCATION_LOOKUP_TIMEOUT, operation()).await {
            Ok(Ok(value)) => return Ok(value),
            Ok(Err(error)) => last_error = error.to_string(),
            Err(_) => last_error = format!("{label} timed out"),
        }
        if attempt + 1 < REVOCATION_LOOKUP_ATTEMPTS {
            tokio::time::sleep(std::time::Duration::from_millis(50 * (attempt + 1) as u64))
                .await;
        }
    }
    Err(anyhow::anyhow!(last_error))
}

pub async fn check_live_intent_revocation(
    db: &Db,
    product_id: ProductId,
    user_id: &str,
    intent_id: &str,
) -> SessionRevocation {
    let sessions = match product_id {
        ProductId::Secondary => db.sessions_secondary(),
        ProductId::LiveMorph => db.db.collection("morph_sessions"),
    };
    let intent_live = revocation_lookup_with_retry("realtime intent count", || async {
        sessions
            .count_documents(doc! {
                "_id": intent_id,
                "user_id": user_id,
                "status": "live",
            })
            .await
    })
    .await;
    match intent_live {
        Ok(0) => SessionRevocation::End("intent_ended"),
        Ok(_) => SessionRevocation::Continue,
        Err(error) => {
            tracing::warn!(error = %error, intent = intent_id, "intent revocation lookup failed; keeping session alive");
            SessionRevocation::Continue
        }
    }
}

/// Check every revocation source explicitly. Only a successful zero-row count
/// or a successfully loaded inactive/version-mismatched/missing user can end a
/// session. Storage failures are retryable and always produce `Continue`.
pub async fn check_session_revocation(
    db: &Db,
    product_id: ProductId,
    user_id: &str,
    ws_session_id: &str,
    intent_id: Option<&str>,
    token_version: i64,
    check_identity: bool,
) -> SessionRevocation {
    let sessions = match product_id {
        ProductId::Secondary => db.sessions_secondary(),
        ProductId::LiveMorph => db.db.collection("morph_sessions"),
    };
    let ws_live = revocation_lookup_with_retry("realtime WS row count", || async {
        sessions
            .count_documents(doc! {
                "_id": ws_session_id,
                "user_id": user_id,
                "status": { "$in": ["connecting", "generating"] },
            })
            .await
    })
    .await;
    match ws_live {
        Ok(0) => return SessionRevocation::End("session_ended"),
        Ok(_) => {}
        Err(error) => {
            tracing::warn!(error = %error, session = ws_session_id, "WS liveness lookup failed; keeping session alive");
            return SessionRevocation::Continue;
        }
    }
    if !check_identity {
        return SessionRevocation::Continue;
    }

    let users = users_coll(db, product_id);
    let user = revocation_lookup_with_retry("realtime user lookup", || async {
        users.find_one(doc! { "_id": user_id }).await
    })
    .await;
    match user {
        Ok(Some(user)) if user.is_active && user.token_version == token_version => {}
        Ok(_) => return SessionRevocation::End("session_revoked"),
        Err(error) => {
            tracing::warn!(error = %error, session = ws_session_id, "user revocation lookup failed; keeping session alive");
            return SessionRevocation::Continue;
        }
    }

    if let Some(intent_id) = intent_id {
        match check_live_intent_revocation(db, product_id, user_id, intent_id).await {
            SessionRevocation::Continue => {}
            terminal => return terminal,
        }
    }
    SessionRevocation::Continue
}

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct SessionEndOutcome {
    pub transitioned: bool,
    pub slot_released: bool,
}

/// REST may have read `connecting` immediately before another replica's first
/// provider event changed the row to `generating`. Both states represent the
/// same owned upstream, so a direct WS end must accept either one rather than
/// turning that snapshot race into a successful no-op.
fn rest_end_status_filter(expected_status: &str) -> mongodb::bson::Bson {
    if expected_status == "connecting" || expected_status == "generating" {
        mongodb::bson::Bson::Document(doc! {
            "$in": ["connecting", "generating"],
        })
    } else {
        mongodb::bson::Bson::String(expected_status.to_string())
    }
}

pub async fn end_session_row_and_release(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    user_id: &str,
    session_id: &str,
    expected_status: &str,
    reason: &str,
) -> Result<SessionEndOutcome, mongodb::error::Error> {
    end_session_row_and_release_inner(
        sessions,
        users,
        user_id,
        session_id,
        rest_end_status_filter(expected_status),
        reason,
        None,
        None,
    )
    .await
}

/// Variant used by reapers/startup cleanup. The candidate predicate is checked
/// again in the atomic transition so a heartbeat or fresh claim between cursor
/// read and update cannot be ended from stale cleanup evidence.
pub async fn end_session_row_and_release_matching(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    user_id: &str,
    session_id: &str,
    expected_status: &str,
    reason: &str,
    matching: mongodb::bson::Document,
) -> Result<SessionEndOutcome, mongodb::error::Error> {
    end_session_row_and_release_inner(
        sessions,
        users,
        user_id,
        session_id,
        mongodb::bson::Bson::String(expected_status.to_string()),
        reason,
        Some(matching),
        None,
    )
    .await
}

#[doc(hidden)]
pub async fn end_session_row_and_release_with_barriers_for_test(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    user_id: &str,
    session_id: &str,
    expected_status: &str,
    reason: &str,
    transition_done: &tokio::sync::Barrier,
    continue_user_update: &tokio::sync::Barrier,
) -> Result<SessionEndOutcome, mongodb::error::Error> {
    end_session_row_and_release_inner(
        sessions,
        users,
        user_id,
        session_id,
        rest_end_status_filter(expected_status),
        reason,
        None,
        Some((transition_done, continue_user_update)),
    )
    .await
}

#[allow(clippy::too_many_arguments)]
async fn end_session_row_and_release_inner(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    user_id: &str,
    session_id: &str,
    expected_status: mongodb::bson::Bson,
    reason: &str,
    matching: Option<mongodb::bson::Document>,
    test_barriers: Option<(&tokio::sync::Barrier, &tokio::sync::Barrier)>,
) -> Result<SessionEndOutcome, mongodb::error::Error> {
    let now = bson::DateTime::from_chrono(Utc::now());
    let owns_slot = doc! { "$and": [
        { "$in": ["$status", ["connecting", "generating"]] },
        { "$ne": ["$slot_claimed", false] },
    ] };
    let base_filter =
        doc! { "_id": session_id, "user_id": user_id, "status": expected_status };
    let transition_filter = match matching {
        Some(matching) => doc! { "$and": [base_filter, matching] },
        None => base_filter,
    };
    let transitioned = sessions
        .find_one_and_update(
            transition_filter,
            vec![doc! { "$set": {
                "status": "ended",
                "ended_at": now,
                "end_reason": reason,
                "stop_pending": { "$cond": [owns_slot.clone(), true, false] },
                "stop_pending_at": { "$cond": [owns_slot, now, null] },
            } }],
        )
        .with_options(
            mongodb::options::FindOneAndUpdateOptions::builder()
                .return_document(mongodb::options::ReturnDocument::After)
                .build(),
        )
        .await?;
    let Some(row) = transitioned else {
        return Ok(SessionEndOutcome::default());
    };
    let slot_released = row.get_bool("stop_pending").unwrap_or(false);
    if let Some((transition_done, _)) = test_barriers {
        transition_done.wait().await;
    }
    if slot_released {
        if let Some((_, continue_user_update)) = test_barriers {
            continue_user_update.wait().await;
        }
        users
            .update_one(
                doc! { "_id": user_id },
                vec![doc! { "$set": {
                    "active_sessions": { "$max": [
                        { "$subtract": [{ "$ifNull": ["$active_sessions", 0] }, 1] }, 0
                    ] },
                    "stopping_session_ids": { "$setUnion": [
                        { "$ifNull": ["$stopping_session_ids", []] },
                        [session_id],
                    ] },
                } }],
            )
            .await?;
        // Acknowledgement may have completed before the add-to-set above. In
        // that order the proxy already proved teardown, so remove this late id
        // immediately. If ack is still pending it will pull the id instead.
        let acknowledged = sessions
            .find_one(doc! { "_id": session_id, "user_id": user_id })
            .await?
            .map(|row| !row.get_bool("stop_pending").unwrap_or(false))
            .unwrap_or(false);
        if acknowledged {
            finish_pending_session_stop(sessions, users, user_id, session_id).await?;
        }
    }
    Ok(SessionEndOutcome {
        transitioned: true,
        slot_released,
    })
}

async fn stop_matching_sessions(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    tasks: Option<&crate::realtime::ProxyTasks>,
    candidate_filter: mongodb::bson::Document,
    matching: mongodb::bson::Document,
    reason: &'static str,
) -> Result<u64, mongodb::error::Error> {
    use futures_util::TryStreamExt;
    let projection = mongodb::options::FindOptions::builder()
        .projection(doc! { "_id": 1, "user_id": 1, "status": 1 })
        .build();
    let mut cursor = sessions
        .find(candidate_filter)
        .with_options(projection)
        .await?;
    let mut transitioned_count = 0u64;
    while let Some(row) = cursor.try_next().await? {
        let (Ok(session_id), Ok(user_id), Ok(status)) = (
            row.get_str("_id"),
            row.get_str("user_id"),
            row.get_str("status"),
        ) else {
            continue;
        };
        let outcome = end_session_row_and_release_matching(
            sessions,
            users,
            user_id,
            session_id,
            status,
            reason,
            matching.clone(),
        )
        .await;
        let is_ws = status == "connecting" || status == "generating";
        let outcome = match outcome {
            Ok(outcome) => outcome,
            Err(error) => {
                // findOneAndUpdate can succeed and the following user update
                // can still fail. Never leave that ended, unacknowledged
                // upstream running merely because its durable tail needs a
                // retry. If the first write was itself ambiguous, stopping the
                // proxy is still fail-closed; its terminal path reconciles
                // ownership without releasing a slot twice.
                if is_ws {
                    if let Some(tasks) = tasks {
                        tasks.close_session(session_id).await;
                    }
                }
                return Err(error);
            }
        };
        if outcome.transitioned {
            transitioned_count += 1;
            // The durable transition now blocks every replacement claim. Only
            // after that barrier exists do we interrupt the old upstream; its
            // proxy acknowledgement releases the stopping id after teardown.
            if is_ws {
                if let Some(tasks) = tasks {
                    tasks.close_session(session_id).await;
                }
            }
        }
    }
    Ok(transitioned_count)
}

pub async fn reap_stale_sessions(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    tasks: Option<&crate::realtime::ProxyTasks>,
    cutoff: chrono::DateTime<Utc>,
) -> Result<u64, mongodb::error::Error> {
    stop_matching_sessions(
        sessions,
        users,
        tasks,
        stale_session_filter(cutoff),
        activity_stale_filter(cutoff),
        "reaper_timeout",
    )
    .await
}

pub async fn cleanup_startup_orphans(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    tasks: Option<&crate::realtime::ProxyTasks>,
    now: chrono::DateTime<Utc>,
    instance_id: &str,
    single_instance: bool,
) -> Result<u64, mongodb::error::Error> {
    let filter = startup_orphan_session_filter(now, instance_id, single_instance);
    stop_matching_sessions(
        sessions,
        users,
        tasks,
        filter.clone(),
        filter,
        "server_restart",
    )
    .await
}

pub async fn finish_pending_session_stop(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    user_id: &str,
    session_id: &str,
) -> Result<bool, mongodb::error::Error> {
    finish_pending_session_stop_inner(sessions, users, user_id, session_id, None).await
}

#[doc(hidden)]
pub async fn finish_pending_session_stop_with_barriers_for_test(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    user_id: &str,
    session_id: &str,
    first_write_done: &tokio::sync::Barrier,
    continue_user_pull: &tokio::sync::Barrier,
) -> Result<bool, mongodb::error::Error> {
    finish_pending_session_stop_inner(
        sessions,
        users,
        user_id,
        session_id,
        Some((first_write_done, continue_user_pull)),
    )
    .await
}

async fn finish_pending_session_stop_inner(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    user_id: &str,
    session_id: &str,
    test_barriers: Option<(&tokio::sync::Barrier, &tokio::sync::Barrier)>,
) -> Result<bool, mongodb::error::Error> {
    // Record the teardown acknowledgement before pulling the admission barrier.
    // This orders the two valid races with the REST late-add:
    //   * add before the pull -> this acknowledgement removes it;
    //   * add after the pull -> the adder observes stop_pending=false and pulls.
    // The inverse order had a third interleaving (pull, add/observe-pending,
    // clear) which stranded an acknowledged id until the next reconciler pass.
    // findAndModify also keeps failCommand(update) injection aimed at the user
    // mutation in the durable-failure regression rather than this session write.
    let cleared = sessions
        .find_one_and_update(
            doc! {
                "_id": session_id,
                "user_id": user_id,
                "status": "ended",
                "stop_pending": true,
            },
            doc! {
                "$set": { "stop_pending": false, "stopped_at": Utc::now() },
                "$unset": { "stop_pending_at": true },
            },
        )
        .await?;
    if let Some((first_write_done, continue_user_pull)) = test_barriers {
        first_write_done.wait().await;
        continue_user_pull.wait().await;
    }
    let pulled = users
        .update_one(
            doc! { "_id": user_id },
            doc! { "$pull": { "stopping_session_ids": session_id } },
        )
        .await?;
    Ok(pulled.modified_count > 0 || cleared.is_some())
}

pub async fn acknowledge_single_instance_startup_stops(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
) -> Result<usize, mongodb::error::Error> {
    use futures_util::TryStreamExt;
    let projection = mongodb::options::FindOptions::builder()
        .projection(doc! { "_id": 1, "user_id": 1 })
        .build();
    let mut pending = sessions
        .find(doc! { "status": "ended", "stop_pending": true })
        .with_options(projection)
        .await?;
    let mut acknowledged = 0usize;
    while let Some(row) = pending.try_next().await? {
        if let (Ok(session_id), Ok(user_id)) = (row.get_str("_id"), row.get_str("user_id")) {
            if finish_pending_session_stop(sessions, users, user_id, session_id).await? {
                acknowledged += 1;
            }
        }
    }
    Ok(acknowledged)
}

/// Reconcile durable per-session stop ids after crashes or either REST/proxy
/// ordering. Already-acknowledged ids are removable immediately. A true pending
/// stop is NEVER acknowledged merely because it is old: registry loss is not
/// evidence that a remote Decart upstream has closed.
///
/// `stale_before` remains in this internal test-facing signature for rolling
/// compatibility, but is deliberately ignored. Only the proxy's post-teardown
/// acknowledgement can clear `stop_pending` and reopen replacement admission.
pub async fn reconcile_stopping_session_ids(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    stale_before: chrono::DateTime<Utc>,
) -> Result<usize, mongodb::error::Error> {
    reconcile_stopping_session_ids_inner(sessions, users, None, stale_before).await
}

/// Main uses this variant to re-signal any locally registered proxy while it
/// reconstructs missing durable barriers from ended session rows.
pub async fn reconcile_stopping_session_ids_with_tasks(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    tasks: Option<&crate::realtime::ProxyTasks>,
    stale_before: chrono::DateTime<Utc>,
) -> Result<usize, mongodb::error::Error> {
    reconcile_stopping_session_ids_inner(sessions, users, tasks, stale_before).await
}

async fn reconcile_stopping_session_ids_inner(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    tasks: Option<&crate::realtime::ProxyTasks>,
    _stale_before: chrono::DateTime<Utc>,
) -> Result<usize, mongodb::error::Error> {
    use futures_util::TryStreamExt;
    let mut candidates = std::collections::BTreeSet::<(String, String)>::new();
    let raw_users = users.clone_with_type::<mongodb::bson::Document>();
    let mut cursor = raw_users
        .find(doc! { "stopping_session_ids.0": { "$exists": true } })
        .await?;
    while let Some(user) = cursor.try_next().await? {
        let Ok(user_id) = user.get_str("_id") else {
            continue;
        };
        if let Ok(ids) = user.get_array("stopping_session_ids") {
            for session_id in ids.iter().filter_map(|id| id.as_str()) {
                candidates.insert((user_id.to_string(), session_id.to_string()));
            }
        }
    }

    // The session transition and user update are separate Mongo writes. Scan
    // the durable row side too, otherwise a crash/transient error between them
    // leaves an ended stop_pending row invisible to this reconciler forever.
    let pending_projection = mongodb::options::FindOptions::builder()
        .projection(doc! { "_id": 1, "user_id": 1 })
        .build();
    let mut pending_rows = sessions
        .find(doc! { "status": "ended", "stop_pending": true })
        .with_options(pending_projection)
        .await?;
    while let Some(row) = pending_rows.try_next().await? {
        if let (Ok(session_id), Ok(user_id)) = (row.get_str("_id"), row.get_str("user_id")) {
            candidates.insert((user_id.to_string(), session_id.to_string()));
        }
    }

    let mut repaired = 0usize;
    for (user_id, session_id) in candidates {
        let Some(row) = sessions
            .find_one(doc! { "_id": &session_id, "user_id": &user_id })
            .await?
        else {
            // Missing ownership evidence fails closed; an operator can inspect
            // the id rather than allowing an unknown upstream.
            continue;
        };
        if row.get_str("status").ok() != Some("ended") {
            continue;
        }
        if row.get_bool("stop_pending").unwrap_or(false) {
            // Restore only the missing barrier. Do not decrement the counter a
            // second time: the interrupted original update may or may not have
            // landed, and ownership release remains tied to the transition.
            let added = users
                .update_one(
                    doc! { "_id": &user_id },
                    doc! { "$addToSet": { "stopping_session_ids": &session_id } },
                )
                .await?;
            if added.modified_count > 0 {
                repaired += 1;
            }

            // Close the add/ack race in the same order as the REST late-add.
            // If ACK landed before our add, remove the id now; if it lands after
            // this read, its subsequent pull sees the id we just installed.
            let acknowledged = sessions
                .find_one(doc! { "_id": &session_id, "user_id": &user_id })
                .await?
                .map(|current| {
                    current.get_str("status").ok() == Some("ended")
                        && !current.get_bool("stop_pending").unwrap_or(false)
                })
                .unwrap_or(false);
            if acknowledged {
                finish_pending_session_stop(sessions, users, &user_id, &session_id).await?;
            } else if let Some(tasks) = tasks {
                tasks.close_session(&session_id).await;
            }
        } else if finish_pending_session_stop(sessions, users, &user_id, &session_id).await? {
            repaired += 1;
        }
    }
    Ok(repaired)
}

#[doc(hidden)]
pub fn slot_claim_cas_filter(
    user_id: &str,
    observed: i64,
    observed_epoch: i64,
) -> mongodb::bson::Document {
    doc! {
        "_id": user_id,
        "$expr": { "$and": [
            { "$eq": [{ "$ifNull": ["$active_sessions", 0] }, observed] },
            { "$eq": [{ "$ifNull": ["$session_claim_epoch", 0] }, observed_epoch] },
        ] },
    }
}

/// Reconcile one user's counter with a consistent session-row observation.
///
/// The counter is read BEFORE the row aggregation and used as an optimistic
/// compare-and-swap guard. Every new claim also increments `session_claim_epoch`,
/// closing the counter ABA case (claim → release restoring the old count). Fresh
/// rows whose slot increment has landed
/// but whose `slot_claimed` marker is still pending suppress healing entirely;
/// treating them as absent was the other way the old healer erased new claims.
pub async fn reconcile_session_slot_claim(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
    user_id: &str,
) -> Result<bool, mongodb::error::Error> {
    let raw_users = users.clone_with_type::<mongodb::bson::Document>();
    let Some(user) = raw_users.find_one(doc! { "_id": user_id }).await? else {
        return Ok(false);
    };
    fn integer(value: Option<&mongodb::bson::Bson>) -> i64 {
        match value {
            Some(mongodb::bson::Bson::Int32(n)) => i64::from(*n),
            Some(mongodb::bson::Bson::Int64(n)) => *n,
            _ => 0,
        }
    }
    let observed = integer(user.get("active_sessions"));
    let observed_epoch = integer(user.get("session_claim_epoch"));
    let active = mongodb::bson::Bson::Array(vec![
        "connecting".into(),
        "generating".into(),
    ]);
    let pipeline = vec![
        doc! { "$match": {
            "user_id": user_id,
            "$or": [
                { "status": { "$in": active.clone() } },
                { "status": "ended", "stop_pending": true },
            ],
        } },
        doc! { "$group": {
            "_id": null,
            "claimed": { "$sum": {
                "$cond": [{ "$and": [
                    { "$in": ["$status", active.clone()] },
                    { "$ne": ["$slot_claimed", false] },
                ] }, 1, 0]
            } },
            "pending": { "$sum": {
                "$cond": [{ "$and": [
                    { "$in": ["$status", active.clone()] },
                    { "$eq": ["$slot_claimed", false] },
                ] }, 1, 0]
            } },
            "unacknowledged_stops": { "$sum": {
                "$cond": [{ "$and": [
                    { "$eq": ["$status", "ended"] },
                    { "$eq": ["$stop_pending", true] },
                ] }, 1, 0]
            } },
        } },
    ];
    use futures_util::TryStreamExt;
    let mut rows = sessions.aggregate(pipeline).await?;
    let observation = rows.try_next().await?;
    fn count(value: Option<&mongodb::bson::Bson>) -> i64 {
        match value {
            Some(mongodb::bson::Bson::Int32(n)) => i64::from(*n),
            Some(mongodb::bson::Bson::Int64(n)) => *n,
            Some(mongodb::bson::Bson::Double(n)) if n.is_finite() => *n as i64,
            _ => 0,
        }
    }
    let claimed = count(observation.as_ref().and_then(|row| row.get("claimed")));
    let pending = count(observation.as_ref().and_then(|row| row.get("pending")));
    let unacknowledged_stops = count(
        observation
            .as_ref()
            .and_then(|row| row.get("unacknowledged_stops")),
    );
    if pending > 0 || unacknowledged_stops > 0 || claimed == observed {
        // In particular, never "heal" the last slot to zero while an ended
        // row still awaits teardown acknowledgement but its user-side stopping
        // id was lost to a transient write failure.
        return Ok(false);
    }
    let updated = users
        .update_one(
            slot_claim_cas_filter(user_id, observed, observed_epoch),
            doc! { "$set": { "active_sessions": claimed } },
        )
        .await?;
    Ok(updated.matched_count > 0)
}

/// Heal every candidate without blanket `$set: 0` / `$set: n` writes. Candidate
/// discovery may be stale because each actual write repeats the safe per-user
/// observation and compare-and-swap above.
pub async fn reconcile_session_slot_claims(
    sessions: &mongodb::Collection<mongodb::bson::Document>,
    users: &mongodb::Collection<crate::models::User>,
) -> Result<usize, mongodb::error::Error> {
    use futures_util::TryStreamExt;
    let mut candidates = std::collections::BTreeSet::new();
    for filter in [
        doc! { "status": { "$in": ["connecting", "generating"] } },
        doc! { "status": "ended", "stop_pending": true },
    ] {
        for value in sessions.distinct("user_id", filter).await? {
            if let Some(user_id) = value.as_str() {
                candidates.insert(user_id.to_string());
            }
        }
    }
    let mut counters = users.find(doc! { "active_sessions": { "$gt": 0 } }).await?;
    while let Some(user) = counters.try_next().await? {
        candidates.insert(user.id);
    }
    let mut healed = 0;
    for user_id in candidates {
        if reconcile_session_slot_claim(sessions, users, &user_id).await? {
            healed += 1;
        }
    }
    Ok(healed)
}

#[derive(Deserialize)]
struct StartBody {
    model: Option<String>,
    character_id: Option<String>,
    tier: Option<String>,
    session_id: Option<String>,
}

#[post("/streaming/session-start")]
async fn session_start(
    db: web::Data<Db>,
    cfg: web::Data<Arc<Config>>,
    req: HttpRequest,
    body: web::Json<StartBody>,
) -> AppResult<HttpResponse> {
    let product_id = product(&req);
    let auth = require_user(&req)?;
    // Reject cheap request-level failures before issuing a credential or
    // creating/revalidating any session intent.
    if crate::services::streaming::streaming_disabled_by_operator() {
        return Ok(HttpResponse::ServiceUnavailable().json(json!({
            "error": "streaming_unavailable",
            "message": "streaming is temporarily unavailable",
        })));
    }
    {
        let ip = crate::auth::client_ip(&req);
        if !crate::auth::check_rate_limit(&ip, "session-start", 10, 60) {
            return Err(AppError::RateLimited("too many session starts".into(), None));
        }
    }
    let user = users_coll(&db, product_id)
        .find_one(doc! { "_id": &auth.user_id })
        .await?
        .ok_or_else(|| AppError::NotFound("user".into()))?;
    // Concurrent session limit — atomic counter claim on the user doc (the old
    // count-then-insert race let both racers pass, or both fail). The REST
    // intent row itself is stamped "live" below and must not collide with it.
    // NOTE: no user-slot claim here — the REST row is an intent marker; the
    // real concurrency slot is claimed by the realtime WS proxy on connect
    // (claiming both would double-count one session and 429 the WS).
    let reconnect_intent = body.session_id.as_ref().map(|id| id.chars().take(128).collect::<String>());
    let sid = reconnect_intent.clone().unwrap_or_else(new_id);
    let handshake_token = format!("{}{}", new_id(), new_id());
    let handshake_token_hash = crate::routes::auth::hash_token_purpose(crate::routes::auth::CRED_HANDSHAKE, &handshake_token);
    let handshake_expires_at = Utc::now() + chrono::Duration::seconds(300);
    let model_raw: String = body.model.clone().unwrap_or_else(|| cfg.decart_default_model.clone());
    let model = model_raw.trim().chars().take(64).collect::<String>();
    if model.is_empty() || cfg.resolve_model(Some(&model)).is_err() {
        return Err(AppError::BadRequest("unknown model".into()));
    }
    let character_id: String = body.character_id.clone().unwrap_or_default().chars().take(64).collect();
    let tier = body.tier.clone().unwrap_or_else(|| "standard".into());
    let tier = if tier == "hd" || tier == "standard" { tier } else { "standard".into() };
    if tier == "hd" && !user.hd_entitled() {
        return Err(crate::error::AppError::Forbidden(
            "HD tier requires an eligible paid plan".into(),
        ));
    }
    if !admission_credits_sufficient(user.total_credits(), &cfg, &tier) {
        return Err(AppError::InsufficientCredits);
    }
    let session_doc = doc! {
        "_id": &sid,
        "user_id": &auth.user_id,
        "model": &model,
        "character_id": character_id,
        "tier": &tier,
        "status": "live",
        "product": product_id.as_str(),
        "instance_id": crate::INSTANCE_ID.as_str(),
        "handshake_token_hash": &handshake_token_hash,
        "handshake_expires_at": bson::DateTime::from_chrono(handshake_expires_at),
        "started_at": Utc::now(),
        "last_activity_at": bson::DateTime::from_chrono(Utc::now()),
        "credits_burned": 0.0,
    };
    if reconnect_intent.is_some() {
        let filter = doc! {
            "_id": &sid,
            "user_id": &auth.user_id,
            "status": "live",
            "model": &model,
            "tier": &tier,
        };
        let update = doc! {
            "$set": {
                "handshake_token_hash": &handshake_token_hash,
                "handshake_expires_at": bson::DateTime::from_chrono(handshake_expires_at),
                "last_activity_at": bson::DateTime::from_chrono(Utc::now()),
            },
            "$unset": { "handshake_consumed_at": true },
        };
        let matched = match product_id {
            ProductId::Secondary => db.sessions_secondary().update_one(filter, update).await?,
            ProductId::LiveMorph => db.db
                .collection::<mongodb::bson::Document>("morph_sessions")
                .update_one(filter, update)
                .await?,
        };
        if matched.matched_count == 0 {
            return Err(AppError::BadRequest("unknown or mismatched session intent".into()));
        }
    } else {
        match product_id {
            ProductId::Secondary => {
                db.sessions_secondary().insert_one(session_doc).await?;
            }
            ProductId::LiveMorph => {
                db.db
                    .collection::<mongodb::bson::Document>("morph_sessions")
                    .insert_one(session_doc)
                    .await?;
            }
        }
    }
    let base = cfg.public_base_url.trim_end_matches('/');
    let ws = if base.starts_with("https://") {
        base.replacen("https://", "wss://", 1)
    } else if base.starts_with("http://") {
        base.replacen("http://", "ws://", 1)
    } else {
        format!("ws://{base}")
    };
    Ok(HttpResponse::Ok().json(json!({
        "session_id": sid,
        "model": model,
        "realtime_url": format!("{}/api/v1/realtime", ws),
        "realtime_base_url": format!("{}/api/v1/realtime", ws),
        "api_key": handshake_token,
        "handshake_expires_at": handshake_expires_at.to_rfc3339(),
        "credits": {"total": user.total_credits(), "remaining": user.total_credits()},
        "credits_per_second": cfg.credits_per_second,
        "product": product_id.as_str(),
    })))
}

#[derive(Deserialize)]
struct EndBody {
    session_id: Option<String>,
    reason: Option<String>,
}

#[post("/streaming/end")]
async fn session_end(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<EndBody>,
) -> AppResult<HttpResponse> {
    let product_id = product(&req);
    let auth = require_user(&req)?;
    let body = {
        let mut b = body.into_inner();
        b.reason = b.reason.map(|r| r.chars().take(256).collect());
        b.session_id = b.session_id.map(|s| s.chars().take(128).collect());
        b
    };
    let tasks = req
        .app_data::<web::Data<crate::realtime::ProxyTasks>>()
        .cloned();
    let filter = if let Some(ref sid) = body.session_id {
        // I is the REST intent id exposed to clients; W is the internal WS row.
        // Ending I must select every W linked to it (including reconnects), not
        // merely send a close to the nonexistent registry key I.
        doc! {
            "user_id": &auth.user_id,
            "$or": [{ "_id": sid }, { "intent_id": sid }],
        }
    } else {
        // End BOTH the REST intent row ("live") and any WS-created rows
        // ("connecting"/"generating") — the full lifecycle must be closable.
        doc! {
            "user_id": &auth.user_id,
            "status": { "$in": ["live", "connecting", "generating"] }
        }
    };
    let sess_coll = match product_id {
        ProductId::Secondary => db.sessions_secondary(),
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("morph_sessions"),
    };
    // The transition computes ownership from its actual pre-image, so a WS
    // commit between this cursor and the update cannot be missed. Pending-stop
    // acknowledgement is coordinated by stop_pending/stopping_session_ids.
    use futures_util::TryStreamExt;
    let projection = mongodb::options::FindOptions::builder()
        .projection(doc! { "_id": 1, "status": 1 })
        .build();
    let mut cur = sess_coll
        .find(filter)
        .with_options(projection)
        .await?;
    while let Some(d) = cur.try_next().await? {
        let (Ok(id), Ok(status)) = (d.get_str("_id"), d.get_str("status")) else {
            continue;
        };
        let is_ws = status == "connecting" || status == "generating";
        // Never re-release a row that is already ended — only the first
        // transition winner owns the slot release. An ended direct-W request
        // still re-signals its registry entry to finish an earlier stop.
        let outcome = if status == "ended" {
            Ok(SessionEndOutcome::default())
        } else {
            end_session_row_and_release(
                &sess_coll,
                &users_coll(&db, product_id),
                &auth.user_id,
                id,
                status,
                body.reason.as_deref().unwrap_or("client"),
            )
            .await
        };
        // Once the durable transition has been attempted, always wake the
        // proxy, including when the user-side stop barrier write failed. The
        // watch channel interrupts a stalled upstream dial/read; returning an
        // error without this signal would strand the old upstream indefinitely.
        if let Some(t) = &tasks {
            if is_ws || body.session_id.is_some() {
                t.close_session(id).await;
            }
        }
        outcome?;
    }
    Ok(HttpResponse::Ok().json(json!({ "ok": true })))
}

const BACKGROUND_PRESETS: &[(&str, &str, &str)] = &[
    ("none", "None", ""),
    ("studio", "Studio", "clean studio backdrop"),
    ("cyber", "Cyber City", "neon cyberpunk city night"),
    ("forest", "Forest", "misty forest morning"),
    ("city", "City", "modern city skyline at dusk"),
    ("ocean", "Ocean", "calm ocean horizon with soft light"),
];

#[get("/streaming/background-presets")]
async fn background_presets(req: HttpRequest) -> HttpResponse {
    let p = product(&req);
    let presets = json!(BACKGROUND_PRESETS
        .iter()
        .map(|(id, name, prompt)| json!({
            "id": id,
            "name": name,
            "prompt": prompt,
            "premium": false,
        }))
        .collect::<Vec<_>>());
    HttpResponse::Ok().json(json!({ "presets": presets, "product": p.as_str() }))
}

#[derive(Deserialize)]
struct BgSelect {
    preset_id: String,
    prompt: Option<String>,
}

async fn save_background_selection(
    coll: &mongodb::Collection<mongodb::bson::Document>,
    user_id: &str,
    product_id: ProductId,
    preset_id: &str,
    prompt: &str,
) -> AppResult<()> {
    let filter = doc! { "user_id": user_id };
    let update = doc! {
        "$set": {
            "user_id": user_id,
            "preset_id": preset_id,
            "prompt": prompt,
            "product": product_id.as_str(),
            "selected_at": Utc::now(),
        }
    };
    // Concurrent first selections can both miss the upsert lookup; the loser
    // then gets E11000 from the unique user_id index. Retry without upsert so
    // it updates the winner instead of surfacing a spurious 500.
    for attempt in 0..4 {
        let upsert = attempt % 2 == 0;
        match coll
            .update_one(filter.clone(), update.clone())
            .upsert(upsert)
            .await
        {
            Ok(result) if !upsert && result.matched_count == 0 => continue,
            Ok(_) => return Ok(()),
            Err(error)
                if error.to_string().contains("E11000")
                    || error.to_string().contains("duplicate key") =>
            {
                continue;
            }
            Err(error) => return Err(error.into()),
        }
    }
    Err(AppError::Conflict(
        "background selection changed concurrently; retry".into(),
    ))
}

#[post("/streaming/background-select")]
async fn background_select(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<BgSelect>,
) -> AppResult<HttpResponse> {
    let product_id = product(&req);
    let auth = require_user(&req)?;
    let preset_id = body.preset_id.trim().to_string();
    if preset_id.chars().count() > 64
        || !BACKGROUND_PRESETS.iter().any(|(id, _, _)| *id == preset_id)
    {
        return Err(AppError::BadRequest("unknown preset_id".into()));
    }
    let prompt = body
        .prompt
        .clone()
        .map(|p| p.trim().to_string())
        .filter(|p| !p.is_empty())
        .or_else(|| {
            BACKGROUND_PRESETS
                .iter()
                .find(|(id, _, _)| *id == preset_id)
                .map(|(_, _, pr)| pr.to_string())
        })
        .unwrap_or_default();
    if prompt.chars().count() > 4000 {
        return Err(AppError::BadRequest("prompt too long (max 4000 chars)".into()));
    }
    // Persist the active background on the session-less profile so the client can
    // reconcile after reconnect (and for audit). The unique user_id index is
    // authoritative; a lost upsert race is retried as a plain update below.
    let coll = match product_id {
        ProductId::Secondary => db.db_secondary.collection::<mongodb::bson::Document>("background_selections"),
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("background_selections"),
    };
    save_background_selection(
        &coll,
        &auth.user_id,
        product_id,
        &preset_id,
        &prompt,
    )
    .await?;
    Ok(HttpResponse::Ok().json(json!({
        "ok": true,
        "preset_id": preset_id,
        "prompt": prompt,
        "product": product_id.as_str(),
    })))
}