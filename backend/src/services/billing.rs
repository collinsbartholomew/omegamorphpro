//! Production billing chain (authoritative on the server only):
//!
//! 1. User pays **Paystack** in full → money settles in **your** merchant account.
//! 2. Backend verifies Paystack (amount + success status).
//! 3. Backend allocates a **Decart operating budget** from that payment
//!    (payment_usd × (1 − margin)). Decart itself is usage-billed against
//!    `DECART_API_KEY` (pay-as-you-go); this budget is the platform's internal
//!    prepaid allowance so sessions cannot overspend relative to collected revenue.
//! 4. Backend credits the **user ledger** with the pack's platform tokens.
//! 5. During morph, each generation second:
//!    - debits user tokens at `CREDITS_PER_SECOND`
//!    - debits platform Decart budget at `DECART_USD_PER_SECOND`
//!    - if either hits zero → force-close session
//!
//! Desktop never holds Paystack/Decart secrets and never settles money.

use crate::config::Config;
use crate::db::{new_id, Db};
use crate::error::{AppError, AppResult};
use crate::models::{AccessKey, CreditLedgerEntry, PaymentOrder, PaymentSettlementSnapshot, User};
use crate::product::ProductId;
use chrono::Utc;
use mongodb::bson::doc;
use serde::{Deserialize, Serialize};
use tracing::info;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlatformWallet {
    #[serde(rename = "_id")]
    pub id: String,
    /// USD reserved for Decart usage (prepaid from user payments)
    pub decart_budget_usd: f64,
    /// Lifetime user payments settled (USD-equivalent)
    pub revenue_usd: f64,
    pub updated_at: bson::DateTime,
}

const WALLET_ID: &str = "platform";
// NOTE: the platform wallet is intentionally a SINGLE shared ledger in the
// primary DB, not per-product: there is exactly one Decart API key (one shared
// upstream account), so the Decart budget it tracks is a single global
// resource. Product revenue is still recorded per-product on the order rows.

/// Platform wallet collection (shared Decart budget ledger).
fn wallet_coll(db: &Db) -> mongodb::Collection<PlatformWallet> {
    db.db.collection::<PlatformWallet>("platform_wallet")
}

pub async fn get_or_create_wallet(db: &Db) -> AppResult<PlatformWallet> {
    let coll = wallet_coll(db);
    if let Some(w) = coll.find_one(doc! { "_id": WALLET_ID }).await? {
        return Ok(w);
    }
    let w = PlatformWallet {
        id: WALLET_ID.into(),
        decart_budget_usd: 0.0,
        revenue_usd: 0.0,
        updated_at: bson::DateTime::from_chrono(Utc::now()),
    };
    // Atomic upsert: two concurrent first-time settles must not race into a
    // duplicate-key 500 (which used to strand orders in "provisioning").
    let doc_w = mongodb::bson::to_document(&w)
        .map_err(|e| AppError::Internal(format!("wallet serialize: {e}")))?;
    let res = coll
        .update_one(
            doc! { "_id": WALLET_ID },
            doc! { "$setOnInsert": doc_w },
        )
        .upsert(true)
        .await?;
    if res.upserted_id.is_some() {
        return Ok(w);
    }
    // Lost the race: return the winner's row.
    coll.find_one(doc! { "_id": WALLET_ID })
        .await?
        .ok_or_else(|| AppError::Internal("platform wallet missing after upsert".into()))
}

/// USD amount actually collected for this order, derived from the charged
/// subunit + currency (never from the USD list price, which can drift from the
/// naira actually charged via FX).
pub fn order_revenue_usd(cfg: &Config, order: &PaymentOrder) -> f64 {
    if order.currency.eq_ignore_ascii_case("USD") {
        order.amount_subunit as f64 / 100.0
    } else if order.currency.eq_ignore_ascii_case("NGN") {
        // Legacy rows only: new orders are charged in USD (see orders.rs), so
        // this branch is kept for any pre-existing NGN rows and uses the
        // configured rate as a defensive fallback.
        if cfg.usd_ngn_rate > 0.0 {
            order.amount_subunit as f64 / (cfg.usd_ngn_rate * 100.0)
        } else {
            order.amount_usd
        }
    } else {
        order.amount_usd
    }
}

/// How much USD of Decart budget this payment funds after platform margin.
pub fn decart_budget_from_payment(cfg: &Config, revenue_usd: f64) -> f64 {
    let margin = cfg.platform_margin_ratio.clamp(0.0, 0.9);
    (revenue_usd * (1.0 - margin)).max(0.0)
}

fn decode_settlement_snapshot(
    document: &mongodb::bson::Document,
) -> AppResult<PaymentSettlementSnapshot> {
    mongodb::bson::from_document(document.clone())
        .map_err(|e| AppError::Internal(format!("order settlement snapshot decode: {e}")))
}

/// Resolve wallet amounts from the immutable settlement snapshot. The fallback
/// exists solely for orders settled before snapshots were introduced; callers
/// can surface `used_legacy_fallback` instead of silently mixing old and new
/// FX/margin economics.
fn settlement_amounts_or_legacy(
    cfg: &Config,
    order: &PaymentOrder,
    snapshot: PaymentSettlementSnapshot,
) -> (f64, f64, bool) {
    if let Some((revenue, budget)) = snapshot.complete_amounts() {
        return (revenue, budget, false);
    }
    let revenue = order_revenue_usd(cfg, order);
    let budget = decart_budget_from_payment(cfg, revenue);
    (revenue, budget, true)
}

/// Wallet/user idempotency keys include the authoritative product store.
/// Order UUIDs are normally unique, but legacy/test imports can deliberately
/// collide across the two independent databases and must never suppress each
/// other's funding or refund.
pub fn order_operation_key(storage: ProductId, order_id: &str) -> String {
    format!("{}:{storage}:{order_id}", env!("CARGO_PKG_NAME"))
}

async fn load_settlement_snapshot_in(
    db: &Db,
    order: &PaymentOrder,
    storage: ProductId,
) -> AppResult<PaymentSettlementSnapshot> {
    let orders = match storage {
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("payment_orders"),
        ProductId::Secondary => db.payment_orders_secondary(),
    };
    let document = orders
        .find_one(doc! { "_id": &order.id })
        .await?
        .ok_or_else(|| AppError::NotFound("order".into()))?;
    decode_settlement_snapshot(&document)
}

fn require_safe_settlement_amounts(revenue: f64, budget: f64) -> AppResult<()> {
    if !revenue.is_finite()
        || !budget.is_finite()
        || revenue < 0.0
        || budget < 0.0
        || budget > revenue + 1e-7
    {
        return Err(AppError::Internal(
            "unsafe settlement economics rejected (finite revenue >= budget >= 0 required)".into(),
        ));
    }
    Ok(())
}

/// Bare wallet markers predate product-scoped operation IDs. They are safe to
/// honor only when the order id exists in exactly one product store. A collision
/// has no reliable ownership evidence and must fail closed rather than let one
/// product suppress the other's economics.
async fn legacy_wallet_marker_owned_by_order(
    db: &Db,
    order: &PaymentOrder,
    storage: ProductId,
) -> AppResult<bool> {
    let other = match storage {
        ProductId::LiveMorph => db.payment_orders_secondary(),
        ProductId::Secondary => db.db.collection::<mongodb::bson::Document>("payment_orders"),
    };
    if other.find_one(doc! { "_id": &order.id }).await?.is_some() {
        return Err(AppError::Conflict(format!(
            "legacy wallet marker for order '{}' is ambiguous across product stores; migrate it to a product-scoped operation id before settlement or reversal",
            order.id
        )));
    }
    Ok(true)
}


/// Reverse wallet economics for a refunded order exactly once. Safe to retry
/// from both the refund handler and the periodic sweeper after a DB failure.
pub async fn reverse_wallet_for_refund(
    db: &Db,
    cfg: &Config,
    order: &PaymentOrder,
) -> AppResult<()> {
    let storage = ProductId::parse(&order.product).unwrap_or(ProductId::LiveMorph);
    reverse_wallet_for_refund_in(db, cfg, order, storage).await
}

/// Product-scoped variant used by handlers/recovery workers that know which
/// collection produced the order. The array markers are deliberately NOT
/// sliced: evicting an old marker allowed a later retry to reverse economics
/// (or fund an order) for a second time.
pub async fn reverse_wallet_for_refund_in(
    db: &Db,
    cfg: &Config,
    order: &PaymentOrder,
    storage: ProductId,
) -> AppResult<()> {
    let orders = match storage {
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("payment_orders"),
        ProductId::Secondary => db.payment_orders_secondary(),
    };
    // Orders rejected before settlement have no wallet economics to reverse.
    // This check deliberately runs before the legacy-snapshot fallback: a
    // pre-snapshot `refund_required` row must not subtract unrelated funds.
    if let Some(raw_order) = orders.find_one(doc! { "_id": &order.id }).await? {
        let credit_free = raw_order.get_bool("refund_revoke_credits").ok() == Some(false)
            || (order.status == "refunded"
                && raw_order.get_bool("credit_applied").ok() == Some(false));
        if credit_free {
            orders
                .update_one(
                    doc! { "_id": &order.id, "status": "refunded" },
                    doc! { "$set": {
                        "wallet_reversed_at": bson::DateTime::from_chrono(Utc::now()),
                        "wallet_reversal_status": "skipped_credit_free",
                    } },
                )
                .await?;
            return Ok(());
        }
    }
    let snapshot = load_settlement_snapshot_in(db, order, storage).await?;
    let (revenue, budget, used_legacy_fallback) =
        settlement_amounts_or_legacy(cfg, order, snapshot);
    require_safe_settlement_amounts(revenue, budget)?;
    if used_legacy_fallback {
        tracing::warn!(
            order = %order.id,
            "settlement economics snapshot missing or incomplete; using legacy FX/margin refund fallback"
        );
    }
    get_or_create_wallet(db).await?;
    let operation = order_operation_key(storage, &order.id);
    let wallet = db
        .db
        .collection::<mongodb::bson::Document>("platform_wallet");
    let orders = match storage {
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("payment_orders"),
        ProductId::Secondary => db.payment_orders_secondary(),
    };
    let wallet_document = wallet.find_one(doc! { "_id": WALLET_ID }).await?;
    let has_marker = |field: &str, marker: &str| {
        wallet_document
            .as_ref()
            .and_then(|document| document.get_array(field).ok())
            .map(|markers| markers.iter().any(|item| item.as_str() == Some(marker)))
            .unwrap_or(false)
    };
    let bare_marker_present = has_marker("refunded_orders", &order.id)
        || has_marker("funded_orders", &order.id);
    let legacy_marker_owned = if bare_marker_present {
        legacy_wallet_marker_owned_by_order(db, order, storage).await?
    } else {
        false
    };
    let legacy_refunded = legacy_marker_owned && has_marker("refunded_orders", &order.id);
    let legacy_funded = legacy_marker_owned && has_marker("funded_orders", &order.id);
    if has_marker("refunded_orders", &operation) || legacy_refunded {
        orders
            .update_one(
                doc! { "_id": &order.id },
                doc! { "$set": { "wallet_reversed_at": bson::DateTime::from_chrono(Utc::now()) } },
            )
            .await?;
        return Ok(());
    }
    let was_funded = has_marker("funded_orders", &operation) || legacy_funded;
    if !was_funded && !used_legacy_fallback {
        // A complete snapshot proves the amounts, not that THIS wallet funded
        // the order. Subtracting without the funding marker could erase other
        // customers' economics after an imported/colliding order id.
        tracing::error!(order = %order.id, "refund economics skipped: snapshotted order has no wallet funding marker");
        orders
            .update_one(
                doc! { "_id": &order.id },
                doc! { "$set": {
                    "wallet_reversed_at": bson::DateTime::from_chrono(Utc::now()),
                    "wallet_reversal_status": "skipped_unfunded",
                } },
            )
            .await?;
        return Ok(());
    }
    wallet
        .update_one(
            doc! { "_id": WALLET_ID, "refunded_orders": { "$ne": &operation } },
            vec![doc! { "$set": {
                "decart_budget_usd": { "$max": [{ "$subtract": [{ "$ifNull": ["$decart_budget_usd", 0.0] }, budget] }, 0.0] },
                "revenue_usd": { "$max": [{ "$subtract": [{ "$ifNull": ["$revenue_usd", 0.0] }, revenue] }, 0.0] },
                "refunded_orders": {
                    "$concatArrays": [{ "$ifNull": ["$refunded_orders", []] }, [operation]]
                },
                "updated_at": Utc::now(),
            } }],
        )
        .await?;
    orders
        .update_one(
            doc! { "_id": &order.id },
            doc! { "$set": {
                "wallet_reversed_at": bson::DateTime::from_chrono(Utc::now()),
                "wallet_reversal_status": "reversed",
            } },
        )
        .await?;
    Ok(())
}

