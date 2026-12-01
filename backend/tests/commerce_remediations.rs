//! Focused regressions for the commerce remediations in this change.
//!
//! Pure tests always run. Database/Actix tests are opt-in and require a
//! disposable MongoDB started with test commands enabled:
//!
//! LIVEMORPH_TEST_MONGODB_URI=mongodb://127.0.0.1:27017 \
//!   cargo test --test commerce_remediations -- --ignored --test-threads=1

use std::sync::Arc;

use actix_web::{http::StatusCode, test as actix_test, web, App, HttpServer};
use chrono::Utc;
use livemorph_backend::auth::{issue_pair_for, middleware::JwtAuth};
use livemorph_backend::config::Config;
use livemorph_backend::db::Db;
use livemorph_backend::models::{AccessKey, PaymentOrder, User};
use livemorph_backend::product::ProductId;
use livemorph_backend::routes;
use livemorph_backend::routes::credits::record_committed_audit;
use livemorph_backend::routes::keys::{
    claim_zero_grant_binding, set_key_replacement_interleave_hook,
    set_key_replacement_read_interleave_hook,
};
use livemorph_backend::routes::payments::{classify_provider_refund_status, ProviderRefundStage};
use livemorph_backend::services::billing::{self, order_operation_key, plan_change_allowed};
use mongodb::bson::{doc, Document};
use serde_json::{json, Value};
use uuid::Uuid;

#[test]
fn provider_refund_requires_terminal_success() {
    for status in ["processed", "completed", "successful", "refunded"] {
        assert_eq!(
            classify_provider_refund_status(Some(status)),
            ProviderRefundStage::Confirmed
        );
    }
    for status in [None, Some(""), Some("pending"), Some("queued"), Some("unknown")] {
        assert_eq!(
            classify_provider_refund_status(status),
            ProviderRefundStage::Pending
        );
    }
    for status in ["failed", "cancelled", "rejected"] {
        assert_eq!(
            classify_provider_refund_status(Some(status)),
            ProviderRefundStage::Failed
        );
    }
}

#[test]
fn entitlement_order_and_rank_guards_reject_regressions() {
    assert!(plan_change_allowed(
        Some("starter"),
        Some("010:old"),
        "creator",
        "020:new"
    ));
    assert!(!plan_change_allowed(
        Some("pro"),
        Some("020:new"),
        "creator",
        "030:later"
    ));
    // Rank dominates payment time: older pro supersedes newer creator. This is
    // required for both first-insert schedules to select the same license.
    assert!(plan_change_allowed(
        Some("creator"),
        Some("020:new"),
        "pro",
        "010:older"
    ));
    // Timestamp still breaks ties within one rank, and never permits a drop.
    assert!(!plan_change_allowed(
        Some("creator"),
        Some("020:new"),
        "creator",
        "010:older"
    ));
    assert!(plan_change_allowed(None, None, "starter", "001:first"));
}

#[test]
fn financial_operation_ids_include_product_namespace() {
    let primary = order_operation_key(ProductId::LiveMorph, "same-order");
    let secondary = order_operation_key(ProductId::Secondary, "same-order");
    assert_ne!(primary, secondary);
    assert!(primary.contains("livemorph:same-order"));
    assert!(secondary.contains("secondary:same-order"));
}

#[tokio::test]
async fn committed_audit_failure_is_not_rethrown_as_a_mutation_failure() {
    let recorded = record_committed_audit("forced-test", async {
        Err::<(), _>("forced ledger outage")
    })
    .await;
    assert!(!recorded, "the audit gap remains observable to the caller/log");
    let duplicate = record_committed_audit("forced-test", async {
        Err::<(), _>("E11000 duplicate key")
    })
    .await;
    assert!(duplicate);
}

struct Fixture {
    db: Db,
    cfg: Config,
    admin: mongodb::Database,
}

impl Fixture {
    async fn new(label: &str) -> Self {
        let uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI")
            .expect("set LIVEMORPH_TEST_MONGODB_URI to disposable MongoDB");
        let suffix = Uuid::new_v4().simple().to_string();
        let mut cfg: Config = serde_json::from_value(json!({
            "mongodb_uri": uri,
            "jwt_secret": "commerce-remediation-test-secret-not-for-production",
            "decart_api_key": "not-used",
            "rust_env": "test",
            "admin_secret": "commerce-admin-secret-0123456789"
        }))
        .expect("test config deserializes");
        cfg.mongodb_db = format!("cm_{label}_{suffix}");
        cfg.mongodb_db_secondary = format!("cs_{label}_{suffix}");
        cfg.seed_starter_catalog = false;
        cfg.allow_manual_payments = false;
        cfg.allow_credits_adjust = false;
        let admin_client = mongodb::Client::with_uri_str(&cfg.mongodb_uri)
            .await
            .expect("admin client");
        let admin = admin_client.database("admin");
        let db = Db::connect(&cfg).await.expect("connect isolated DBs");
        Self { db, cfg, admin }
    }

    async fn cleanup(&self) {
        self.db.db.drop().await.expect("drop primary test DB");
        self.db
            .db_secondary
            .drop()
            .await
            .expect("drop secondary test DB");
    }

    async fn user(&self, product: ProductId, id: &str, credit: f64, bonus: f64) -> User {
        let mut user = User::new(
            format!("{id}-{}@commerce.test", Uuid::new_v4().simple()),
            Some(id.into()),
            bonus,
        );
        user.id = id.into();
        user.product = product.as_str().into();
        user.credit_balance = credit;
        self.users(product)
            .insert_one(&user)
            .await
            .expect("insert user");
        user
    }