/// (funded_seconds, sold_seconds) for a pack: how much Decart compute the
/// payment funds vs how much compute the sold credits entitle. A pack with
/// sold_seconds > funded_seconds sells compute the platform cannot pay for.
pub fn funding_analysis(cfg: &Config, revenue_usd: f64, credits: f64) -> (f64, f64) {
    let funded = if cfg.decart_usd_per_second > 0.0 {
        decart_budget_from_payment(cfg, revenue_usd) / cfg.decart_usd_per_second
    } else {
        0.0
    };
    let sold = if cfg.credits_per_second > 0.0 {
        credits / cfg.credits_per_second
    } else {
        0.0
    };
    (funded, sold)
}

/// Startup invariant report: every catalog entry whose sold compute exceeds
/// its funded compute (a structural loss / broken-promise pack).
pub fn underfunded_packs(cfg: &Config) -> Vec<(String, f64, f64)> {
    let mut out = Vec::new();
    let mut check = |name: String, usd: f64, credits: f64| {
        let (funded, sold) = funding_analysis(cfg, usd, credits);
        if sold > funded + 1e-9 {
            out.push((name, funded, sold));
        }
    };
    for p in crate::models::TokenPackage::catalog() {
        // Token packs have both a USD list price and a fixed NGN charge. Check
        // the smaller actual revenue so selecting either supported currency
        // cannot sell seconds the payment does not fund. Plan-order prices are
        // derived from USD_NGN_RATE at creation and therefore need no separate
        // fixed-kobo case below.
        let ngn_revenue = if cfg.usd_ngn_rate > 0.0 {
            p.price_ngn_kobo as f64 / (cfg.usd_ngn_rate * 100.0)
        } else {
            0.0
        };
        check(
            format!("token-pack:{}", p.key),
            p.price_usd.min(ngn_revenue),
            p.credits,
        );
    }
    for p in crate::services::plans::ACTIVATION_PLANS {
        check(format!("activation:{}", p.id), p.dollars, p.credits);
    }
    for p in crate::services::plans::CREDIT_PLANS {
        check(format!("credit-plan:{}", p.id), p.dollars, p.credits);
    }
    let (sp_usd, sp_credits) = crate::services::plans::STARTER_PACK;
    check("starter-pack".into(), sp_usd, sp_credits);
    out
}

/// Production must never boot with a catalog that promises more upstream
/// compute than its own revenue funds. Development keeps the detailed startup
/// warning report, but production returns every offending entry in one clear
/// configuration error before any database connection or provider side effect.
pub fn validate_production_economics(cfg: &Config) -> Result<(), String> {
    if !cfg.is_production() {
        return Ok(());
    }
    let underfunded = underfunded_packs(cfg);
    if underfunded.is_empty() {
        return Ok(());
    }
    let details = underfunded
        .into_iter()
        .map(|(name, funded, sold)| {
            format!("{name}: funds {funded:.2}s but sells {sold:.2}s")
        })
        .collect::<Vec<_>>()
        .join("; ");
    Err(format!(
        "unsustainable catalog economics: {details}. Require credits / CREDITS_PER_SECOND <= revenue_usd * (1 - PLATFORM_MARGIN_RATIO) / DECART_USD_PER_SECOND for every pack (token packs use the lower of their USD and NGN revenue). Adjust CREDITS_PER_SECOND, DECART_USD_PER_SECOND, PLATFORM_MARGIN_RATIO, USD_NGN_RATE, or catalog pricing; see backend/docs/ECONOMICS.md for a valid example"
    ))
}

pub async fn settle_and_provision(
    db: &Db,
    cfg: &Config,
    order: &mut PaymentOrder,
) -> AppResult<User> {
    let storage = ProductId::parse(&order.product).unwrap_or(ProductId::LiveMorph);
    settle_and_provision_in(db, cfg, order, storage).await
}