    fn users(&self, product: ProductId) -> mongodb::Collection<User> {
        match product {
            ProductId::LiveMorph => self.db.users(),
            ProductId::Secondary => self.db.users_secondary(),
        }
    }

    fn orders(&self, product: ProductId) -> mongodb::Collection<PaymentOrder> {
        match product {
            ProductId::LiveMorph => self.db.db.collection("payment_orders"),
            ProductId::Secondary => self.db.payment_orders_secondary_typed(),
        }
    }

    fn raw_orders(&self, product: ProductId) -> mongodb::Collection<Document> {
        match product {
            ProductId::LiveMorph => self.db.db.collection("payment_orders"),
            ProductId::Secondary => self.db.payment_orders_secondary(),
        }
    }

    fn token(&self, user: &User, product: ProductId) -> String {
        issue_pair_for(
            &self.cfg,
            &user.id,
            &user.email,
            product.as_str(),
            user.token_version,
        )
        .expect("issue access token")
        .access_token
    }

    async fn fail_next_insert(&self) {
        self.admin
            .run_command(doc! {
                "configureFailPoint": "failCommand",
                "mode": { "times": 1 },
                "data": { "failCommands": ["insert"], "errorCode": 131 },
            })
            .await
            .expect("enable one-shot insert failure");
    }
}

fn order(id: &str, user_id: &str, product: ProductId, kind: Option<&str>) -> PaymentOrder {
    let now = bson::DateTime::from_chrono(Utc::now());
    PaymentOrder {
        id: id.into(),
        user_id: user_id.into(),
        product: product.as_str().into(),
        package_key: "creator".into(),
        credits: 50.0,
        amount_usd: 10.0,
        amount_subunit: 1_000,
        currency: "USD".into(),
        provider: "paystack".into(),
        status: "provisioned".into(),
        provider_ref: Some(format!("ref-{id}")),
        provider_access_code: None,
        authorization_url: None,
        pay_address: None,
        pay_amount: None,
        pay_currency: None,
        network: None,
        crypto_status: None,
        kind: kind.map(str::to_string),
        plan: kind.map(|_| "creator".into()),
        source_plan: None,
        access_key_hash: None,
        access_key_plain: None,
        device_id: None,
        created_at: now,
        paid_at: Some(now),
        claimed_at: None,
        provisioned_at: Some(now),
        credit_applied: Some(true),
        dev_mode: None,
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "requires disposable MongoDB"]
async fn active_license_uniqueness_and_zero_grant_race_have_one_device_winner() {
    let fixture = Fixture::new("keyrace").await;
    let user = fixture.user(ProductId::Secondary, "license-user", 0.0, 0.0).await;
    let mut key = AccessKey::new("creator", 0.0);
    key.user_id = user.id.clone();
    fixture
        .db
        .access_keys_secondary()
        .insert_one(&key)
        .await
        .expect("insert bound key");

    let mut duplicate = AccessKey::new("creator", 0.0);
    duplicate.user_id = user.id.clone();
    let error = fixture
        .db
        .access_keys_secondary()
        .insert_one(&duplicate)
        .await
        .expect_err("second active key for the same account must be rejected");
    assert!(error.to_string().contains("E11000"), "{error}");

    let activated_at = bson::DateTime::from_chrono(Utc::now());
    let (first, second) = tokio::join!(
        claim_zero_grant_binding(&fixture.db, &key.id, &user.id, "device-a", activated_at),
        claim_zero_grant_binding(&fixture.db, &key.id, &user.id, "device-b", activated_at),
    );
    assert_eq!(usize::from(first.is_ok()) + usize::from(second.is_ok()), 1);
    let winner = if first.is_ok() { "device-a" } else { "device-b" };
    let loser = if first.is_ok() { "device-b" } else { "device-a" };
    assert!(claim_zero_grant_binding(&fixture.db, &key.id, &user.id, winner, activated_at)
        .await
        .is_ok());
    assert!(claim_zero_grant_binding(&fixture.db, &key.id, &user.id, loser, activated_at)
        .await
        .is_err());
    let persisted = fixture
        .db
        .access_keys_secondary()
        .find_one(doc! { "_id": &key.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(persisted.device_id.as_deref(), Some(winner));
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires disposable MongoDB"]
async fn renewal_replay_does_not_extend_twice_and_upgrade_cannot_downgrade() {
    let fixture = Fixture::new("entitle").await;
    let mut user = fixture.user(ProductId::Secondary, "renew-user", 0.0, 0.0).await;
    user.plan = Some("creator".into());
    fixture
        .users(ProductId::Secondary)
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "plan": "creator" } })
        .await
        .unwrap();
    let base_expiry = Utc::now() + chrono::Duration::days(30);
    let mut key = AccessKey::new("creator", 0.0);
    key.user_id = user.id.clone();
    key.expires_at = Some(bson::DateTime::from_chrono(base_expiry));
    fixture.db.access_keys_secondary().insert_one(&key).await.unwrap();

    let mut renew = order("renew-once", &user.id, ProductId::Secondary, Some("renew"));
    fixture.orders(ProductId::Secondary).insert_one(&renew).await.unwrap();
    for _ in 0..2 {
        billing::settle_and_provision_in(&fixture.db, &fixture.cfg, &mut renew, ProductId::Secondary)
            .await
            .expect("renewal/self-heal succeeds");
    }
    let raw_key = fixture
        .db
        .db_secondary
        .collection::<Document>("access_keys")
        .find_one(doc! { "_id": &key.id })
        .await
        .unwrap()
        .unwrap();
    let expected = base_expiry + chrono::Duration::days(365);
    assert_eq!(raw_key.get_datetime("expires_at").unwrap().to_chrono().timestamp(), expected.timestamp());
    assert_eq!(
        raw_key
            .get_array("applied_entitlement_orders")
            .unwrap()
            .iter()
            .filter(|id| id.as_str() == Some("renew-once"))
            .count(),
        1
    );

    let mut downgrade = order("downgrade", &user.id, ProductId::Secondary, Some("upgrade"));
    downgrade.plan = Some("starter".into());
    downgrade.package_key = "starter".into();
    downgrade.paid_at = Some(bson::DateTime::from_chrono(Utc::now() + chrono::Duration::days(1)));
    fixture.orders(ProductId::Secondary).insert_one(&downgrade).await.unwrap();
    billing::settle_and_provision_in(
        &fixture.db,
        &fixture.cfg,
        &mut downgrade,
        ProductId::Secondary,
    )
    .await
    .expect("superseded/downgrade order is a safe no-op");
    let raw_key = fixture
        .db
        .db_secondary
        .collection::<Document>("access_keys")
        .find_one(doc! { "_id": &key.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(raw_key.get_str("plan").unwrap(), "creator");
    assert_eq!(raw_key.get_datetime("expires_at").unwrap().to_chrono().timestamp(), expected.timestamp());
    let raw_order = fixture
        .raw_orders(ProductId::Secondary)
        .find_one(doc! { "_id": "downgrade" })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(raw_order.get_str("entitlement_status").unwrap(), "superseded");
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn production_admin_refund_targets_order_owner_preserves_split_and_revokes_once() {
    let mut fixture = Fixture::new("refund").await;
    // Connect with the disposable local test URI first, then exercise the
    // production request guards (ALLOW_CREDITS_ADJUST remains false).
    fixture.cfg.rust_env = "production".into();
    let target = fixture
        .user(ProductId::Secondary, "refund-target", 100.0, 40.0)
        .await;
    fixture
        .users(ProductId::Secondary)
        .update_one(
            doc! { "_id": &target.id },
            doc! { "$set": { "plan": "creator", "license_order_id": "shared-refund" } },
        )
        .await
        .unwrap();
    let admin = fixture.user(ProductId::Secondary, "refund-admin", 5.0, 0.0).await;
    let primary_sentinel = fixture
        .user(ProductId::LiveMorph, "refund-target", 777.0, 0.0)
        .await;

    let mut secondary_order = order("shared-refund", &target.id, ProductId::Secondary, Some("activation"));
    secondary_order.status = "refund_pending".into();
    fixture.orders(ProductId::Secondary).insert_one(&secondary_order).await.unwrap();
    let operation = order_operation_key(ProductId::Secondary, &secondary_order.id);
    fixture
        .raw_orders(ProductId::Secondary)
        .update_one(
            doc! { "_id": &secondary_order.id },
            doc! { "$set": {
                "provider_refund_status": "confirmed",
                "revenue_usd": 10.0,
                "decart_budget_usd": 6.5,
            } },
        )
        .await
        .unwrap();
    let mut primary_order = order("shared-refund", &primary_sentinel.id, ProductId::LiveMorph, None);
    primary_order.status = "refund_pending".into();
    fixture.orders(ProductId::LiveMorph).insert_one(&primary_order).await.unwrap();

    let mut key = AccessKey::new("creator", 0.0);
    key.user_id = target.id.clone();
    fixture.db.access_keys_secondary().insert_one(&key).await.unwrap();
    fixture
        .db
        .db_secondary
        .collection::<Document>("access_keys")
        .update_one(
            doc! { "_id": &key.id },
            doc! { "$set": { "license_order_id": &secondary_order.id, "license_order_sort": "001:shared-refund" } },
        )
        .await
        .unwrap();
    fixture
        .raw_orders(ProductId::Secondary)
        .update_one(doc! { "_id": &secondary_order.id }, doc! { "$set": { "access_key_hash": &key.key_hash } })
        .await
        .unwrap();
    secondary_order.access_key_hash = Some(key.key_hash.clone());

    billing::get_or_create_wallet(&fixture.db).await.unwrap();
    fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .update_one(
            doc! { "_id": "platform" },
            doc! { "$set": {
                "revenue_usd": 10.0,
                "decart_budget_usd": 6.5,
                "funded_orders": [&operation],
            } },
        )
        .await
        .unwrap();

    let token = fixture.token(&admin, ProductId::Secondary);
    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth { config: cfg, db: fixture.db.clone() })
            .service(web::scope("/api/v1").configure(routes::payments::configure)),
    )
    .await;
    let request = || {
        actix_test::TestRequest::post()
            .uri("/api/v1/payments/orders/refund")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({
                "order_id": "shared-refund",
                "reason": "test refund",
                "admin_secret": fixture.cfg.admin_secret,
            }))
            .to_request()
    };
    // Force the post-debit refund ledger insert to fail. The HTTP result must
    // still be committed/successful, the exact bonus-first receipt must remain,
    // and the idempotent replay below must repair the audit without a new debit.
    fixture.fail_next_insert().await;
    let response = actix_test::call_service(&app, request()).await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["status"].as_str(), Some("refunded"));
    assert_eq!(body["revoked_credits"].as_f64(), Some(50.0));
    assert_eq!(body["balance"]["id"].as_str(), Some(target.id.as_str()));
    assert_eq!(body["balance"]["credit_balance"].as_f64(), Some(90.0));
    assert_eq!(body["balance"]["bonus_balance"].as_f64(), Some(0.0));

    let refunded_target = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &target.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!((refunded_target.credit_balance, refunded_target.bonus_balance), (90.0, 0.0));
    let raw_target = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &target.id })
        .await
        .unwrap()
        .unwrap();
    let receipt = raw_target.get_array("refund_receipts").unwrap()[0]
        .as_document()
        .unwrap();
    assert_eq!(receipt.get_f64("bonus_debited").unwrap(), 40.0);
    assert_eq!(receipt.get_f64("credit_debited").unwrap(), 10.0);
    assert!(refunded_target.plan.is_none());
    let key_after = fixture
        .db
        .access_keys_secondary()
        .find_one(doc! { "_id": &key.id })
        .await
        .unwrap()
        .unwrap();
    assert!(!key_after.active);
    assert_eq!(
        fixture
            .users(ProductId::LiveMorph)
            .find_one(doc! { "_id": &primary_sentinel.id })
            .await
            .unwrap()
            .unwrap()
            .credit_balance,
        777.0
    );
    assert_eq!(
        fixture
            .orders(ProductId::LiveMorph)
            .find_one(doc! { "_id": "shared-refund" })
            .await
            .unwrap()
            .unwrap()
            .status,
        "refund_pending"
    );
    assert_eq!(
        fixture
            .users(ProductId::Secondary)
            .find_one(doc! { "_id": &admin.id })
            .await
            .unwrap()
            .unwrap()
            .credit_balance,
        5.0
    );

    assert_eq!(
        fixture
            .db
            .ledger_secondary()
            .count_documents(doc! { "kind": "refund", "ref_id": "shared-refund" })
            .await
            .unwrap(),
        0,
        "the forced outage removed the first audit row without rolling back/corrupting the committed split"
    );
    let replay = actix_test::call_service(&app, request()).await;
    assert_eq!(replay.status(), StatusCode::OK);
    let replay_body: Value = actix_test::read_body_json(replay).await;
    assert_eq!(replay_body["already"].as_bool(), Some(true));
    let after_replay = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &target.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!((after_replay.credit_balance, after_replay.bonus_balance), (90.0, 0.0));
    assert_eq!(
        fixture
            .db
            .ledger_secondary()
            .count_documents(doc! { "kind": "refund", "ref_id": "shared-refund" })
            .await
            .unwrap(),
        1
    );
    let wallet = fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .find_one(doc! { "_id": "platform" })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(wallet.get_f64("revenue_usd").unwrap(), 0.0);
    assert_eq!(wallet.get_f64("decart_budget_usd").unwrap(), 0.0);
    assert_eq!(
        wallet
            .get_array("refunded_orders")
            .unwrap()
            .iter()
            .filter(|id| id.as_str() == Some(operation.as_str()))
            .count(),
        1
    );
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires disposable MongoDB"]
async fn refund_marker_is_not_evicted_at_former_ten_thousand_entry_limit() {
    let fixture = Fixture::new("markers").await;
    let user = fixture.user(ProductId::LiveMorph, "marker-user", 0.0, 0.0).await;
    let mut first = order("marker-first", &user.id, ProductId::LiveMorph, None);
    first.status = "refunded".into();
    let mut second = order("marker-second", &user.id, ProductId::LiveMorph, None);
    second.status = "refunded".into();
    let first_operation = order_operation_key(ProductId::LiveMorph, &first.id);
    let second_operation = order_operation_key(ProductId::LiveMorph, &second.id);
    for order in [&first, &second] {
        fixture.orders(ProductId::LiveMorph).insert_one(order).await.unwrap();
        fixture
            .raw_orders(ProductId::LiveMorph)
            .update_one(
                doc! { "_id": &order.id },
                doc! { "$set": { "revenue_usd": 10.0, "decart_budget_usd": 6.0 } },
            )
            .await
            .unwrap();
    }
    let mut refunded = vec![first_operation.clone()];
    refunded.extend((0..9_999).map(|index| format!("old-marker-{index}")));
    fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .insert_one(doc! {
            "_id": "platform",
            "revenue_usd": 100.0,
            "decart_budget_usd": 60.0,
            "funded_orders": [&first_operation, &second_operation],
            "refunded_orders": refunded,
            "updated_at": Utc::now(),
        })
        .await
        .unwrap();

    billing::reverse_wallet_for_refund_in(
        &fixture.db,
        &fixture.cfg,
        &second,
        ProductId::LiveMorph,
    )
    .await
    .expect("append the 10,001st marker without eviction");
    billing::reverse_wallet_for_refund_in(
        &fixture.db,
        &fixture.cfg,
        &first,
        ProductId::LiveMorph,
    )
    .await
    .expect("the original marker still suppresses a second reversal");
    let wallet = fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .find_one(doc! { "_id": "platform" })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(wallet.get_f64("revenue_usd").unwrap(), 90.0);
    assert_eq!(wallet.get_f64("decart_budget_usd").unwrap(), 54.0);
    let markers = wallet.get_array("refunded_orders").unwrap();
    assert_eq!(markers.len(), 10_001);
    assert_eq!(
        markers
            .iter()
            .filter(|id| id.as_str() == Some(first_operation.as_str()))
            .count(),
        1
    );

    let mut unfunded = order("marker-unfunded", &user.id, ProductId::LiveMorph, None);
    unfunded.status = "refunded".into();
    fixture.orders(ProductId::LiveMorph).insert_one(&unfunded).await.unwrap();
    fixture
        .raw_orders(ProductId::LiveMorph)
        .update_one(
            doc! { "_id": &unfunded.id },
            doc! { "$set": { "revenue_usd": 50.0, "decart_budget_usd": 30.0 } },
        )
        .await
        .unwrap();
    billing::reverse_wallet_for_refund_in(
        &fixture.db,
        &fixture.cfg,
        &unfunded,
        ProductId::LiveMorph,
    )
    .await
    .expect("unfunded snapshot is explicitly skipped, not subtracted from other revenue");
    let wallet_after_skip = fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .find_one(doc! { "_id": "platform" })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(wallet_after_skip.get_f64("revenue_usd").unwrap(), 90.0);
    assert_eq!(wallet_after_skip.get_f64("decart_budget_usd").unwrap(), 54.0);
    assert_eq!(
        fixture
            .raw_orders(ProductId::LiveMorph)
            .find_one(doc! { "_id": &unfunded.id })
            .await
            .unwrap()
            .unwrap()
            .get_str("wallet_reversal_status")
            .unwrap(),
        "skipped_unfunded"
    );
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB with enableTestCommands"]
async fn ledger_outage_returns_committed_admin_set_and_no_session_burn_success() {
    let mut fixture = Fixture::new("audit").await;
    fixture.cfg.rust_env = "development".into();
    fixture.cfg.allow_credits_adjust = true;
    let user = fixture.user(ProductId::LiveMorph, "audit-user", 100.0, 0.0).await;
    let token = fixture.token(&user, ProductId::LiveMorph);
    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth { config: cfg, db: fixture.db.clone() })
            .service(web::scope("/api/v1").configure(routes::credits::configure)),
    )
    .await;

    fixture.fail_next_insert().await;
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/credits/add")
            .insert_header(("X-Frontend-Id", "livemorph"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({ "amount": 10.0, "admin_secret": fixture.cfg.admin_secret }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK, "post-commit audit failure must not request a retry");
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["total"].as_f64(), Some(110.0));

    fixture.fail_next_insert().await;
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/credits/add")
            .insert_header(("X-Frontend-Id", "livemorph"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({ "set_total": 80.0, "admin_secret": fixture.cfg.admin_secret }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["total"].as_f64(), Some(80.0));

    fixture.fail_next_insert().await;
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/credits/burn")
            .insert_header(("X-Frontend-Id", "livemorph"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({ "amount": 10.0, "reason": "no-session" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["total"].as_f64(), Some(70.0));
    assert_eq!(
        fixture
            .users(ProductId::LiveMorph)
            .find_one(doc! { "_id": &user.id })
            .await
            .unwrap()
            .unwrap()
            .total_credits(),
        70.0
    );
    assert_eq!(
        fixture
            .db
            .ledger()
            .count_documents(doc! { "user_id": &user.id })
            .await
            .unwrap(),
        0,
        "all three one-shot audit inserts were forced to fail"
    );
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn concurrent_positive_adjustments_record_real_post_images() {
    let mut fixture = Fixture::new("adjust").await;
    fixture.cfg.rust_env = "development".into();
    fixture.cfg.allow_credits_adjust = true;
    let user = fixture.user(ProductId::LiveMorph, "adjust-user", 0.0, 0.0).await;
    let token = fixture.token(&user, ProductId::LiveMorph);
    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth { config: cfg, db: fixture.db.clone() })
            .service(web::scope("/api/v1").configure(routes::credits::configure)),
    )
    .await;
    let calls = (0..6).map(|_| {
        actix_test::call_service(
            &app,
            actix_test::TestRequest::post()
                .uri("/api/v1/credits/adjust")
                .insert_header(("X-Frontend-Id", "livemorph"))
                .insert_header(("Authorization", format!("Bearer {token}")))
                .set_json(json!({ "amount": 1.0, "note": "concurrency" }))
                .to_request(),
        )
    });
    let responses = futures_util::future::join_all(calls).await;
    let mut response_totals = Vec::new();
    for response in responses {
        assert_eq!(response.status(), StatusCode::OK);
        let body: Value = actix_test::read_body_json(response).await;
        response_totals.push(body["total"].as_f64().unwrap());
    }
    response_totals.sort_by(f64::total_cmp);
    assert_eq!(response_totals, vec![1.0, 2.0, 3.0, 4.0, 5.0, 6.0]);

    use futures_util::TryStreamExt;
    let mut cursor = fixture
        .db
        .ledger()
        .find(doc! { "user_id": &user.id, "kind": "purchase" })
        .await
        .unwrap();
    let mut ledger_totals = Vec::new();
    while let Some(entry) = cursor.try_next().await.unwrap() {
        ledger_totals.push(entry.balance_after);
    }
    ledger_totals.sort_by(f64::total_cmp);
    assert_eq!(ledger_totals, vec![1.0, 2.0, 3.0, 4.0, 5.0, 6.0]);
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn unsupported_crypto_refund_rolls_back_without_local_revocation() {
    let fixture = Fixture::new("cryptoref").await;
    let admin = fixture.user(ProductId::LiveMorph, "crypto-admin", 0.0, 0.0).await;
    let target = fixture.user(ProductId::LiveMorph, "crypto-target", 100.0, 20.0).await;
    let mut order = order("crypto-refund", &target.id, ProductId::LiveMorph, None);
    order.provider = "nowpayments".into();
    fixture.orders(ProductId::LiveMorph).insert_one(&order).await.unwrap();
    let token = fixture.token(&admin, ProductId::LiveMorph);
    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth { config: cfg, db: fixture.db.clone() })
            .service(web::scope("/api/v1").configure(routes::payments::configure)),
    )
    .await;
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/payments/orders/refund")
            .insert_header(("X-Frontend-Id", "livemorph"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({ "order_id": order.id, "admin_secret": fixture.cfg.admin_secret }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::CONFLICT);
    assert_eq!(
        fixture
            .orders(ProductId::LiveMorph)
            .find_one(doc! { "_id": "crypto-refund" })
            .await
            .unwrap()
            .unwrap()
            .status,
        "provisioned"
    );
    assert_eq!(
        fixture
            .users(ProductId::LiveMorph)
            .find_one(doc! { "_id": &target.id })
            .await
            .unwrap()
            .unwrap()
            .total_credits(),
        120.0
    );
    fixture.cleanup().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "requires disposable MongoDB"]
async fn cross_account_same_key_race_restores_the_losers_previous_license() {
    let fixture = Fixture::new("crosskeyrace").await;
    let user_a = fixture
        .user(ProductId::Secondary, "same-key-user-a", 0.0, 0.0)
        .await;
    let user_b = fixture
        .user(ProductId::Secondary, "same-key-user-b", 40.0, 0.0)
        .await;

    let mut previous_a = AccessKey::new("starter", 0.0);
    previous_a.user_id = user_a.id.clone();
    let mut previous_b = AccessKey::new("creator", 0.0);
    previous_b.user_id = user_b.id.clone();
    for (user, previous) in [(&user_a, &previous_a), (&user_b, &previous_b)] {
        fixture
            .db
            .access_keys_secondary()
            .insert_one(previous)
            .await
            .expect("insert prior account license");
        fixture
            .db
            .db_secondary
            .collection::<Document>("users")
            .update_one(
                doc! { "_id": &user.id },
                doc! { "$set": {
                    "plan": &previous.plan,
                    "access_key_hash": &previous.key_hash,
                } },
            )
            .await
            .expect("bind user to prior license");
    }

    let replacement = AccessKey::new("pro", 75.0);
    let replacement_id = replacement.id.clone();
    let replacement_plaintext = replacement.key.clone();
    fixture
        .db
        .access_keys_secondary()
        .insert_one(&replacement)
        .await
        .expect("insert unbound shared replacement key");

    // Force the reported execution: BOTH accounts retire their current key
    // before either is released to claim the same unbound replacement.
    let barrier = Arc::new(std::sync::Barrier::new(2));
    let hook_barrier = barrier.clone();
    let hook_key_id = replacement_id.clone();
    set_key_replacement_interleave_hook(Some(Arc::new(move |key_id, _user_id| {
        if key_id == hook_key_id {
            hook_barrier.wait();
        }
    })));

    let cfg = Arc::new(fixture.cfg.clone());
    let db = fixture.db.clone();
    let server = HttpServer::new(move || {
        App::new()
            .app_data(web::Data::new(db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg.clone(),
                db: db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::keys::configure))
    })
    .bind(("127.0.0.1", 0))
    .expect("bind concurrent key regression server")
    .workers(2);
    let address = server.addrs()[0];
    let server = server.run();
    let server_handle = server.handle();
    let server_task = tokio::spawn(server);

    let token_a = fixture.token(&user_a, ProductId::Secondary);
    let token_b = fixture.token(&user_b, ProductId::Secondary);
    let url = format!("http://{address}/api/v1/keys/validate");
    let client = reqwest::Client::new();
    let request = |token: String, device: &'static str| {
        let client = client.clone();
        let url = url.clone();
        let plaintext = replacement_plaintext.clone();
        async move {
            client
                .post(url)
                .header("X-Frontend-Id", "secondary")
                .bearer_auth(token)
                .json(&json!({ "key": plaintext, "device_id": device }))
                .send()
                .await
                .expect("concurrent validate response")
                .status()
                .as_u16()
        }
    };
    let (status_a, status_b) = tokio::join!(
        request(token_a, "same-key-device-a"),
        request(token_b, "same-key-device-b")
    );
    set_key_replacement_interleave_hook(None);
    server_handle.stop(true).await;
    server_task
        .await
        .expect("join regression HTTP server")
        .expect("regression HTTP server shuts down cleanly");
    let mut statuses = [status_a, status_b];
    statuses.sort_unstable();
    assert_eq!(statuses, [200, 409], "one winner and one ownership conflict");

    let replacement_after = fixture
        .db
        .access_keys_secondary()
        .find_one(doc! { "_id": &replacement_id })
        .await
        .unwrap()
        .expect("replacement remains persisted");
    assert!(replacement_after.active);
    assert_eq!(replacement_after.credits_granted, 0.0);
    assert_eq!(replacement_after.credits_consumed, 75.0);
    let winner_is_a = replacement_after.user_id == user_a.id;
    assert!(winner_is_a || replacement_after.user_id == user_b.id);
    let (winner, loser, previous_winner_id, previous_loser_id, loser_status) =
        if winner_is_a {
            (&user_a, &user_b, &previous_a.id, &previous_b.id, status_b)
        } else {
            (&user_b, &user_a, &previous_b.id, &previous_a.id, status_a)
        };
    assert_eq!(loser_status, 409);
    assert_eq!(replacement_after.user_id, winner.id);

    let previous_winner = fixture
        .db
        .access_keys_secondary()
        .find_one(doc! { "_id": previous_winner_id })
        .await
        .unwrap()
        .unwrap();
    assert!(!previous_winner.active, "winner's old license stays retired");
    let previous_loser = fixture
        .db
        .db_secondary
        .collection::<Document>("access_keys")
        .find_one(doc! { "_id": previous_loser_id })
        .await
        .unwrap()
        .expect("losing account must recover its previous license");
    assert!(previous_loser.get_bool("active").unwrap());
    assert!(!previous_loser.contains_key("deactivated_reason"));
    assert!(!previous_loser.contains_key("replaced_by_key_id"));
    assert_eq!(previous_loser.get_str("user_id").unwrap(), loser.id);

    for user in [&user_a, &user_b] {
        assert_eq!(
            fixture
                .db
                .access_keys_secondary()
                .count_documents(doc! { "user_id": &user.id, "active": true })
                .await
                .unwrap(),
            1,
            "each account retains exactly one active license"
        );
    }
    let winner_after = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &winner.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(winner_after.total_credits(), winner.total_credits() + 75.0);
    assert_eq!(winner_after.plan.as_deref(), Some("pro"));
    assert_eq!(winner_after.access_key_hash.as_deref(), Some(replacement_after.key_hash.as_str()));
    let loser_after = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &loser.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(loser_after.total_credits(), loser.total_credits());
    assert_eq!(loser_after.plan.as_deref(), previous_loser.get_str("plan").ok());
    assert_eq!(loser_after.access_key_hash.as_deref(), previous_loser.get_str("key_hash").ok());
    assert_eq!(
        fixture
            .db
            .ledger_secondary()
            .count_documents(doc! { "user_id": &loser.id, "kind": "access_key", "ref_id": &replacement_id })
            .await
            .unwrap(),
        0,
        "loser receives neither replacement credits nor a ledger row"
    );
    fixture.cleanup().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "requires disposable MongoDB"]
async fn stale_prior_read_cannot_retire_a_newer_same_account_replacement() {
    let fixture = Fixture::new("stalepriorrace").await;
    let account = fixture
        .user(ProductId::Secondary, "stale-read-account", 10.0, 0.0)
        .await;
    let external = fixture
        .user(ProductId::Secondary, "stale-read-external", 0.0, 0.0)
        .await;

    let mut prior = AccessKey::new("starter", 0.0);
    prior.user_id = account.id.clone();
    fixture
        .db
        .access_keys_secondary()
        .insert_one(&prior)
        .await
        .expect("insert prior P");
    fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .update_one(
            doc! { "_id": &account.id },
            doc! { "$set": { "plan": "starter", "access_key_hash": &prior.key_hash } },
        )
        .await
        .unwrap();

    let newer = AccessKey::new("creator", 50.0);
    let shared = AccessKey::new("pro", 75.0);
    for key in [&newer, &shared] {
        fixture
            .db
            .access_keys_secondary()
            .insert_one(key)
            .await
            .expect("insert unbound replacement");
    }
    let newer_id = newer.id.clone();
    let newer_plaintext = newer.key.clone();
    let shared_id = shared.id.clone();
    let shared_plaintext = shared.key.clone();

    // Pause R after it reads P but before its retirement write. Q then replaces
    // P, and S wins the same key R intended to claim. The old broad update
    // retires Q at this point and cannot restore either P or Q when R loses.
    let (read_tx, read_rx) = std::sync::mpsc::channel::<()>();
    let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();
    let release_rx = Arc::new(std::sync::Mutex::new(release_rx));
    let hook_shared_id = shared_id.clone();
    let hook_account_id = account.id.clone();
    set_key_replacement_read_interleave_hook(Some(Arc::new(move |key_id, user_id| {
        if key_id == hook_shared_id && user_id == hook_account_id {
            read_tx.send(()).expect("report R prior-read barrier");
            release_rx
                .lock()
                .unwrap()
                .recv_timeout(std::time::Duration::from_secs(30))
                .expect("release R prior-read barrier");
        }
    })));

    let cfg = Arc::new(fixture.cfg.clone());
    let db = fixture.db.clone();
    let server = HttpServer::new(move || {
        App::new()
            .app_data(web::Data::new(db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg.clone(),
                db: db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::keys::configure))
    })
    .bind(("127.0.0.1", 0))
    .expect("bind stale-prior regression server")
    .workers(2);
    let address = server.addrs()[0];
    let server = server.run();
    let server_handle = server.handle();
    let server_task = tokio::spawn(server);

    let url = format!("http://{address}/api/v1/keys/validate");
    let client = reqwest::Client::new();
    let request = |token: String, plaintext: String, device: &'static str| {
        let client = client.clone();
        let url = url.clone();
        async move {
            client
                .post(url)
                .header("X-Frontend-Id", "secondary")
                .bearer_auth(token)
                .json(&json!({ "key": plaintext, "device_id": device }))
                .send()
                .await
                .expect("stale-prior validate response")
                .status()
                .as_u16()
        }
    };
    let account_token = fixture.token(&account, ProductId::Secondary);
    let external_token = fixture.token(&external, ProductId::Secondary);
    let r_task = tokio::spawn(request(
        account_token.clone(),
        shared_plaintext.clone(),
        "stale-r-device",
    ));
    read_rx
        .recv_timeout(std::time::Duration::from_secs(30))
        .expect("R reached the prior-read barrier");

    let q_status = request(account_token, newer_plaintext, "newer-q-device").await;
    assert_eq!(q_status, 200, "Q activates the newer same-account key");
    let s_status = request(external_token, shared_plaintext, "external-s-device").await;
    assert_eq!(s_status, 200, "S wins R's intended replacement key");
    release_tx.send(()).expect("release R after Q and S complete");
    let r_status = r_task.await.expect("join R request");
    assert_eq!(r_status, 409, "R loses without damaging Q or P");

    set_key_replacement_read_interleave_hook(None);
    server_handle.stop(true).await;
    server_task
        .await
        .expect("join stale-prior HTTP server")
        .expect("stale-prior HTTP server shuts down cleanly");

    let newer_after = fixture
        .db
        .access_keys_secondary()
        .find_one(doc! { "_id": &newer_id })
        .await
        .unwrap()
        .expect("Q remains persisted");
    assert!(newer_after.active, "R must not retire newer Q");
    assert_eq!(newer_after.user_id, account.id);
    assert_eq!(newer_after.credits_granted, 0.0);
    let prior_after = fixture
        .db
        .db_secondary
        .collection::<Document>("access_keys")
        .find_one(doc! { "_id": &prior.id })
        .await
        .unwrap()
        .expect("P remains persisted");
    assert!(!prior_after.get_bool("active").unwrap());
    assert_eq!(prior_after.get_str("deactivated_reason").unwrap(), "replaced_by_key");
    assert_eq!(prior_after.get_str("replaced_by_key_id").unwrap(), newer_id);
    let shared_after = fixture
        .db
        .access_keys_secondary()
        .find_one(doc! { "_id": &shared_id })
        .await
        .unwrap()
        .expect("S's won key remains persisted");
    assert!(shared_after.active);
    assert_eq!(shared_after.user_id, external.id);
    assert_eq!(shared_after.credits_granted, 0.0);
    assert_eq!(shared_after.credits_consumed, 75.0);

    assert_eq!(
        fixture
            .db
            .access_keys_secondary()
            .count_documents(doc! { "user_id": &account.id, "active": true })
            .await
            .unwrap(),
        1
    );
    assert_eq!(
        fixture
            .db
            .access_keys_secondary()
            .count_documents(doc! { "user_id": &account.id, "active": true, "_id": &newer_id })
            .await
            .unwrap(),
        1
    );
    let account_after = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &account.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(account_after.total_credits(), 60.0, "Q grants once; R grants nothing");
    assert_eq!(account_after.plan.as_deref(), Some("creator"));
    assert_eq!(account_after.access_key_hash.as_deref(), Some(newer_after.key_hash.as_str()));
    let external_after = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &external.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(external_after.total_credits(), 75.0);
    assert_eq!(external_after.plan.as_deref(), Some("pro"));
    assert_eq!(external_after.access_key_hash.as_deref(), Some(shared_after.key_hash.as_str()));
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires disposable MongoDB"]
async fn partial_legacy_order_metadata_cannot_downgrade_a_newer_plan() {
    let fixture = Fixture::new("partiallegacy").await;
    let user = fixture
        .user(ProductId::Secondary, "partial-legacy-user", 0.0, 0.0)
        .await;
    fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .update_one(
            doc! { "_id": &user.id },
            doc! { "$set": {
                "plan": "pro",
                "access_key_hash": "newer-pro-hash",
                "license_order_id": "newer-pro-order",
                "license_order_sort": "00000000000000000200:pro",
            } },
        )
        .await
        .unwrap();

    let mut legacy = AccessKey::new("starter", 0.0);
    legacy.user_id = user.id.clone();
    fixture
        .db
        .access_keys_secondary()
        .insert_one(&legacy)
        .await
        .unwrap();
    fixture
        .db
        .db_secondary
        .collection::<Document>("access_keys")
        .update_one(
            doc! { "_id": &legacy.id },
            doc! { "$set": { "license_order_id": "legacy-starter-order" } },
        )
        .await
        .unwrap();

    let applied = billing::synchronize_user_to_license(&fixture.db, &user.id, &legacy.id)
        .await
        .expect("partial legacy reconciliation remains guarded");
    assert!(!applied, "order-backed starter must not replace newer pro");
    let raw_user = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(raw_user.get_str("plan").unwrap(), "pro");
    assert_eq!(raw_user.get_str("access_key_hash").unwrap(), "newer-pro-hash");
    assert_eq!(raw_user.get_str("license_order_id").unwrap(), "newer-pro-order");
    assert_eq!(
        raw_user.get_str("license_order_sort").unwrap(),
        "00000000000000000200:pro"
    );

    // A genuinely unordered explicit key still uses the deliberate replacement
    // semantics, but only when BOTH order fields are absent.
    fixture
        .db
        .access_keys_secondary()
        .update_one(doc! { "_id": &legacy.id }, doc! { "$set": { "active": false } })
        .await
        .unwrap();
    let mut explicit = AccessKey::new("starter", 0.0);
    explicit.user_id = user.id.clone();
    fixture
        .db
        .access_keys_secondary()
        .insert_one(&explicit)
        .await
        .unwrap();
    assert!(billing::synchronize_user_to_license(&fixture.db, &user.id, &explicit.id)
        .await
        .unwrap());
    let raw_user = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(raw_user.get_str("plan").unwrap(), "starter");
    assert_eq!(raw_user.get_str("access_key_hash").unwrap(), explicit.key_hash);
    assert!(!raw_user.contains_key("license_order_id"));
    assert!(!raw_user.contains_key("license_order_sort"));
    fixture.cleanup().await;
}