/// `storage` is the AUTHORITATIVE product store the order was loaded from
/// (find_order_any_db knows the collection; a legacy order's missing `product`
/// field defaults to livemorph and must not re-route settlement).
pub async fn settle_and_provision_in(
    db: &Db,
    cfg: &Config,
    order: &mut PaymentOrder,
    storage: ProductId,
) -> AppResult<User> {
    let is_secondary = storage == ProductId::Secondary;
    let orders_coll = if is_secondary {
        db.db_secondary.collection::<PaymentOrder>("payment_orders")
    } else {
        db.db.collection::<PaymentOrder>("payment_orders")
    };
    let orders_raw = if is_secondary {
        db.payment_orders_secondary()
    } else {
        db.db
            .collection::<mongodb::bson::Document>("payment_orders")
    };
    let users_coll = if is_secondary {
        db.users_secondary()
    } else {
        db.users()
    };
    let ledger_coll = if is_secondary {
        db.ledger_secondary()
    } else {
        db.ledger()
    };

    if order.status == "provisioned" {
        let user = users_coll
            .find_one(doc! { "_id": &order.user_id })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?;
        // Self-heal EVERY entitlement kind, not just activation: a crash after
        // finalize but before the entitlement writes must be repairable by any
        // later poll/verify instead of stranding a paid purchase.
        if is_secondary {
            match apply_secondary_entitlements(db, cfg, &users_coll, order, &user).await {
                Ok(Some(ak)) => {
                    order.access_key_plain = Some(ak.key.clone());
                    order.plan = Some(ak.plan.clone());
                }
                Ok(None) => {}
                Err(e) => {
                    tracing::warn!(error = %e, order = %order.id, "entitlement self-heal failed");
                }
            }
        }
        if order.kind.as_deref() == Some("activation") && order.access_key_plain.is_none() {
            match recover_activation_secret_for_order(db, cfg, order).await {
                Ok(Some(secret)) => order.access_key_plain = Some(secret),
                Ok(None) => tracing::warn!(order = %order.id, "activation plaintext is not recoverable for this legacy key"),
                Err(error) => tracing::warn!(%error, order = %order.id, "activation secret recovery failed"),
            }
        }
        crate::routes::referral::grant_referral_reward_after_purchase(
            db, cfg, storage, &order.user_id,
        )
        .await;
        return Ok(user);
    }
    // Recovery workers reload the persisted `provisioning` state. Accept that
    // state here so the stale-claim path below can actually run; rejecting it
    // before the claim loop used to make crash recovery unreachable.
    if order.status != "paid" && order.status != "provisioning" {
        return Err(AppError::BadRequest(format!(
            "order status is '{}', expected paid",
            order.status
        )));
    }

    // Bind economics to the order at CLAIM time, before the starter marker,
    // wallet funding, or credit can be written. A stale retry reuses this
    // snapshot rather than repricing an already-claimed order with current FX
    // or margin settings. Orders with no snapshot are new or pre-snapshot
    // legacy rows and use the explicit compatibility calculation.
    let existing_order = orders_raw
        .find_one(doc! { "_id": &order.id })
        .await?
        .ok_or_else(|| AppError::NotFound("order".into()))?;
    let snapshot = decode_settlement_snapshot(&existing_order)?;
    let (revenue, decart_budget, _) = settlement_amounts_or_legacy(cfg, order, snapshot);
    require_safe_settlement_amounts(revenue, decart_budget)?;
    let prepaid_seconds = if cfg.decart_usd_per_second > 0.0 {
        decart_budget / cfg.decart_usd_per_second
    } else {
        0.0
    };

    // Claim order for provisioning (webhook + client verify race).
    // Stamp claimed_at: crash-recovery staleness is measured from THIS claim
    // moment, not from paid_at (payment time) — otherwise a long-since-paid
    // crypto order looks "stale" instantly and two settlers can double-provision.
    let mut claim_attempts = 0u32;
    let now_claim = loop {
        claim_attempts += 1;
        let now_claim = Utc::now();
        let claim = orders_coll
            .update_one(
                doc! { "_id": &order.id, "status": "paid" },
                doc! { "$set": {
                    "status": "provisioning",
                    "claimed_at": bson::DateTime::from_chrono(now_claim),
                    "revenue_usd": revenue,
                    "decart_budget_usd": decart_budget,
                    "prepaid_decart_seconds": prepaid_seconds,
                } },
            )
            .await?;
        if claim.matched_count == 1 {
            break now_claim;
        }
        // Another worker already provisioned or is provisioning.
        tokio::time::sleep(std::time::Duration::from_millis(200)).await;
        let latest = orders_coll
            .find_one(doc! { "_id": &order.id })
            .await?
            .ok_or_else(|| AppError::NotFound("order".into()))?;
        if latest.status == "provisioned" {
            return users_coll
                .find_one(doc! { "_id": &order.user_id })
                .await?
                .ok_or_else(|| AppError::NotFound("user".into()));
        }
        // Crash recovery: a claim stuck "provisioning" older than 2 minutes
        // (measured from claimed_at, never from paid_at) → reclaim to paid and
        // retry the claim ourselves. Legacy pre-fix docs have no claimed_at —
        // base staleness on created_at (non-optional in the model) so they
        // self-heal instead of 409ing forever.
        if latest.status == "provisioning" {
            let stale = match latest.claimed_at {
                Some(t) => (Utc::now() - t.to_chrono()).num_seconds() > 120,
                None => (Utc::now() - latest.created_at.to_chrono()).num_seconds() > 120,
            };
            if stale {
                let reclaim = orders_coll
                    .update_one(
                        doc! { "_id": &order.id, "status": "provisioning", "claimed_at": latest.claimed_at },
                        doc! { "$set": { "status": "paid" } },
                    )
                    .await?;
                if reclaim.matched_count == 1 {
                    order.status = "paid".into();
                    continue; // we reset it to paid — retry the claim from the top
                }
            }
        }
        // Someone else holds the claim (or reset it to paid) — retry a bounded
        // number of times before giving up.
        if claim_attempts >= 3 {
            return Err(AppError::Conflict("order provision in progress".into()));
        }
    };

    let coll = wallet_coll(db);
    let mut user = users_coll
        .find_one(doc! { "_id": &order.user_id })
        .await?
        .ok_or_else(|| AppError::NotFound("user".into()))?;

    // A discounted upgrade is validated against the source plan captured at
    // creation AND the ordered entitlement that has since won. Two already-paid
    // sibling upgrades can settle in either order: rank guards still choose the
    // final plan, while the loser is marked superseded instead of refunded just
    // because the other worker changed the current plan first.
    if is_secondary && order.kind.as_deref() == Some("upgrade") {
        let current_state = raw_secondary_users(db)
            .find_one(doc! { "_id": &order.user_id })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?;
        let current = current_state.get_str("plan").unwrap_or("starter");
        let current_order_sort = current_state.get_str("license_order_sort").ok();
        let target = order.plan.as_deref().unwrap_or(&order.package_key);
        let incoming_order_sort = entitlement_sort_key(order);
        if !upgrade_source_is_valid(
            order.source_plan.as_deref(),
            current,
            current_order_sort,
            target,
            &incoming_order_sort,
        ) {
            let source = order.source_plan.as_deref().unwrap_or("unknown");
            orders_coll
                .update_one(
                    doc! { "_id": &order.id },
                    doc! { "$set": {
                        "status": "refund_required",
                        "refund_revoke_credits": false,
                        "refund_reason": format!("upgrade source plan changed: expected {source}, current {current}"),
                    }},
                )
                .await?;
            return Err(AppError::Conflict(
                "your plan changed after this upgrade order was created — the order is flagged for refund".into(),
            ));
        }
    }

    // Starter pack single-claim is enforced AT SETTLEMENT, before any money or
    // credit moves: order-creation checks alone are raceable (many pending
    // orders created concurrently). Bind the marker to its order so a crash
    // after this write is resumable: the SAME order may continue, while a
    // genuinely different order is flagged for refund instead of credited.
    if is_secondary && order.kind.as_deref() == Some("starter_pack") {
        let claimed = users_coll
            .update_one(
                doc! {
                    "_id": &user.id,
                    "$or": [
                        { "starter_pack_order_id": &order.id },
                        {
                            "starter_pack": { "$ne": true },
                            "starter_pack_order_id": { "$exists": false },
                        },
                    ],
                },
                doc! { "$set": {
                    "starter_pack": true,
                    "starter_pack_order_id": &order.id,
                    "updated_at": Utc::now(),
                } },
            )
            .await?;
        if claimed.matched_count == 0 {
            orders_coll
                .update_one(
                    doc! { "_id": &order.id },
                    doc! { "$set": {
                        "status": "refund_required",
                        "refund_revoke_credits": false,
                        "refund_reason": "starter pack already claimed on this account",
                    }},
                )
                .await?;
            return Err(AppError::Conflict(
                "starter pack already claimed — this order is flagged for refund".into(),
            ));
        }
    }

    // 1) Fund the platform wallet EXACTLY ONCE per order. The funded_orders
    // marker on the wallet document makes the increment idempotent across
    // crashes, stale-claim reclaims, and concurrent workers — no worker ever
    // reverses another worker's funding.
    get_or_create_wallet(db).await?;
    let operation = order_operation_key(storage, &order.id);
    let legacy_funded = coll
        .count_documents(doc! { "_id": WALLET_ID, "funded_orders": &order.id })
        .await?
        > 0
        && legacy_wallet_marker_owned_by_order(db, order, storage).await?;
    let funding_filter = if legacy_funded {
        doc! { "_id": WALLET_ID, "funded_orders": { "$nin": [&operation, &order.id] } }
    } else {
        doc! { "_id": WALLET_ID, "funded_orders": { "$ne": &operation } }
    };
    coll.update_one(
        funding_filter,
        doc! {
            "$inc": {
                "decart_budget_usd": decart_budget,
                "revenue_usd": revenue,
            },
            // Never evict financial idempotency markers. If the document ever
            // reaches Mongo's size limit the write must fail loudly, not make
            // an old paid order fund/credit a second time.
            "$push": { "funded_orders": &operation },
            "$set": { "updated_at": Utc::now() }
        },
    )
    .await?;

    // 2) Credit the user EXACTLY ONCE per order via the provisioned_orders
    // marker on the user document (same idempotency-anchor pattern as key
    // redemption and session burns). A crashed attempt is resumed by any later
    // worker; the credit can never be duplicated or reversed by a racing
    // finalizer.
    let credited = users_coll
        .find_one_and_update(
            doc! { "_id": &user.id, "provisioned_orders": { "$nin": [&operation, &order.id] } },
            doc! {
                "$inc": { "credit_balance": order.credits },
                "$push": { "provisioned_orders": &operation },
                "$set": { "updated_at": Utc::now() },
            },
        )
        .with_options(
            mongodb::options::FindOneAndUpdateOptions::builder()
                .return_document(mongodb::options::ReturnDocument::After)
                .build(),
        )
        .await?;
    if let Some(u) = credited {
        let balance_after = u.total_credits();
        user = u;
        let entry = CreditLedgerEntry {
            id: new_id(),
            user_id: user.id.clone(),
            delta: order.credits,
            balance_after,
            kind: "purchase".into(),
            ref_id: Some(order.id.clone()),
            note: Some(format!(
                "settled pack={} revenue_usd={:.4} decart_budget_usd={:.4} prepaid_secs={:.1}",
                order.package_key, revenue, decart_budget, prepaid_seconds
            )),
            created_at: bson::DateTime::from_chrono(Utc::now()),
        };
        if let Err(e) = ledger_coll.insert_one(&entry).await {
            if !e.to_string().contains("E11000") {
                tracing::warn!(error = %e, order = %order.id, "purchase ledger insert failed");
            }
        }
    }

    // Pack purchases also carry the plan tier: desktop clients gate HD and
    // the settings tier UI on user.tier (free | basic | starter | mid |
    // pro), so a paid pack must be reflected on the user row. Only ever
    // upgrade (never downgrade a higher tier); kind=None marks a plain
    // credit pack — activation/plan orders carry kind and set plan via
    // their own flow.
    if order.kind.is_none() {
        let new_rank = match order.package_key.as_str() {
            "basic" => 1,
            "starter" => 2,
            "mid" => 4,
            "pro" => 5,
            _ => 0,
        };
        // The predicate and write are one atomic operation. Neither a stale
        // in-memory tier nor a delayed lower pack can overwrite a higher plan.
        users_coll
            .update_one(
                doc! {
                    "_id": &user.id,
                    "$expr": { "$gt": [
                        new_rank,
                        { "$max": [
                            pack_tier_rank_expression("$tier"),
                            pack_tier_rank_expression("$plan"),
                        ]},
                    ]},
                },
                doc! { "$set": {
                    "tier": &order.package_key,
                    "plan": &order.package_key,
                    "updated_at": Utc::now(),
                }},
            )
            .await?;
    }
    // Observability flag for the audit reconciler (no longer a mutex).
    orders_coll
        .update_one(
            doc! { "_id": &order.id },
            doc! { "$set": { "credit_applied": true } },
        )
        .await?;

    // 3) Mark order provisioned + store economics snapshot, guarded by our
    // claim. If a reclaiming worker finalized first, that is fine: every step
    // above is exactly-once, so there is NOTHING to compensate — the old
    // reversal path could zero out the only legitimate credit.
    order.status = "provisioned".into();
    order.provisioned_at = Some(bson::DateTime::from_chrono(Utc::now()));
    let finalize = orders_coll
        .update_one(
            doc! {
                "_id": &order.id,
                "status": "provisioning",
                "claimed_at": bson::DateTime::from_chrono(now_claim),
            },
            doc! { "$set": {
                "status": "provisioned",
                "provisioned_at": order.provisioned_at,
                "revenue_usd": revenue,
                "decart_budget_usd": decart_budget,
                "prepaid_decart_seconds": prepaid_seconds,
            }},
        )
        .await?;
    if finalize.matched_count == 0 {
        tracing::warn!(order = %order.id, "provision claim lost to a reclaiming worker; credit is exactly-once, no reversal needed");
        return users_coll
            .find_one(doc! { "_id": &order.user_id })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()));
    }

    info!(
        user = %user.id,
        order = %order.id,
        credits = order.credits,
        revenue_usd = revenue,
        decart_budget_usd = decart_budget,
        "payment settled: budget funded → user credited"
    );

    // Secondary entitlements (activation key mint, plan upgrades, renewals).
    // Failures never fail the settle: the provisioned early-return above
    // re-runs this exact function on every later poll.
    if is_secondary {
        match apply_secondary_entitlements(db, cfg, &users_coll, order, &user).await {
            Ok(Some(ak)) => {
                // Surface the minted key on the in-memory order so verify/status
                // responses can return it to the client exactly once. The field
                // is serde-skipped, so it is never persisted (hash-at-rest).
                order.access_key_plain = Some(ak.key.clone());
                order.plan = Some(ak.plan.clone());
            }
            Ok(None) => {}
            Err(e) => {
                tracing::error!(error = %e, order = %order.id, "entitlement application failed after provisioning");
            }
        }
    }
    if order.kind.as_deref() == Some("activation") && order.access_key_plain.is_none() {
        match recover_activation_secret_for_order(db, cfg, order).await {
            Ok(Some(secret)) => order.access_key_plain = Some(secret),
            Ok(None) => tracing::warn!(order = %order.id, "activation plaintext is not recoverable for this legacy key"),
            Err(error) => tracing::warn!(%error, order = %order.id, "activation secret recovery failed"),
        }
    }

    // Referral rewards are granted on the first SETTLED purchase only
    // (anti-Sybil), idempotent via the unique referral ledger key.
    crate::routes::referral::grant_referral_reward_after_purchase(
        db, cfg, storage, &order.user_id,
    )
    .await;

    // Reload balances for response
    users_coll
        .find_one(doc! { "_id": &user.id })
        .await?
        .ok_or_else(|| AppError::NotFound("user".into()))
}

/// Plan ordering is shared by the pure decision helper and the Mongo guards.
/// Unknown/free plans rank below every paid Secondary license.
pub fn plan_rank(plan: &str) -> i32 {
    match plan.to_ascii_lowercase().as_str() {
        "starter" => 1,
        "creator" => 2,
        "pro" => 3,
        _ => 0,
    }
}

pub fn entitlement_sort_key(order: &PaymentOrder) -> String {
    let at = order
        .paid_at
        .or(order.provisioned_at)
        .unwrap_or(order.created_at)
        .to_chrono()
        .timestamp_millis();
    format!("{at:020}:{}", order.id)
}

/// Plan rank is the primary precedence; payment/order time breaks ties only
/// within the same rank. Thus an older pro supersedes a newer creator, while an
/// older creator cannot supersede a newer creator and no order lowers rank.
/// The same conditions are expressed in Mongo filters so concurrent workers
/// cannot bypass this check between read and write.
pub fn plan_change_allowed(
    current_plan: Option<&str>,
    current_order_sort: Option<&str>,
    target_plan: &str,
    incoming_order_sort: &str,
) -> bool {
    let target_rank = plan_rank(target_plan);
    let current_rank = plan_rank(current_plan.unwrap_or(""));
    target_rank > current_rank
        || (target_rank == current_rank
            && current_order_sort
                .map(|current| current <= incoming_order_sort)
                .unwrap_or(true))
}

fn pack_tier_rank_expression(field: &str) -> mongodb::bson::Document {
    doc! {
        "$switch": {
            "branches": [
                { "case": { "$eq": [{ "$toLower": { "$ifNull": [field, ""] } }, "basic"] }, "then": 1 },
                { "case": { "$eq": [{ "$toLower": { "$ifNull": [field, ""] } }, "starter"] }, "then": 2 },
                { "case": { "$eq": [{ "$toLower": { "$ifNull": [field, ""] } }, "creator"] }, "then": 3 },
                { "case": { "$eq": [{ "$toLower": { "$ifNull": [field, ""] } }, "mid"] }, "then": 4 },
                { "case": { "$eq": [{ "$toLower": { "$ifNull": [field, ""] } }, "pro"] }, "then": 5 },
            ],
            "default": 0,
        }
    }
}


fn plan_rank_expression() -> mongodb::bson::Document {
    doc! {
        "$switch": {
            "branches": [
                { "case": { "$eq": [{ "$toLower": { "$ifNull": ["$plan", ""] } }, "starter"] }, "then": 1 },
                { "case": { "$eq": [{ "$toLower": { "$ifNull": ["$plan", ""] } }, "creator"] }, "then": 2 },
                { "case": { "$eq": [{ "$toLower": { "$ifNull": ["$plan", ""] } }, "pro"] }, "then": 3 },
            ],
            "default": 0,
        }
    }
}

fn order_guard(order: &PaymentOrder, sort: &str) -> mongodb::bson::Document {
    doc! {
        "$or": [
            { "license_order_id": &order.id },
            { "license_order_sort": { "$exists": false } },
            { "license_order_sort": bson::Bson::Null },
            { "license_order_sort": { "$lte": sort } },
        ]
    }
}

/// Mongo form of `plan_change_allowed`: a strictly higher rank bypasses the
/// timestamp guard, while equal ranks retain it and lower ranks always lose.
fn plan_write_guard(
    order: &PaymentOrder,
    sort: &str,
    target_plan: &str,
) -> mongodb::bson::Document {
    let target_rank = plan_rank(target_plan);
    doc! {
        "$and": [
            { "$expr": { "$gte": [target_rank, plan_rank_expression()] } },
            { "$or": [
                { "$expr": { "$gt": [target_rank, plan_rank_expression()] } },
                order_guard(order, sort),
            ] },
        ]
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LicenseInterleaveStage {
    BeforeKeyInsert,
    AfterKeyInsert,
    BeforeKeyWrite,
    AfterKeyWrite,
    AfterUserWrite,
}

pub type LicenseInterleaveHook = std::sync::Arc<dyn Fn(&str, LicenseInterleaveStage) + Send + Sync>;

static LICENSE_INTERLEAVE_HOOK: std::sync::LazyLock<
    std::sync::Mutex<Option<LicenseInterleaveHook>>,
> = std::sync::LazyLock::new(|| std::sync::Mutex::new(None));

/// Test-only deterministic interleaving point for independent key/user writes.
/// Production paths install no hook.
pub fn set_license_interleave_hook(hook: Option<LicenseInterleaveHook>) {
    *LICENSE_INTERLEAVE_HOOK
        .lock()
        .expect("license interleave hook mutex") = hook;
}

fn license_interleave_hook(stage: LicenseInterleaveStage, order_id: &str) {
    // Release the registry lock before invoking: a test hook may block while
    // another task must reach its own hook stage.
    let hook = LICENSE_INTERLEAVE_HOOK
        .lock()
        .expect("license interleave hook mutex")
        .clone();
    if let Some(hook) = hook {
        // Test barriers intentionally block to force an interleaving. Tell the
        // multi-thread Tokio runtime so it can replace this worker instead of
        // starving the other settlement task (and Mongo's driver tasks) on a
        // constrained CPU. Production never installs a hook and never blocks.
        tokio::task::block_in_place(|| hook(order_id, stage));
    }
}

/// Choose one deterministic license owner (higher rank, then later order) and
/// reconcile both sides to it. This repairs the unavoidable window between two
/// standalone-Mongo writes; retries re-read both sides before every update.
async fn reconcile_license_divergence(
    db: &Db,
    _cfg: &Config,
    user_id: &str,
) -> AppResult<Option<String>> {
    let keys = raw_access_keys(db);
    for _ in 0..8 {
        let Some(key) = keys
            .find_one(doc! { "user_id": user_id, "active": true })
            .await?
        else {
            return Ok(None);
        };
        let Some(user) = raw_secondary_users(db)
            .find_one(doc! { "_id": user_id })
            .await?
        else {
            return Ok(None);
        };
        let key_id = key.get_str("_id").unwrap_or_default().to_string();
        let key_plan = key.get_str("plan").unwrap_or("");
        let key_sort = key.get_str("license_order_sort").unwrap_or("");
        let key_order = key.get_str("license_order_id").unwrap_or("");
        let key_hash = key.get_str("key_hash").unwrap_or("");
        let user_plan = user.get_str("plan").unwrap_or("");
        let user_sort = user.get_str("license_order_sort").unwrap_or("");
        let user_order = user.get_str("license_order_id").unwrap_or("");
        let user_hash = user.get_str("access_key_hash").unwrap_or("");
        let key_rank = plan_rank(key_plan);
        let user_rank = plan_rank(user_plan);

        let key_wins = key_rank > user_rank
            || (key_rank == user_rank && !key_sort.is_empty() && key_sort >= user_sort);
        if key_wins {
            if user_plan == key_plan
                && user_sort == key_sort
                && user_order == key_order
                && user_hash == key_hash
            {
                return Ok(Some(key_order.to_string()));
            }
            if synchronize_user_to_license(db, user_id, &key_id).await? {
                return Ok(Some(key_order.to_string()));
            }
            continue;
        }
        if user_order.is_empty() || user_plan.is_empty() {
            return Ok(None);
        }
        let Some(winner_order) = db
            .payment_orders_secondary_typed()
            .find_one(doc! { "_id": user_order, "user_id": user_id })
            .await?
        else {
            return Ok(None);
        };
        let target = winner_order.package_key.as_str();
        if plan_rank(target) < plan_rank(user_plan) {
            return Ok(None);
        }
        let current_expiry = key.get_datetime("expires_at").ok().copied();
        let new_expiry: Option<bson::DateTime> = if winner_order.kind.as_deref()
            == Some("activation")
            && winner_order.id.as_str() != key_order
        {
            Some(extended_expiry(
                current_expiry,
                winner_order.paid_at,
                winner_order.provisioned_at,
            ))
        } else {
            // A legacy key with missing/empty sort can make the user side win
            // even when BOTH sides already name this exact activation order.
            // Reconciliation may backfill ownership/sort metadata, but applying
            // that same order's term again would add another 365 days. A genuine
            // different activation order still takes the extension branch above.
            current_expiry
        };
        let winner_hash = if winner_order.kind.as_deref() == Some("activation") {
            user_hash.to_string()
        } else {
            key_hash.to_string()
        };
        if winner_hash.is_empty() {
            return Ok(None);
        }
        let mut set = doc! {
            "plan": target,
            "license_order_id": user_order,
            "license_order_sort": user_sort,
            "updated_at": Utc::now(),
        };
        if winner_order.kind.as_deref() == Some("activation") {
            set.insert("key_hash", &winner_hash);
            set.insert("activation_order_id", user_order);
            set.insert("secret_version", "order-derived-v1");
            set.insert("expires_at", new_expiry);
        }
        let result = keys
            .update_one(
                doc! {
                    "_id": &key_id,
                    "active": true,
                    "plan": key_plan,
                    // A strictly higher-rank user entitlement may replace a
                    // newer/lower key. A concurrent higher/equal-rank key write
                    // fails this rank guard and the loop re-reads it.
                    "$expr": { "$gte": [plan_rank(target), plan_rank_expression()] },
                },
                doc! {
                    "$set": set,
                    "$addToSet": { "applied_entitlement_orders": user_order },
                },
            )
            .await?;
        if result.matched_count == 0 {
            continue;
        }
        if winner_order.kind.as_deref() == Some("activation") {
            db.payment_orders_secondary()
                .update_one(
                    doc! { "_id": user_order },
                    doc! { "$set": { "access_key_hash": &winner_hash } },
                )
                .await?;
            if user_hash != winner_hash {
                raw_secondary_users(db)
                    .update_one(
                        doc! { "_id": user_id, "plan": user_plan, "license_order_id": user_order },
                        doc! { "$set": { "access_key_hash": &winner_hash, "updated_at": Utc::now() } },
                    )
                    .await?;
            }
        }
        return Ok(Some(user_order.to_string()));
    }
    Ok(None)
}

async fn finalize_license_writes(
    db: &Db,
    cfg: &Config,
    order: &PaymentOrder,
) -> AppResult<bool> {
    let winner = reconcile_license_divergence(db, cfg, &order.user_id).await?;
    if winner.as_deref() == Some(order.id.as_str()) {
        db.payment_orders_secondary()
            .update_one(
                doc! { "_id": &order.id },
                doc! { "$set": {
                    "entitlement_applied": true,
                    "entitlement_status": "applied",
                } },
            )
            .await?;
        // The lower-rank order may already have finalized while its key/user
        // writes were winning. Rank-first convergence must also repair that
        // order's metadata when the higher-rank order finalizes afterward.
        supersede_newer_lower_rank_orders(db, order).await?;
        return Ok(true);
    }
    mark_entitlement_superseded(db, order).await?;
    Ok(false)
}

fn extended_expiry(
    current: Option<bson::DateTime>,
    paid_at: Option<bson::DateTime>,
    provisioned_at: Option<bson::DateTime>,
) -> bson::DateTime {
    let paid = paid_at
        .or(provisioned_at)
        .map(|time| time.to_chrono())
        .unwrap_or_else(Utc::now);
    let base = current
        .map(|time| time.to_chrono())
        .filter(|current| *current > paid)
        .unwrap_or(paid);
    bson::DateTime::from_chrono(base + chrono::Duration::days(365))
}

fn raw_access_keys(db: &Db) -> mongodb::Collection<mongodb::bson::Document> {
    db.db_secondary.collection("access_keys")
}

fn raw_secondary_users(db: &Db) -> mongodb::Collection<mongodb::bson::Document> {
    db.db_secondary.collection("users")
}

async fn mark_entitlement_superseded(db: &Db, order: &PaymentOrder) -> AppResult<()> {
    db.payment_orders_secondary()
        .update_one(
            doc! { "_id": &order.id },
            doc! { "$set": { "entitlement_status": "superseded", "entitlement_applied": false } },
        )
        .await?;
    Ok(())
}

/// Repair the other finalization ordering: a newer lower-rank order can mark
/// itself applied before an older higher-rank order wins. Only those newer,
/// lower-rank rows are superseded; ordinary older upgrades and equal-rank
/// purchases retain their historical applied state. Retrying this cleanup is
/// harmless and covers a crash between the winner and loser finalization writes.
async fn supersede_newer_lower_rank_orders(
    db: &Db,
    winner: &PaymentOrder,
) -> AppResult<()> {
    use futures_util::TryStreamExt;
    let winner_rank = plan_rank(&winner.package_key);
    let lower_plans: Vec<&str> = ["starter", "creator", "pro"]
        .into_iter()
        .filter(|plan| plan_rank(plan) < winner_rank)
        .collect();
    if lower_plans.is_empty() {
        return Ok(());
    }
    let winner_sort = entitlement_sort_key(winner);
    let mut candidates = db
        .payment_orders_secondary_typed()
        .find(doc! {
            "user_id": &winner.user_id,
            "_id": { "$ne": &winner.id },
            "kind": { "$in": ["activation", "upgrade"] },
            "package_key": { "$in": lower_plans },
            "entitlement_applied": true,
        })
        .await?;
    while let Some(candidate) = candidates.try_next().await? {
        if entitlement_sort_key(&candidate) > winner_sort {
            mark_entitlement_superseded(db, &candidate).await?;
        }
    }
    Ok(())
}

/// Reconcile a user to the CURRENT active key without ever copying a stale
/// lower plan over a newer/higher entitlement. Billing recovery and validated
/// key activation both use this guard; validation does not mark orders applied.
pub async fn synchronize_user_to_license(
    db: &Db,
    user_id: &str,
    key_id: &str,
) -> AppResult<bool> {
    let key = raw_access_keys(db)
        .find_one(doc! { "_id": key_id, "user_id": user_id, "active": true })
        .await?;
    let Some(key) = key else {
        return Ok(false);
    };
    let Some(current_user) = raw_secondary_users(db)
        .find_one(doc! { "_id": user_id })
        .await?
    else {
        return Ok(false);
    };
    let key_hash = key
        .get_str("key_hash")
        .map_err(|_| AppError::Internal("active license has no key hash".into()))?;
    let plan = key
        .get_str("plan")
        .map_err(|_| AppError::Internal("active license has no plan".into()))?;
    let sort = key.get_str("license_order_sort").unwrap_or("");
    let order_id = key.get_str("license_order_id").unwrap_or("");
    let key_rank = plan_rank(plan);
    let user_rank = plan_rank(current_user.get_str("plan").unwrap_or(""));

    // An unordered key is an explicitly issued/redeemed license, not a stale
    // billing-order projection. Once that exact key has been atomically bound
    // and is the account's sole active key, its plan/hash are authoritative even
    // when the customer deliberately replaces a higher plan with a lower one.
    // Anything carrying either order field is order-backed, including partial
    // legacy rows. Only a key with BOTH fields absent is an explicitly issued
    // unordered license eligible for deliberate plan replacement.
    let explicit_unordered_key = sort.is_empty() && order_id.is_empty();
    let ordering = if explicit_unordered_key || key_rank > user_rank {
        doc! {}
    } else {
        doc! { "$or": [
            { "license_order_sort": { "$exists": false } },
            { "license_order_sort": bson::Bson::Null },
            { "license_order_sort": { "$lte": sort } },
            { "license_order_id": order_id },
            { "access_key_hash": key_hash },
        ] }
    };
    let mut set = doc! {
        "plan": plan,
        "access_key_hash": key_hash,
        "updated_at": Utc::now(),
    };
    if !sort.is_empty() {
        set.insert("license_order_sort", sort);
    }
    if !order_id.is_empty() {
        set.insert("license_order_id", order_id);
    }
    let mut filter = doc! { "_id": user_id };
    if !explicit_unordered_key {
        filter.insert("$expr", doc! { "$gte": [key_rank, plan_rank_expression()] });
    }
    if let Some(ordering) = ordering.get("$or") {
        filter.insert("$or", ordering.clone());
    }
    let mut update = doc! { "$set": set };
    if explicit_unordered_key {
        // Do not leave a prior order's ownership/sort metadata pointing at a
        // license the customer just replaced. The next paid activation/upgrade
        // must start from this explicit key's actual plan and hash.
        update.insert(
            "$unset",
            doc! { "license_order_id": "", "license_order_sort": "" },
        );
    }
    let updated = raw_secondary_users(db)
        .find_one_and_update(
            filter,
            update,
        )
        .with_options(
            mongodb::options::FindOneAndUpdateOptions::builder()
                .return_document(mongodb::options::ReturnDocument::After)
                .build(),
        )
        .await?;
    if updated.is_some() {
        return Ok(true);
    }
    Ok(raw_secondary_users(db)
        .find_one(doc! {
            "_id": user_id,
            "plan": plan,
            "access_key_hash": key_hash,
        })
        .await?
        .is_some())
}


async fn apply_user_plan(
    db: &Db,
    order: &PaymentOrder,
    target: &str,
    key_hash: Option<&str>,
) -> AppResult<bool> {
    let sort = entitlement_sort_key(order);
    let mut set = doc! {
        "plan": target,
        "license_order_id": &order.id,
        "license_order_sort": &sort,
        "product": ProductId::Secondary.as_str(),
        "updated_at": Utc::now(),
    };
    if let Some(hash) = key_hash {
        set.insert("access_key_hash", hash);
    }
    let result = raw_secondary_users(db)
        .update_one(
            doc! {
                "_id": &order.user_id,
                "applied_entitlement_orders": { "$ne": &order.id },
                "$and": [plan_write_guard(order, &sort, target)],
            },
            doc! {
                "$set": set,
                "$push": { "applied_entitlement_orders": &order.id },
            },
        )
        .await?;
    if result.matched_count > 0 {
        return Ok(true);
    }
    let already = raw_secondary_users(db)
        .count_documents(doc! { "_id": &order.user_id, "applied_entitlement_orders": &order.id })
        .await?
        > 0;
    Ok(already)
}

async fn apply_user_license_order(
    db: &Db,
    order: &PaymentOrder,
    key_hash: &str,
) -> AppResult<()> {
    let sort = entitlement_sort_key(order);
    raw_secondary_users(db)
        .update_one(
            doc! {
                "_id": &order.user_id,
                "applied_entitlement_orders": { "$ne": &order.id },
                "$and": [order_guard(order, &sort)],
            },
            doc! {
                "$set": {
                    "access_key_hash": key_hash,
                    "license_order_id": &order.id,
                    "license_order_sort": &sort,
                    "updated_at": Utc::now(),
                },
                "$push": { "applied_entitlement_orders": &order.id },
            },
        )
        .await?;
    Ok(())
}

async fn apply_upgrade(
    db: &Db,
    cfg: &Config,
    order: &PaymentOrder,
    target: &str,
) -> AppResult<()> {
    let keys = raw_access_keys(db);
    if keys
        .find_one(doc! { "user_id": &order.user_id, "active": true })
        .await?
        .is_none()
    {
        return Err(AppError::NotFound("active license for upgrade".into()));
    }
    let sort = entitlement_sort_key(order);
    license_interleave_hook(LicenseInterleaveStage::BeforeKeyWrite, &order.id);
    let _result = keys
        .update_one(
            doc! {
                "user_id": &order.user_id,
                "active": true,
                "applied_entitlement_orders": { "$ne": &order.id },
                "$and": [plan_write_guard(order, &sort, target)],
            },
            doc! {
                "$set": {
                    "plan": target,
                    "license_order_id": &order.id,
                    "license_order_sort": &sort,
                    "updated_at": Utc::now(),
                },
                "$push": { "applied_entitlement_orders": &order.id },
            },
        )
        .await?;
    license_interleave_hook(LicenseInterleaveStage::AfterKeyWrite, &order.id);
    let key_hash = keys
        .find_one(doc! { "user_id": &order.user_id, "active": true })
        .await?
        .and_then(|key| key.get_str("key_hash").ok().map(str::to_string))
        .ok_or_else(|| AppError::NotFound("active license for upgrade".into()))?;
    let _user_applied = apply_user_plan(db, order, target, Some(&key_hash)).await?;
    license_interleave_hook(LicenseInterleaveStage::AfterUserWrite, &order.id);
    finalize_license_writes(db, cfg, order).await?;
    Ok(())
}

async fn apply_renewal(db: &Db, order: &PaymentOrder) -> AppResult<()> {
    let keys = raw_access_keys(db);
    let sort = entitlement_sort_key(order);
    // Compare-and-swap on expiry + order metadata serializes distinct renewal
    // orders. The per-order marker is written in the same update as the new
    // expiry, so a crash/self-healing poll can never extend this order twice.
    for _ in 0..8 {
        let Some(key) = keys
            .find_one(doc! { "user_id": &order.user_id, "active": true })
            .await?
        else {
            return Err(AppError::NotFound("active license for renewal".into()));
        };
        let key_id = key.get_str("_id").unwrap_or_default().to_string();
        if key
            .get_array("applied_entitlement_orders")
            .map(|orders| orders.iter().any(|id| id.as_str() == Some(order.id.as_str())))
            .unwrap_or(false)
        {
            let hash = key.get_str("key_hash").unwrap_or_default().to_string();
            apply_user_license_order(db, order, &hash).await?;
            return Ok(());
        }
        if key.get_str("license_order_id").ok() == Some(order.id.as_str()) {
            // Legacy recovery can find the expiry and owner already written but
            // no applied-marker array. That same-order ownership is proof the
            // extension committed: backfill only the marker, never expiry.
            let backfilled = keys
                .update_one(
                    doc! {
                        "_id": &key_id,
                        "active": true,
                        "license_order_id": &order.id,
                    },
                    doc! {
                        "$addToSet": { "applied_entitlement_orders": &order.id },
                        "$set": { "updated_at": Utc::now() },
                    },
                )
                .await?;
            if backfilled.matched_count > 0 {
                let hash = key.get_str("key_hash").unwrap_or_default().to_string();
                apply_user_license_order(db, order, &hash).await?;
                return Ok(());
            }
            // Ownership changed concurrently; re-read before deciding whether
            // this renewal may extend the newer license.
            continue;
        }
        let current_expiry = key.get_datetime("expires_at").ok().copied();
        let new_expiry = extended_expiry(current_expiry, order.paid_at, order.provisioned_at);
        let current_sort = key.get_str("license_order_sort").ok();
        let new_order_id = if current_sort.map(|s| s <= sort.as_str()).unwrap_or(true) {
            order.id.as_str()
        } else {
            key.get_str("license_order_id").unwrap_or("")
        };
        let new_sort = if current_sort.map(|s| s <= sort.as_str()).unwrap_or(true) {
            sort.as_str()
        } else {
            current_sort.unwrap_or("")
        };
        let filter = doc! {
            "_id": &key_id,
            "active": true,
            "applied_entitlement_orders": { "$ne": &order.id },
            "expires_at": key.get("expires_at").cloned().unwrap_or(bson::Bson::Null),
            "license_order_sort": key.get("license_order_sort").cloned().unwrap_or(bson::Bson::Null),
        };
        let updated = keys
            .update_one(
                filter,
                doc! {
                    "$set": {
                        "expires_at": new_expiry,
                        "license_order_id": new_order_id,
                        "license_order_sort": new_sort,
                        "updated_at": Utc::now(),
                    },
                    "$push": { "applied_entitlement_orders": &order.id },
                },
            )
            .await?;
        if updated.matched_count > 0 {
            let hash = key.get_str("key_hash").unwrap_or_default().to_string();
            apply_user_license_order(db, order, &hash).await?;
            return Ok(());
        }
    }
    Err(AppError::Conflict(
        "renewal could not be applied after concurrent license changes; retry the order".into(),
    ))
}

async fn apply_secondary_entitlements(
    db: &Db,
    cfg: &Config,
    users_coll: &mongodb::Collection<User>,
    order: &mut PaymentOrder,
    user: &User,
) -> AppResult<Option<AccessKey>> {
    match order.kind.as_deref() {
        Some("activation") => ensure_activation_key(db, cfg, users_coll, order, user).await,
        Some("upgrade") => {
            if let Some(ref target) = order.plan {
                apply_upgrade(db, cfg, order, target).await?;
                info!(
                    user = %user.id,
                    order = %order.id,
                    plan = %target,
                    "upgrade entitlement applied idempotently"
                );
            }
            Ok(None)
        }
        Some("starter_pack") => {
            // Crash recovery may see a provisioned order before its user marker.
            // Use the same claim alternatives as settlement so this order can
            // finish, while a different order still cannot claim it.
            users_coll
                .update_one(
                    doc! {
                        "_id": &user.id,
                        "$or": [
                            { "starter_pack_order_id": &order.id },
                            {
                                "starter_pack": { "$ne": true },
                                "starter_pack_order_id": { "$exists": false },
                            },
                        ],
                    },
                    doc! { "$set": { "starter_pack": true, "starter_pack_order_id": &order.id, "updated_at": Utc::now() } },
                )
                .await?;
            db.payment_orders_secondary()
                .update_one(
                    doc! { "_id": &order.id },
                    doc! { "$set": { "entitlement_applied": true, "entitlement_status": "applied" } },
                )
                .await?;
            Ok(None)
        }
        Some("renew") => {
            apply_renewal(db, order).await?;
            info!(user = %user.id, order = %order.id, "renewal entitlement applied idempotently");
            db.payment_orders_secondary()
                .update_one(
                    doc! { "_id": &order.id },
                    doc! { "$set": { "entitlement_applied": true, "entitlement_status": "applied" } },
                )
                .await?;
            Ok(None)
        }
        _ => Ok(None),
    }
}

async fn apply_activation_to_key(
    db: &Db,
    cfg: &Config,
    order: &PaymentOrder,
    key: mongodb::bson::Document,
) -> AppResult<bool> {
    let keys = raw_access_keys(db);
    let key_id = key
        .get_str("_id")
        .map_err(|_| AppError::Internal("active license has no id".into()))?;
    let previous_key_hash = key
        .get_str("key_hash")
        .map_err(|_| AppError::Internal("active license has no key hash".into()))?
        .to_string();
    let previous_activation_order_id =
        key.get_str("activation_order_id").unwrap_or_default().to_string();
    let previous_order_id = key.get("license_order_id").cloned().unwrap_or(bson::Bson::Null);
    let same_order_recovery = previous_order_id.as_str() == Some(order.id.as_str())
        && previous_activation_order_id == order.id;
    // Existing ownership by BOTH activation fields proves this exact order was
    // already applied even when a legacy row lacks the marker array. Preserve
    // its secret and expiry; the update below only backfills idempotency data.
    // A newly paid activation otherwise rotates its deterministic secret in
    // the same CAS as the plan/order metadata.
    let key_hash = if same_order_recovery {
        previous_key_hash.clone()
    } else if order.kind.as_deref() == Some("activation") {
        crate::routes::auth::hash_token_purpose(crate::routes::auth::CRED_LICENSE, &activation_plaintext_for_order(cfg, order)?)
    } else {
        previous_key_hash.clone()
    };
    let previous_plan = key.get("plan").cloned().unwrap_or(bson::Bson::Null);
    let previous_expiry = key.get("expires_at").cloned().unwrap_or(bson::Bson::Null);
    let previous_sort = key.get("license_order_sort").cloned().unwrap_or(bson::Bson::Null);
    let sort = entitlement_sort_key(order);
    let new_expiry = extended_expiry(
        key.get_datetime("expires_at").ok().copied(),
        order.paid_at,
        order.provisioned_at,
    );
    license_interleave_hook(LicenseInterleaveStage::BeforeKeyWrite, &order.id);
    let activation_filter = doc! {
                "_id": key_id,
                "active": true,
                "applied_entitlement_orders": { "$ne": &order.id },
                "$and": [plan_write_guard(order, &sort, &order.package_key)],
            };
    let result = if same_order_recovery {
        keys.update_one(
            doc! {
                "_id": key_id,
                "active": true,
                "license_order_id": &order.id,
                "activation_order_id": &order.id,
            },
            doc! {
                "$addToSet": { "applied_entitlement_orders": &order.id },
                "$set": { "updated_at": Utc::now() },
            },
        )
        .await?
    } else {
        keys.update_one(
            activation_filter,
            doc! {
                "$set": {
                    "plan": &order.package_key,
                    "expires_at": new_expiry,
                    "key_hash": &key_hash,
                    "activation_order_id": &order.id,
                    "secret_version": "order-derived-v1",
                    "license_order_id": &order.id,
                    "license_order_sort": &sort,
                    "updated_at": Utc::now(),
                },
                "$push": { "applied_entitlement_orders": &order.id },
            },
        )
        .await?
    };
    license_interleave_hook(LicenseInterleaveStage::AfterKeyWrite, &order.id);
    let user_applied = apply_user_plan(db, order, &order.package_key, Some(&key_hash)).await?;
    license_interleave_hook(LicenseInterleaveStage::AfterUserWrite, &order.id);
    let mut rolled_back = false;
    if !same_order_recovery && result.matched_count > 0 && !user_applied {
        // The key and user writes are separate on standalone MongoDB. If the
        // guarded user write loses, restore this exact pre-image only while we
        // still own the key. A newer writer changes license_order_id and makes
        // this rollback a no-op, so it cannot undo the winner.
        let rollback = keys
            .update_one(
                doc! { "_id": key_id, "license_order_id": &order.id },
                doc! {
                    "$set": {
                        "plan": previous_plan,
                        "expires_at": previous_expiry,
                        "key_hash": previous_key_hash,
                        "activation_order_id": previous_activation_order_id,
                        "license_order_id": previous_order_id,
                        "license_order_sort": previous_sort,
                        "updated_at": Utc::now(),
                    },
                    "$pull": { "applied_entitlement_orders": &order.id },
                },
            )
            .await?;
        rolled_back = rollback.matched_count > 0;
    }
    // Re-read and reconcile both sides to one deterministic winner. A stale
    // lower key can never survive next to a newer/higher user entitlement.
    let synchronized = synchronize_user_to_license(db, &order.user_id, key_id).await?;
    let winner = finalize_license_writes(db, cfg, order).await?;
    if winner {
        let current_user = raw_secondary_users(db)
            .find_one(doc! { "_id": &order.user_id })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?;
        db.payment_orders_secondary()
            .update_one(
                doc! { "_id": &order.id },
                doc! { "$set": {
                    "access_key_hash": current_user.get_str("access_key_hash").unwrap_or(""),
                    "plan": current_user.get_str("plan").unwrap_or(""),
                } },
            )
            .await?;
    }
    let _ = (synchronized, result.matched_count, rolled_back);
    Ok(winner)
}

/// Deterministic recovery secret for a paid activation order. The plaintext is
/// derived only in authorized backend paths; Mongo continues to store HMAC
/// hashes only. Domain separation prevents cross-protocol/key reuse.
pub fn activation_plaintext_for_order(
    cfg: &Config,
    order: &PaymentOrder,
) -> AppResult<String> {
    if order.kind.as_deref() != Some("activation") {
        return Err(AppError::BadRequest(
            "activation secret requested for a non-activation order".into(),
        ));
    }
    use hmac::{Hmac, KeyInit, Mac};
    use sha2::Sha256;
    type HmacSha256 = Hmac<Sha256>;
    let mut mac = <HmacSha256 as KeyInit>::new_from_slice(cfg.jwt_secret.as_bytes())
        .map_err(|_| AppError::Internal("activation secret key is invalid".into()))?;
    mac.update(b"livemorph-secondary-activation-secret-v1\0");
    mac.update(ProductId::Secondary.as_str().as_bytes());
    mac.update(b"\0");
    mac.update(order.user_id.as_bytes());
    mac.update(b"\0");
    mac.update(order.id.as_bytes());
    let digest = mac.finalize().into_bytes();
    let encoded = hex::encode(&digest[..24]).to_ascii_uppercase();
    Ok(format!(
        "SS-{}-{}-{}",
        &encoded[..16],
        &encoded[16..32],
        &encoded[32..48]
    ))
}

async fn recover_activation_secret_with_document(
    db: &Db,
    cfg: &Config,
    key: mongodb::bson::Document,
    fallback_order: Option<&PaymentOrder>,
) -> AppResult<Option<String>> {
    let key_id = key.get_str("_id").unwrap_or_default();
    let user_id = key.get_str("user_id").unwrap_or_default();
    let activation_order_id = key.get_str("activation_order_id").unwrap_or("");
    let mut activation_order = if !activation_order_id.is_empty() {
        db.payment_orders_secondary_typed()
            .find_one(doc! { "_id": activation_order_id, "user_id": user_id })
            .await?
    } else {
        None
    };
    if activation_order.is_none() {
        activation_order = db.payment_orders_secondary_typed()
            .find_one(doc! {
                "user_id": user_id,
                "kind": "activation",
                "status": "provisioned",
                "access_key_hash": key.get_str("key_hash").unwrap_or(""),
            })
            .await?;
    }
    if activation_order.is_none() {
        if let Some(fallback) = fallback_order {
            let linked = key.get_str("license_order_id").ok() == Some(fallback.id.as_str())
                || fallback.access_key_hash.as_deref() == key.get_str("key_hash").ok();
            if linked {
                activation_order = Some(fallback.clone());
            }
        }
    }
    let Some(activation_order) = activation_order else {
        return Ok(None);
    };
    if activation_order.kind.as_deref() != Some("activation")
        || activation_order.status != "provisioned"
    {
        return Ok(None);
    }
    let plaintext = activation_plaintext_for_order(cfg, &activation_order)?;
    let derived_hash = crate::routes::auth::hash_token_purpose(crate::routes::auth::CRED_LICENSE, &plaintext);
    if key.get_str("key_hash").ok() == Some(derived_hash.as_str()) {
        return Ok(Some(plaintext));
    }

    // A pre-deterministic random key whose plaintext was lost can be rotated
    // only while undelivered/unbound. Never invalidate a key already activated
    // on a device or explicitly marked delivered.
    let bound = key
        .get_str("device_id")
        .map(|device| !device.is_empty())
        .unwrap_or(false);
    if bound || key.contains_key("secret_delivered_at") {
        return Ok(None);
    }
    let rotated = raw_access_keys(db)
        .update_one(
            doc! { "_id": key_id, "active": true, "key_hash": key.get_str("key_hash").unwrap_or("") },
            doc! { "$set": {
                "key_hash": &derived_hash,
                "activation_order_id": &activation_order.id,
                "secret_version": "order-derived-v1",
                "updated_at": Utc::now(),
            } },
        )
        .await?;
    if rotated.matched_count == 0 {
        return Ok(None);
    }
    db.payment_orders_secondary().update_one(
        doc! { "_id": &activation_order.id },
        doc! { "$set": { "access_key_hash": &derived_hash } },
    ).await?;
    if !synchronize_user_to_license(db, user_id, key_id).await? {
        return Err(AppError::Conflict(
            "activation secret rotated but user/license reconciliation was rejected; retry recovery".into(),
        ));
    }
    Ok(Some(plaintext))
}

pub async fn recover_activation_secret_for_order(
    db: &Db,
    cfg: &Config,
    order: &PaymentOrder,
) -> AppResult<Option<String>> {
    if order.kind.as_deref() != Some("activation") {
        return Ok(None);
    }
    let Some(key) = raw_access_keys(db)
        .find_one(doc! { "user_id": &order.user_id, "active": true })
        .await?
    else {
        return Ok(None);
    };
    recover_activation_secret_with_document(db, cfg, key, Some(order)).await
}

pub async fn recover_activation_secret_for_key(
    db: &Db,
    cfg: &Config,
    user_id: &str,
    key_id: &str,
) -> AppResult<Option<String>> {
    let Some(key) = raw_access_keys(db)
        .find_one(doc! { "_id": key_id, "user_id": user_id, "active": true })
        .await?
    else {
        return Ok(None);
    };
    recover_activation_secret_with_document(db, cfg, key, None).await
}


async fn ensure_activation_key(
    db: &Db,
    cfg: &Config,
    _users_coll: &mongodb::Collection<User>,
    order: &PaymentOrder,
    user: &User,
) -> AppResult<Option<AccessKey>> {
    let keys = raw_access_keys(db);
    if let Some(existing) = keys
        .find_one(doc! { "user_id": &user.id, "active": true })
        .await?
    {
        let expired = existing
            .get_datetime("expires_at")
            .map(|expiry| expiry.to_chrono() <= Utc::now())
            .unwrap_or(false);
        if expired {
            keys.update_one(
                doc! { "_id": existing.get_str("_id").unwrap_or(""), "active": true },
                doc! { "$set": { "active": false, "deactivated_reason": "expired", "updated_at": Utc::now() } },
            )
            .await?;
        } else {
            apply_activation_to_key(db, cfg, order, existing).await?;
            return Ok(None);
        }
    }

    let sort = entitlement_sort_key(order);
    let current_user = raw_secondary_users(db)
        .find_one(doc! { "_id": &user.id })
        .await?
        .ok_or_else(|| AppError::NotFound("user".into()))?;
    if !plan_change_allowed(
        current_user.get_str("plan").ok(),
        current_user.get_str("license_order_sort").ok(),
        &order.package_key,
        &sort,
    ) {
        mark_entitlement_superseded(db, order).await?;
        return Ok(None);
    }

    let plan = order.package_key.clone();
    let mut ak = AccessKey::new(&plan, order.credits);
    ak.key = activation_plaintext_for_order(cfg, order)?;
    ak.key_hash = crate::routes::auth::hash_token_purpose(crate::routes::auth::CRED_LICENSE, &ak.key);
    ak.user_id = user.id.clone();
    // Settlement already granted these credits. Activation is also anchored to
    // the paid transition and carries its idempotency marker atomically at
    // insert time, so a crash before later writes cannot add another year.
    ak.credits_granted = 0.0;
    ak.expires_at = Some(extended_expiry(None, order.paid_at, order.provisioned_at));
    let mut key_document = mongodb::bson::to_document(&ak)
        .map_err(|e| AppError::Internal(format!("activation key serialize: {e}")))?;
    key_document.insert("license_order_id", &order.id);
    key_document.insert("license_order_sort", &sort);
    key_document.insert("activation_order_id", &order.id);
    key_document.insert("secret_version", "order-derived-v1");
    key_document.insert("applied_entitlement_orders", vec![&order.id]);
    license_interleave_hook(LicenseInterleaveStage::BeforeKeyInsert, &order.id);
    if let Err(e) = keys.insert_one(&key_document).await {
        if e.to_string().contains("E11000") {
            // The unique active-user index selected a winner. Apply this paid
            // order to that license at most once; never expose its plaintext.
            if let Some(existing) = keys
                .find_one(doc! { "user_id": &user.id, "active": true })
                .await?
            {
                apply_activation_to_key(db, cfg, order, existing).await?;
            }
            return Ok(None);
        }
        return Err(e.into());
    }
    license_interleave_hook(LicenseInterleaveStage::AfterKeyInsert, &order.id);

    let user_applied = apply_user_plan(db, order, &plan, Some(&ak.key_hash)).await?;
    license_interleave_hook(LicenseInterleaveStage::AfterUserWrite, &order.id);
    if !user_applied {
        // Another worker may have won the user write. Reconcile both sides to a
        // deterministic winner instead of deactivating the only active key.
        let winner = finalize_license_writes(db, cfg, order).await?;
        if winner {
            let current_user = raw_secondary_users(db)
                .find_one(doc! { "_id": &user.id })
                .await?
                .ok_or_else(|| AppError::NotFound("user".into()))?;
            db.payment_orders_secondary()
                .update_one(
                    doc! { "_id": &order.id },
                    doc! { "$set": {
                        "access_key_hash": current_user.get_str("access_key_hash").unwrap_or(""),
                        "plan": current_user.get_str("plan").unwrap_or(""),
                    } },
                )
                .await?;
            return Ok(Some(ak));
        }
        return Ok(None);
    }
    let winner = finalize_license_writes(db, cfg, order).await?;
    if winner {
        let current_user = raw_secondary_users(db)
            .find_one(doc! { "_id": &user.id })
            .await?
            .ok_or_else(|| AppError::NotFound("user".into()))?;
        db.payment_orders_secondary()
            .update_one(
                doc! { "_id": &order.id },
                doc! { "$set": {
                    "access_key_hash": current_user.get_str("access_key_hash").unwrap_or(""),
                    "plan": current_user.get_str("plan").unwrap_or(""),
                } },
            )
            .await?;
    } else {
        return Ok(None);
    }
    info!(user = %user.id, order = %order.id, "activation order provisioned: access key minted");
    Ok(Some(ak))
}

/// Revoke only the entitlement owned by this order. An older refund must not
/// deactivate a license that a later activation/upgrade/renewal has since
/// replaced. Legacy activation rows may use their stored hash only when the
/// key has no newer order owner.
pub async fn revoke_secondary_entitlement_for_refund(
    db: &Db,
    order: &PaymentOrder,
) -> AppResult<()> {
    match order.kind.as_deref() {
        Some("starter_pack") => {
            raw_secondary_users(db)
                .update_one(
                    doc! { "_id": &order.user_id, "starter_pack_order_id": &order.id },
                    doc! {
                        "$unset": { "starter_pack": "", "starter_pack_order_id": "" },
                        "$set": { "updated_at": Utc::now() },
                    },
                )
                .await?;
        }
        Some("activation") | Some("upgrade") | Some("renew") => {
            let keys = raw_access_keys(db);
            let mut owner_filter = doc! {
                "user_id": &order.user_id,
                "active": true,
                "license_order_id": &order.id,
            };
            if order.kind.as_deref() == Some("activation") {
                if let Some(hash) = order.access_key_hash.as_deref() {
                    owner_filter = doc! {
                        "user_id": &order.user_id,
                        "active": true,
                        "$or": [
                            { "license_order_id": &order.id },
                            {
                                "key_hash": hash,
                                "$and": [{ "$or": [
                                    { "license_order_id": { "$exists": false } },
                                    { "license_order_id": bson::Bson::Null },
                                ]}],
                            },
                        ],
                    };
                }
            }
            keys.update_many(
                owner_filter,
                doc! { "$set": {
                    "active": false,
                    "deactivated_reason": "refunded",
                    "refunded_order_id": &order.id,
                    "updated_at": Utc::now(),
                } },
            )
            .await?;
            let mut user_filter = doc! {
                "_id": &order.user_id,
                "license_order_id": &order.id,
            };
            if order.kind.as_deref() == Some("activation") {
                if let Some(hash) = order.access_key_hash.as_deref() {
                    user_filter = doc! {
                        "_id": &order.user_id,
                        "$or": [
                            { "license_order_id": &order.id },
                            {
                                "access_key_hash": hash,
                                "$and": [{ "$or": [
                                    { "license_order_id": { "$exists": false } },
                                    { "license_order_id": bson::Bson::Null },
                                ]}],
                            },
                        ],
                    };
                }
            }
            raw_secondary_users(db)
                .update_one(
                    user_filter,
                    doc! {
                        "$unset": {
                            "access_key_hash": "",
                            "plan": "",
                            "license_order_id": "",
                            "license_order_sort": "",
                        },
                        "$set": {
                            "tier": "free",
                            "refunded_license_order_id": &order.id,
                            "updated_at": Utc::now(),
                        },
                    },
                )
                .await?;
        }
        _ => {}
    }
    Ok(())
}


fn platform_budget_enforced(cfg: &Config) -> bool {
    cfg.is_production() || !cfg.allow_credits_adjust
}

pub async fn debit_decart_budget(
    db: &Db,
    cfg: &Config,
    seconds: f64,
    charge_id: &str,
) -> AppResult<()> {
    if !platform_budget_enforced(cfg) {
        return Ok(());
    }
    if seconds <= 0.0 {
        return Ok(());
    }
    let cost = seconds * cfg.decart_usd_per_second;
    if cost <= 0.0 {
        return Ok(());
    }
    let coll = wallet_coll(db);
    // Exactly-once budget burn: charge_id is recorded in the same conditional
    // update as the balance decrement. A duplicate retry returns success
    // without burning again; genuine exhaustion still fails closed.
    let filter = doc! {
        "_id": WALLET_ID,
        "billed_charges": { "$ne": charge_id },
        "decart_budget_usd": { "$gte": cost },
    };
    let update = doc! {
        "$inc": { "decart_budget_usd": -cost },
        "$push": { "billed_charges": charge_id },
        "$set": { "updated_at": Utc::now() }
    };
    let mut res = coll.update_one(filter.clone(), update.clone()).await?;
    if res.matched_count == 0 {
        get_or_create_wallet(db).await?;
        // A duplicate charge is a successful no-op, not budget exhaustion.
        if coll
            .count_documents(doc! { "_id": WALLET_ID, "billed_charges": charge_id })
            .await?
            > 0
        {
            return Ok(());
        }
        res = coll.update_one(filter, update).await?;
        if res.matched_count == 0
            && coll
                .count_documents(doc! { "_id": WALLET_ID, "billed_charges": charge_id })
                .await?
                == 0
        {
            return Err(AppError::PaymentRequired(
                "platform Decart budget exhausted — top up Decart account / wait for new purchases"
                    .into(),
            ));
        }
    }
    Ok(())
}

/// Crash-recovery reconciler: find `provisioned` orders that set
/// `credit_applied=true` but are missing their `purchase` ledger row (an
/// audit gap from a crash between the credit and the ledger insert). This is
/// AUDIT-ONLY: in the settle path the ledger row is inserted BEFORE the order
/// is finalized to `provisioned`, so a `provisioned` row implies the credit
/// already landed — the reconciler must NEVER re-`$inc` the user (that would
/// double-credit). It only writes the missing audit ledger row. Genuinely
/// uncredited orders stuck in `provisioning` are healed by the 120 s reclaim.
pub async fn reconcile_orphaned_provisions(db: &Db, _cfg: &Config) -> AppResult<usize> {
    use futures_util::TryStreamExt;
    let mut fixed = 0usize;
    for secondary in [false, true] {
        let orders_coll = if secondary {
            db.db_secondary.collection::<PaymentOrder>("payment_orders")
        } else {
            db.db.collection::<PaymentOrder>("payment_orders")
        };
        let ledger_coll = if secondary {
            db.db_secondary
                .collection::<mongodb::bson::Document>("credit_ledger")
        } else {
            db.db.collection::<mongodb::bson::Document>("credit_ledger")
        };
        let users_coll = if secondary {
            db.users_secondary()
        } else {
            db.users()
        };
        let mut cursor = orders_coll
            .find(doc! { "status": "provisioned", "credit_applied": true })
            .await?;
        while let Some(order) = cursor.try_next().await? {
            if ledger_coll
                .find_one(doc! { "ref_id": &order.id, "kind": "purchase" })
                .await?
                .is_some()
            {
                continue;
            }
            // The historical post-purchase balance was not persisted and must
            // not be invented. Record the actual balance observed NOW and label
            // both the field and note accordingly. The numeric value preserves
            // the existing CreditLedgerEntry/API schema; `balance_after_basis`
            // prevents it from being mistaken for historical semantics.
            let Some(user) = users_coll.find_one(doc! { "_id": &order.user_id }).await? else {
                tracing::warn!(order = %order.id, "skipping ledger reconciliation because the user is missing");
                continue;
            };
            let entry = doc! {
                "_id": new_id(),
                "user_id": &order.user_id,
                "delta": order.credits,
                "balance_after": user.total_credits(),
                "balance_after_basis": "current_at_reconciliation",
                "kind": "purchase",
                "ref_id": &order.id,
                "note": "reconciled audit row after crash; balance_after is the current balance observed at reconciliation, not the historical post-purchase balance",
                "created_at": bson::DateTime::from_chrono(Utc::now()),
            };
            match ledger_coll.insert_one(&entry).await {
                Ok(_) => {
                    tracing::warn!(order = %order.id, "reconciled missing purchase ledger row (audit only; current balance labeled)");
                    fixed += 1;
                }
                Err(e)
                    if e.to_string().contains("11000")
                        || e.to_string().contains("duplicate key") => {}
                Err(e) => return Err(e.into()),
            }
        }
    }
    Ok(fixed)
}

/// One-year renewal expiry anchored to the paid transition. Repeated calls
/// with the same order timestamps always return the same instant.
#[cfg(test)]
fn renewal_expiry(
    paid_at: Option<bson::DateTime>,
    provisioned_at: Option<bson::DateTime>,
) -> bson::DateTime {
    let base = paid_at
        .or(provisioned_at)
        .map(|t| t.to_chrono())
        .unwrap_or_else(Utc::now);
    bson::DateTime::from_chrono(base + chrono::Duration::days(365))
}

fn upgrade_source_is_valid(
    source: Option<&str>,
    current: &str,
    current_order_sort: Option<&str>,
    target: &str,
    incoming_order_sort: &str,
) -> bool {
    // Legacy orders predate source_plan and remain governed by their stored
    // price. An unchanged source needs no ordering metadata.
    let Some(expected) = source else {
        return true;
    };
    if expected.eq_ignore_ascii_case(current) {
        return true;
    }

    // A plan mismatch is valid only when an ordered paid entitlement advanced
    // beyond the captured source. A higher-rank incoming order may win even if
    // it is older (older pro versus newer creator). Otherwise the incoming
    // order must be at least as new as the current owner; this lets a newer,
    // lower-rank paid sibling settle and become superseded without allowing an
    // arbitrarily old stale order to bypass source validation.
    let Some(current_sort) = current_order_sort.filter(|sort| !sort.is_empty()) else {
        return false;
    };
    plan_rank(current) > plan_rank(expected)
        && (plan_rank(target) > plan_rank(current) || current_sort <= incoming_order_sort)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn platform_budget_is_bypassed_only_by_development_credit_adjustment() {
        let mut cfg = crate::config::Config::from_env().expect("test env loads");
        cfg.rust_env = "development".into();
        cfg.allow_credits_adjust = false;
        assert!(platform_budget_enforced(&cfg));
        cfg.allow_credits_adjust = true;
        assert!(!platform_budget_enforced(&cfg));
        cfg.rust_env = "production".into();
        assert!(platform_budget_enforced(&cfg));
    }

    #[test]
    fn upgrade_source_validation_is_rank_and_order_aware() {
        assert!(upgrade_source_is_valid(
            Some("starter"),
            "starter",
            None,
            "creator",
            "020:incoming"
        ));
        assert!(upgrade_source_is_valid(
            Some("Starter"),
            "STARTER",
            None,
            "creator",
            "020:incoming"
        ));
        assert!(upgrade_source_is_valid(
            Some("starter"),
            "creator",
            Some("020:newer-creator"),
            "pro",
            "010:older-pro"
        ));
        assert!(upgrade_source_is_valid(
            Some("starter"),
            "pro",
            Some("010:older-pro"),
            "creator",
            "020:newer-creator"
        ));
        assert!(!upgrade_source_is_valid(
            Some("starter"),
            "pro",
            Some("020:newer-pro"),
            "creator",
            "010:older-creator"
        ));
        assert!(!upgrade_source_is_valid(
            Some("starter"),
            "creator",
            None,
            "pro",
            "010:older-pro"
        ));
        assert!(upgrade_source_is_valid(
            None,
            "creator",
            None,
            "pro",
            "010:older-pro"
        ));
    }

    #[test]
    fn renewal_expiry_is_stable_across_self_healing_polls() {
        let paid = chrono::DateTime::parse_from_rfc3339("2026-01-15T12:00:00Z")
            .unwrap()
            .with_timezone(&Utc);
        let paid_bson = bson::DateTime::from_chrono(paid);
        let expected = paid + chrono::Duration::days(365);
        assert_eq!(
            renewal_expiry(Some(paid_bson), None).to_chrono().timestamp(),
            expected.timestamp()
        );
        assert_eq!(
            renewal_expiry(Some(paid_bson), Some(bson::DateTime::from_chrono(Utc::now())))
                .to_chrono()
                .timestamp(),
            expected.timestamp(),
            "provisioned_at and later poll times must not extend the term"
        );
    }
}
