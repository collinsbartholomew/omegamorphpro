//! Execution regressions for the six independent-review commerce findings.
//!
//! Mongo-backed tests are opt-in:
//! `LIVEMORPH_TEST_MONGODB_URI=... cargo test --test commerce_followup_remediations -- --ignored --test-threads=1`

use std::sync::Arc;

use actix_web::{http::StatusCode, test as actix_test, web, App};
use chrono::Utc;
use livemorph_backend::auth::{issue_pair_for, middleware::JwtAuth};
use livemorph_backend::config::Config;
use livemorph_backend::db::Db;
use livemorph_backend::models::{AccessKey, PaymentOrder, User};
use livemorph_backend::product::ProductId;
use livemorph_backend::routes;
use livemorph_backend::services::billing::{
    activation_plaintext_for_order, order_operation_key, reverse_wallet_for_refund_in,
    settle_and_provision_in, set_license_interleave_hook, synchronize_user_to_license,
    LicenseInterleaveStage,
};
use livemorph_backend::services::orders::set_plan_order_provider_init_hook;
use livemorph_backend::services::paystack::verify_webhook_signature;
use mongodb::bson::{doc, Document};
use serde_json::{json, Value};
use uuid::Uuid;

#[derive(Clone)]
struct Fixture {
    db: Db,
    cfg: Config,
}

impl Fixture {
    async fn new(label: &str) -> Self {
        let uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI")
            .expect("set LIVEMORPH_TEST_MONGODB_URI to disposable MongoDB");
        let suffix = Uuid::new_v4().simple().to_string();
        let mut cfg: Config = serde_json::from_value(json!({
            "mongodb_uri": uri,
            "jwt_secret": "commerce-followup-test-secret-not-for-production",
            "decart_api_key": "not-used",
            "rust_env": "test",
            "admin_secret": "followup-admin-secret-0123456789",
            "paystack_webhook_secret": "followup-webhook-secret-not-for-production"
        }))
        .expect("test config deserializes");
        cfg.mongodb_db = format!("cfu_{label}_{suffix}");
        cfg.mongodb_db_secondary = format!("cfus_{label}_{suffix}");
        cfg.seed_starter_catalog = false;
        cfg.allow_manual_payments = true;
        cfg.allow_credits_adjust = false;
        let db = Db::connect(&cfg).await.expect("connect isolated DBs");
        Self { db, cfg }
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
            format!("{id}-{}@followup.test", Uuid::new_v4().simple()),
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

    fn raw_users(&self, product: ProductId) -> mongodb::Collection<Document> {
        match product {
            ProductId::LiveMorph => self.db.db.collection("users"),
            ProductId::Secondary => self.db.db_secondary.collection("users"),
        }
    }

    fn typed_orders(&self, product: ProductId) -> mongodb::Collection<PaymentOrder> {
        match product {
            ProductId::LiveMorph => self.db.db.collection("payment_orders"),
            ProductId::Secondary => self.db.payment_orders_secondary_typed(),
        }
    }

    fn raw_orders(&self, product: ProductId) -> mongodb::Collection<Document> {
        match product {
            ProductId::LiveMorph => self.db.db.collection("payment_orders"),
            ProductId::Secondary => self.payment_orders_secondary_raw(),
        }
    }

    fn payment_orders_secondary_raw(&self) -> mongodb::Collection<Document> {
        self.db.payment_orders_secondary()
    }

    fn raw_access_keys(&self) -> mongodb::Collection<Document> {
        self.db.db_secondary.collection("access_keys")
    }

    async fn insert_order(&self, order: &PaymentOrder) {
        let product = ProductId::parse(&order.product).unwrap_or(ProductId::LiveMorph);
        if product == ProductId::LiveMorph {
            self.typed_orders(ProductId::LiveMorph)
                .insert_one(order)
                .await
                .expect("insert primary order");
        } else {
            self.typed_orders(ProductId::Secondary)
                .insert_one(order)
                .await
                .expect("insert secondary order");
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

    async fn set_user(&self, product: ProductId, user_id: &str, set: Document) {
        self.raw_users(product)
            .update_one(doc! { "_id": user_id }, doc! { "$set": set })
            .await
            .expect("set user test state");
    }
}

fn order(
    id: &str,
    user_id: &str,
    product: ProductId,
    kind: Option<&str>,
    status: &str,
    provider: &str,
) -> PaymentOrder {
    let now = bson::DateTime::from_chrono(Utc::now());
    PaymentOrder {
        id: id.into(),
        user_id: user_id.into(),
        product: product.as_str().into(),
        package_key: "creator".into(),
        credits: 100.0,
        amount_usd: 10.0,
        amount_subunit: 1_000,
        currency: "USD".into(),
        provider: provider.into(),
        status: status.into(),
        provider_ref: Some(format!("ref-{id}")),
        provider_access_code: None,
        authorization_url: None,
        pay_address: None,
        pay_amount: None,
        pay_currency: None,
        network: None,
        crypto_status: None,
        kind: kind.map(str::to_string),
        plan: kind.map(|_| "creator".to_string()),
        source_plan: None,
        access_key_hash: None,
        access_key_plain: None,
        device_id: None,
        created_at: now,
        paid_at: Some(now),
        claimed_at: None,
        provisioned_at: Some(now),
        credit_applied: None,
        dev_mode: Some(true),
    }
}

fn fillers(count: usize, prefix: &str) -> Vec<String> {
    (0..count).map(|index| format!("{prefix}-{index}")).collect()
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn refund_required_orders_recover_without_credits_or_entitlements() {
    let fixture = Fixture::new("refundrequired").await;
    let target = fixture
        .user(ProductId::Secondary, "refund-required-target", 123.0, 45.0)
        .await;
    let admin = fixture
        .user(ProductId::Secondary, "refund-required-admin", 0.0, 0.0)
        .await;
    let mut duplicate = order(
        "duplicate-starter",
        &target.id,
        ProductId::Secondary,
        Some("starter_pack"),
        "refund_required",
        "manual",
    );
    fixture.insert_order(&duplicate).await;
    fixture
        .raw_orders(ProductId::Secondary)
        .update_one(
            doc! { "_id": &duplicate.id },
            doc! { "$set": {
                "refund_revoke_credits": false,
                "revenue_usd": 10.0,
                "decart_budget_usd": 6.0,
            } },
        )
        .await
        .expect("mark no-credit refund");

    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::payments::configure)),
    )
    .await;
    let token = fixture.token(&admin, ProductId::Secondary);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/payments/orders/refund")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({
                "order_id": duplicate.id,
                "reason": "duplicate starter",
                "admin_secret": fixture.cfg.admin_secret,
            }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["status"].as_str(), Some("refunded"));
    assert_eq!(body["revoked_credits"].as_f64(), Some(0.0));

    let user = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &target.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!((user.credit_balance, user.bonus_balance), (123.0, 45.0));
    assert_eq!(
        fixture
            .db
            .ledger_secondary()
            .count_documents(doc! { "user_id": &target.id, "kind": "refund" })
            .await
            .unwrap(),
        0
    );
    let persisted = fixture
        .raw_orders(ProductId::Secondary)
        .find_one(doc! { "_id": &duplicate.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(persisted.get_str("status").unwrap(), "refunded");
    assert_eq!(persisted.get_bool("credit_applied").unwrap(), false);
    assert_eq!(persisted.get_bool("entitlement_revoked").unwrap(), false);

    let mut stale = order(
        "stale-upgrade",
        &target.id,
        ProductId::Secondary,
        Some("upgrade"),
        "refund_pending",
        "manual",
    );
    fixture.insert_order(&stale).await;
    fixture
        .raw_orders(ProductId::Secondary)
        .update_one(
            doc! { "_id": &stale.id },
            doc! { "$set": {
                "refund_revoke_credits": false,
                "provider_refund_status": "confirmed",
                "revenue_usd": 10.0,
                "decart_budget_usd": 6.0,
            } },
        )
        .await
        .expect("mark stale no-credit refund");
    let mut required = order(
        "sweeper-required",
        &target.id,
        ProductId::Secondary,
        Some("starter_pack"),
        "refund_required",
        "manual",
    );
    fixture.insert_order(&required).await;
    fixture
        .raw_orders(ProductId::Secondary)
        .update_one(
            doc! { "_id": &required.id },
            doc! { "$set": { "refund_revoke_credits": false, "revenue_usd": 10.0, "decart_budget_usd": 6.0 } },
        )
        .await
        .expect("mark required no-credit refund");
    let swept = livemorph_backend::routes::payments::sweep_pending_orders(
        &fixture.db,
        &Arc::new(fixture.cfg.clone()),
    )
    .await
    .expect("sweep credit-free refunds");
    assert!(swept >= 2, "expected at least two credit-free completions");
    let target_after = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &target.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        (target_after.credit_balance, target_after.bonus_balance),
        (123.0, 45.0)
    );
    for order_id in ["stale-upgrade", "sweeper-required"] {
        let raw = fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": order_id })
            .await
            .unwrap()
            .unwrap();
        assert_eq!(raw.get_str("status").unwrap(), "refunded");
        assert_eq!(raw.get_f64("revoked_credits").unwrap(), 0.0);
    }
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn production_recovery_self_heals_entitlements_and_recovers_activation_secret() {
    let mut fixture = Fixture::new("recovery").await;
    fixture.cfg.rust_env = "production".into();
    fixture.cfg.allow_manual_payments = false;
    fixture.cfg.allow_credits_adjust = false;
    let verify_user = fixture
        .user(ProductId::Secondary, "verify-recover", 0.0, 0.0)
        .await;
    let webhook_user = fixture
        .user(ProductId::Secondary, "webhook-recover", 0.0, 0.0)
        .await;
    let sweeper_user = fixture
        .user(ProductId::Secondary, "sweeper-recover", 0.0, 0.0)
        .await;
    let verify_order = order(
        "verify-crash",
        &verify_user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "paystack",
    );
    let webhook_order = order(
        "webhook-crash",
        &webhook_user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "paystack",
    );
    let sweeper_order = order(
        "sweeper-crash",
        &sweeper_user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "paystack",
    );
    for order in [&verify_order, &webhook_order, &sweeper_order] {
        fixture.insert_order(order).await;
        fixture
            .raw_orders(ProductId::Secondary)
            .update_one(
                doc! { "_id": &order.id },
                doc! { "$set": { "revenue_usd": 10.0, "decart_budget_usd": 6.0 } },
            )
            .await
            .expect("persist snapshot");
    }
    // Simulate another worker minting the deterministic key before it crashed
    // before the user write. The plaintext must not be present in Mongo.
    let webhook_secret =
        activation_plaintext_for_order(&fixture.cfg, &webhook_order).expect("derive secret");
    let mut worker_key = AccessKey::new("creator", 0.0);
    worker_key.key = webhook_secret.clone();
    worker_key.key_hash = livemorph_backend::routes::auth::hash_token(&webhook_secret);
    worker_key.user_id = webhook_user.id.clone();
    let mut worker_document = mongodb::bson::to_document(&worker_key).unwrap();
    worker_document.insert("license_order_id", &webhook_order.id);
    worker_document.insert(
        "license_order_sort",
        livemorph_backend::services::billing::entitlement_sort_key(&webhook_order),
    );
    worker_document.insert("activation_order_id", &webhook_order.id);
    worker_document.insert("secret_version", "order-derived-v1");
    fixture
        .raw_access_keys()
        .insert_one(&worker_document)
        .await
        .expect("insert crashed worker key");

    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(
                web::scope("/api/v1")
                    .configure(routes::payments::configure)
                    .configure(routes::payments::configure_webhooks)
                    .configure(routes::keys::configure),
            ),
    )
    .await;

    let verify_token = fixture.token(&verify_user, ProductId::Secondary);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/payments/orders/verify")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {verify_token}")))
            .set_json(json!({ "order_id": verify_order.id }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["access_key"].as_str().map(str::len).unwrap_or(0) > 0, true);

    let persisted_reference = fixture
        .raw_orders(ProductId::Secondary)
        .find_one(doc! { "provider_ref": format!("ref-{}", webhook_order.id) })
        .await
        .unwrap();
    assert!(persisted_reference.is_some(), "webhook fixture lost provider_ref");
    let body = json!({
        "event": "charge.success",
        "data": { "reference": format!("ref-{}", webhook_order.id) }
    });
    let raw = serde_json::to_vec(&body).unwrap();
    let signature = {
        use hmac::{Hmac, KeyInit, Mac};
        use sha2::Sha512;
        let mut mac =
            <Hmac<Sha512> as KeyInit>::new_from_slice(fixture.cfg.paystack_webhook_secret.as_deref().unwrap().as_bytes())
                .unwrap();
        mac.update(&raw);
        hex::encode(mac.finalize().into_bytes())
    };
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/payments/webhook/paystack")
            .insert_header(("x-paystack-signature", signature.as_str()))
            .set_payload(raw)
            .to_request(),
    )
    .await;
    let status = response.status();
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(status, StatusCode::OK, "webhook recovery failed: {body}");
    assert_eq!(body["recovered"].as_bool(), Some(true));

    let swept = livemorph_backend::routes::payments::sweep_pending_orders(
        &fixture.db,
        &Arc::new(fixture.cfg.clone()),
    )
    .await
    .expect("sweep activation crash");
    assert!(swept >= 1);

    for user_id in [&verify_user.id, &webhook_user.id, &sweeper_user.id] {
        let raw_user = fixture
            .raw_users(ProductId::Secondary)
            .find_one(doc! { "_id": user_id })
            .await
            .unwrap()
            .unwrap();
        assert_eq!(raw_user.get_str("plan").unwrap(), "creator");
        assert!(raw_user.get_str("access_key_hash").unwrap().len() > 0);
    }
    for order in [&verify_order, &webhook_order, &sweeper_order] {
        let raw_order = fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": &order.id })
            .await
            .unwrap()
            .unwrap();
        assert_eq!(raw_order.get_bool("entitlement_applied").unwrap(), true);
    }
    for user_id in [&verify_user.id, &webhook_user.id, &sweeper_user.id] {
        let key = fixture
            .raw_access_keys()
            .find_one(doc! { "user_id": user_id, "active": true })
            .await
            .unwrap()
            .unwrap();
        assert!(!key.contains_key("key"), "activation plaintext leaked to Mongo");
    }

    // Every production fast path can now deliver only to its authenticated owner.
    for (user, expected, order) in [
        (&verify_user, None, &verify_order),
        (&webhook_user, Some(webhook_secret.clone()), &webhook_order),
        (&sweeper_user, None, &sweeper_order),
    ] {
        let expected = expected.unwrap_or_else(|| {
            activation_plaintext_for_order(&fixture.cfg, order).expect("derive recovered secret")
        });
        let token = fixture.token(user, ProductId::Secondary);
        let response = actix_test::call_service(
            &app,
            actix_test::TestRequest::post()
                .uri("/api/v1/keys/lookup")
                .insert_header(("X-Frontend-Id", "secondary"))
                .insert_header(("Authorization", format!("Bearer {token}")))
                .set_json(json!({}))
                .to_request(),
        )
        .await;
        assert_eq!(response.status(), StatusCode::OK);
        let body: Value = actix_test::read_body_json(response).await;
        assert_eq!(body["found"].as_bool(), Some(true));
        assert_eq!(body["key"].as_str(), Some(expected.as_str()));
        assert_eq!(body["access_key"].as_str(), Some(expected.as_str()));
    }
    assert!(verify_webhook_signature(
        fixture.cfg.paystack_webhook_secret.as_deref().unwrap(),
        &serde_json::to_vec(&body).unwrap(),
        "invalid"
    )
    .eq(&false));
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn concurrent_activation_and_validation_cannot_diverge_or_downgrade() {
    let fixture = Fixture::new("activationrace").await;
    let mut user = fixture
        .user(ProductId::Secondary, "activation-race-user", 0.0, 0.0)
        .await;
    user.plan = Some("starter".into());
    fixture
        .set_user(
            ProductId::Secondary,
            &user.id,
            doc! { "plan": "starter", "license_order_sort": "00000000000000000000:old" },
        )
        .await;
    let mut older = order(
        "activation-older",
        &user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "manual",
    );
    let newer = order(
        "activation-newer",
        &user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "manual",
    );
    let mut newer = newer;
    newer.paid_at = Some(bson::DateTime::from_chrono(
        Utc::now() + chrono::Duration::seconds(1),
    ));
    newer.plan = Some("pro".into());
    newer.package_key = "pro".into();
    fixture.insert_order(&older).await;
    fixture.insert_order(&newer).await;
    assert_eq!(older.kind.as_deref(), Some("activation"));
    let older_sort = livemorph_backend::services::billing::entitlement_sort_key(&older);
    assert!("00000000000000000000:old" <= older_sort.as_str(), "unexpected entitlement sort key: {older_sort}");
    assert!(livemorph_backend::services::billing::plan_rank(&older.package_key)
        >= livemorph_backend::services::billing::plan_rank("starter"));
    assert!(livemorph_backend::services::billing::plan_change_allowed(
        Some("starter"),
        Some("00000000000000000000:old"),
        &older.package_key,
        &older_sort,
    ));
    assert!(livemorph_backend::services::billing::plan_change_allowed(
        Some("starter"),
        Some("00000000000000000000:old"),
        &newer.package_key,
        &livemorph_backend::services::billing::entitlement_sort_key(&newer),
    ));
    let (older_result, newer_result) = tokio::join!(
        settle_and_provision_in(&fixture.db, &fixture.cfg, &mut older, ProductId::Secondary),
        settle_and_provision_in(&fixture.db, &fixture.cfg, &mut newer, ProductId::Secondary),
    );
    assert!(older_result.is_ok() && newer_result.is_ok());
    let any_key = fixture
        .raw_access_keys()
        .find_one(doc! { "user_id": &user.id })
        .await
        .unwrap();
    assert!(any_key.is_some(), "activation did not persist any license key");
    let raw_key = fixture
        .raw_access_keys()
        .find_one(doc! { "user_id": &user.id, "active": true })
        .await
        .unwrap()
        .expect("activation left no active license key");
    let raw_user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(raw_key.get_str("plan").unwrap(), "pro");
    assert_eq!(raw_user.get_str("plan").unwrap(), "pro");
    assert_eq!(raw_key.get_str("license_order_id").unwrap(), "activation-newer");
    assert_eq!(raw_user.get_str("license_order_id").unwrap(), "activation-newer");

    let plaintext = activation_plaintext_for_order(&fixture.cfg, &newer).unwrap();
    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::keys::configure)),
    )
    .await;
    let token = fixture.token(&user, ProductId::Secondary);
    let validate = || {
        actix_test::TestRequest::post()
            .uri("/api/v1/keys/validate")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({ "key": plaintext, "device_id": "race-device" }))
            .to_request()
    };

    // Deterministic interleave A: current key is pro but user is stale creator.
    fixture
        .set_user(
            ProductId::Secondary,
            &user.id,
            doc! { "plan": "creator" },
        )
        .await;
    let response = actix_test::call_service(&app, validate()).await;
    assert_eq!(response.status(), StatusCode::OK);
    let reconciled = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(reconciled.get_str("plan").unwrap(), "pro");

    // Deterministic interleave B: a stale lower key must never overwrite the
    // newer/higher user entitlement.
    fixture
        .raw_access_keys()
        .update_one(
            doc! { "user_id": &user.id, "active": true },
            doc! { "$set": {
                "plan": "creator",
                "license_order_id": "activation-older",
                "license_order_sort": "00000000000000000000:older",
            } },
        )
        .await
        .expect("simulate stale key");
    assert!(!synchronize_user_to_license(
        &fixture.db,
        &user.id,
        raw_key.get_str("_id").unwrap()
    )
    .await
    .unwrap());
    let reconciled = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(reconciled.get_str("plan").unwrap(), "pro");

    // Current/higher key reconciliation remains allowed.
    fixture
        .raw_access_keys()
        .update_one(
            doc! { "user_id": &user.id, "active": true },
            doc! { "$set": {
                "plan": "pro",
                "license_order_id": "activation-newer",
                "license_order_sort": livemorph_backend::services::billing::entitlement_sort_key(&newer),
            } },
        )
        .await
        .expect("restore current key");
    fixture
        .set_user(ProductId::Secondary, &user.id, doc! { "plan": "creator" })
        .await;
    let response = actix_test::call_service(&app, validate()).await;
    assert_eq!(response.status(), StatusCode::OK);
    let reconciled = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(reconciled.get_str("plan").unwrap(), "pro");
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn concurrent_plain_pack_tier_updates_are_atomic_and_do_not_downgrade() {
    let fixture = Fixture::new("packtier").await;
    let user = fixture
        .user(ProductId::Secondary, "pack-tier-user", 0.0, 0.0)
        .await;
    let mut basic = order("pack-basic", &user.id, ProductId::Secondary, None, "paid", "manual");
    basic.package_key = "basic".into();
    basic.credits = 10.0;
    let mut pro = order("pack-pro", &user.id, ProductId::Secondary, None, "paid", "manual");
    pro.package_key = "pro".into();
    pro.credits = 20.0;
    fixture.insert_order(&basic).await;
    fixture.insert_order(&pro).await;
    let (basic_result, pro_result) = tokio::join!(
        settle_and_provision_in(&fixture.db, &fixture.cfg, &mut basic, ProductId::Secondary),
        settle_and_provision_in(&fixture.db, &fixture.cfg, &mut pro, ProductId::Secondary),
    );
    assert!(basic_result.is_ok() && pro_result.is_ok());
    let user = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!((user.tier.as_str(), user.plan.as_deref()), ("pro", Some("pro")));

    // A delayed lower settlement against a current pro row cannot overwrite it.
    let mut delayed = order("pack-basic-delayed", &user.id, ProductId::Secondary, None, "paid", "manual");
    delayed.package_key = "basic".into();
    delayed.credits = 10.0;
    fixture.insert_order(&delayed).await;
    settle_and_provision_in(&fixture.db, &fixture.cfg, &mut delayed, ProductId::Secondary)
        .await
        .expect("lower pack still credits");
    let user = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!((user.tier.as_str(), user.plan.as_deref()), ("pro", Some("pro")));
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn ambiguous_legacy_wallet_markers_fail_closed_per_product() {
    let fixture = Fixture::new("legacymarker").await;
    let secondary_user = fixture
        .user(ProductId::Secondary, "legacy-secondary", 0.0, 0.0)
        .await;
    let primary_user = fixture
        .user(ProductId::LiveMorph, "legacy-primary", 0.0, 0.0)
        .await;
    let mut secondary = order(
        "legacy-shared",
        &secondary_user.id,
        ProductId::Secondary,
        None,
        "paid",
        "manual",
    );
    let mut primary = order(
        "legacy-shared",
        &primary_user.id,
        ProductId::LiveMorph,
        None,
        "provisioned",
        "manual",
    );
    fixture.insert_order(&secondary).await;
    fixture.insert_order(&primary).await;
    for product in [ProductId::Secondary, ProductId::LiveMorph] {
        fixture
            .raw_orders(product)
            .update_one(
                doc! { "_id": "legacy-shared" },
                doc! { "$set": { "revenue_usd": 100.0, "decart_budget_usd": 60.0 } },
            )
            .await
            .expect("persist legacy snapshot");
    }
    fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .insert_one(doc! {
            "_id": "platform",
            "revenue_usd": 100.0,
            "decart_budget_usd": 60.0,
            "funded_orders": ["legacy-shared"],
            "refunded_orders": ["legacy-shared"],
            "updated_at": Utc::now(),
        })
        .await
        .expect("seed ambiguous legacy wallet");

    let error = settle_and_provision_in(
        &fixture.db,
        &fixture.cfg,
        &mut secondary,
        ProductId::Secondary,
    )
    .await
    .expect_err("ambiguous bare marker must fail closed");
    assert!(error.to_string().contains("ambiguous"), "{error}");
    let user = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &secondary_user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(user.total_credits(), 0.0);
    let wallet = fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .find_one(doc! { "_id": "platform" })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(wallet.get_f64("revenue_usd").unwrap(), 100.0);
    assert_eq!(wallet.get_f64("decart_budget_usd").unwrap(), 60.0);

    secondary.status = "refunded".into();
    let error = reverse_wallet_for_refund_in(
        &fixture.db,
        &fixture.cfg,
        &secondary,
        ProductId::Secondary,
    )
    .await
    .expect_err("ambiguous refund marker must also fail closed");
    assert!(error.to_string().contains("ambiguous"), "{error}");
    let wallet = fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .find_one(doc! { "_id": "platform" })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(wallet.get_f64("revenue_usd").unwrap(), 100.0);
    assert_eq!(wallet.get_f64("decart_budget_usd").unwrap(), 60.0);

    // A product-scoped operation id remains safe and can fund the fresh row.
    secondary.id = "legacy-secondary-fresh".into();
    secondary.status = "paid".into();
    secondary.provider_ref = Some("ref-legacy-secondary-fresh".into());
    fixture.insert_order(&secondary).await;
    settle_and_provision_in(
        &fixture.db,
        &fixture.cfg,
        &mut secondary,
        ProductId::Secondary,
    )
    .await
    .expect("scoped marker cannot collide");
    let user = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &secondary_user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(user.total_credits(), 100.0);
    assert!(fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .find_one(doc! {
            "_id": "platform",
            "funded_orders": order_operation_key(ProductId::Secondary, "legacy-secondary-fresh"),
        })
        .await
        .unwrap()
        .is_some());
    fixture.cleanup().await;
}
#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn credit_key_and_burn_replays_survive_ten_thousand_marker_boundary() {
    let fixture = Fixture::new("markers10k").await;
    let key_user = fixture
        .user(ProductId::Secondary, "credit-key-user", 100.0, 0.0)
        .await;
    let hash_a = livemorph_backend::routes::auth::hash_token("CK-OLD-A-KEY");
    let hash_b = livemorph_backend::routes::auth::hash_token("CK-NEW-B-KEY");
    fixture
        .db
        .credit_keys_secondary()
        .insert_many(vec![
            doc! {
                "_id": Uuid::new_v4().to_string(),
                "key_hash": &hash_a,
                "credits": 25.0,
                "product": ProductId::Secondary.as_str(),
                "used": true,
                "user_id": &key_user.id,
                "created_at": Utc::now(),
            },
            doc! {
                "_id": Uuid::new_v4().to_string(),
                "key_hash": &hash_b,
                "credits": 10.0,
                "product": ProductId::Secondary.as_str(),
                "used": false,
                "created_at": Utc::now(),
            },
        ])
        .await
        .expect("insert credit keys");
    let mut markers = vec![hash_a.clone()];
    markers.extend(fillers(9_999, "credit-marker"));
    fixture
        .set_user(
            ProductId::Secondary,
            &key_user.id,
            doc! { "redeemed_credit_keys": markers },
        )
        .await;

    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::credits::configure)),
    )
    .await;
    let token = fixture.token(&key_user, ProductId::Secondary);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/credits/add")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({ "credit_key": "CK-NEW-B-KEY" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["total"].as_f64(), Some(110.0));
    let raw_user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &key_user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(raw_user.get_array("redeemed_credit_keys").unwrap().len(), 10_001);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/credits/add")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({ "credit_key": "CK-OLD-A-KEY" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::CONFLICT);
    let user_after = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &key_user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(user_after.total_credits(), 110.0);

    // A burn replay behind 10,000 prior markers must return its stored receipt,
    // not debit again. One new marker must not evict the old receipt.
    let burn_user = fixture
        .user(ProductId::Secondary, "burn-marker-user", 100.0, 0.0)
        .await;
    let burn_token = fixture.token(&burn_user, ProductId::Secondary);
    let original_hash = livemorph_backend::routes::credits::burn_request_hash(10.0, Some("generation"));
    let original = doc! {
        "ok": true,
        "credit_balance": 90.0,
        "bonus_balance": 0.0,
        "total": 90.0,
        "product": ProductId::Secondary.as_str(),
    };
    let old_receipt = doc! {
        "session_id": "burn-old",
        "request_hash": &original_hash,
        "response": original,
        "created_at": Utc::now(),
    };
    let old_receipts: Vec<Document> = std::iter::once(old_receipt)
        .chain(fillers(9_999, "receipt").into_iter().map(|session| {
            doc! {
                "session_id": session,
                "request_hash": "filler",
                "response": doc! { "ok": true, "total": 0.0 },
                "created_at": Utc::now(),
            }
        }))
        .collect();
    let old_sessions = std::iter::once("burn-old".to_string())
        .chain(fillers(9_999, "session"))
        .collect::<Vec<_>>();
    fixture
        .set_user(
            ProductId::Secondary,
            &burn_user.id,
            doc! { "burn_receipts": old_receipts, "burn_sessions": old_sessions },
        )
        .await;
    let starting = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &burn_user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(starting.total_credits(), 100.0);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/credits/burn")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {burn_token}")))
            .set_json(json!({ "amount": 1.0, "reason": "generation", "session_id": "burn-new" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(
        (body["credit_balance"].as_f64(), body["bonus_balance"].as_f64(), body["total"].as_f64()),
        (Some(99.0), Some(0.0), Some(99.0))
    );
    let raw_user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &burn_user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(raw_user.get_array("burn_receipts").unwrap().len(), 10_001);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/credits/burn")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {burn_token}")))
            .set_json(json!({ "amount": 10.0, "reason": "generation", "session_id": "burn-old" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["total"].as_f64(), Some(90.0));
    let user_after = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &burn_user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(user_after.total_credits(), 99.0);
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn identical_burn_sessions_have_per_user_audit_and_replay_repair() {
    let fixture = Fixture::new("sharedburnsession").await;
    let first = fixture
        .user(ProductId::Secondary, "shared-burn-user-a", 100.0, 0.0)
        .await;
    let second = fixture
        .user(ProductId::Secondary, "shared-burn-user-b", 100.0, 0.0)
        .await;
    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::credits::configure)),
    )
    .await;

    // Session IDs are only unique within an account. Both debits must commit
    // AND retain their own audit row when two accounts reuse the same value.
    for user in [&first, &second] {
        let token = fixture.token(user, ProductId::Secondary);
        let response = actix_test::call_service(
            &app,
            actix_test::TestRequest::post()
                .uri("/api/v1/credits/burn")
                .insert_header(("X-Frontend-Id", "secondary"))
                .insert_header(("Authorization", format!("Bearer {token}")))
                .set_json(json!({
                    "amount": 10.0,
                    "reason": "generation",
                    "session_id": "shared-burn-session",
                }))
                .to_request(),
        )
        .await;
        assert_eq!(response.status(), StatusCode::OK);
        let body: Value = actix_test::read_body_json(response).await;
        assert_eq!(body["total"].as_f64(), Some(90.0));
    }

    let first_audit = fixture
        .db
        .ledger_secondary()
        .find_one(doc! { "user_id": &first.id, "kind": "burn" })
        .await
        .unwrap()
        .expect("first account retains its burn audit row");
    let second_audit = fixture
        .db
        .ledger_secondary()
        .find_one(doc! { "user_id": &second.id, "kind": "burn" })
        .await
        .unwrap()
        .expect("second account must not lose its audit row to the first account's session");
    assert_eq!(first_audit.delta, -10.0);
    assert_eq!(second_audit.delta, -10.0);
    assert_eq!(first_audit.balance_after, 90.0);
    assert_eq!(second_audit.balance_after, 90.0);
    let first_ref = first_audit.ref_id.as_deref().unwrap();
    let second_ref = second_audit.ref_id.as_deref().unwrap();
    assert_ne!(first_ref, second_ref, "burn ledger refs are account-namespaced");
    assert!(first_ref.contains(&first.id));
    assert!(second_ref.contains(&second.id));
    assert!(first_ref.ends_with(":shared-burn-session"));
    assert!(second_ref.ends_with(":shared-burn-session"));

    // Exact replays return the original post-burn response without another
    // debit or another audit row.
    for user in [&first, &second] {
        let token = fixture.token(user, ProductId::Secondary);
        let response = actix_test::call_service(
            &app,
            actix_test::TestRequest::post()
                .uri("/api/v1/credits/burn")
                .insert_header(("X-Frontend-Id", "secondary"))
                .insert_header(("Authorization", format!("Bearer {token}")))
                .set_json(json!({
                    "amount": 10.0,
                    "reason": "generation",
                    "session_id": "shared-burn-session",
                }))
                .to_request(),
        )
        .await;
        assert_eq!(response.status(), StatusCode::OK);
        let body: Value = actix_test::read_body_json(response).await;
        assert_eq!(body["total"].as_f64(), Some(90.0));
        assert_eq!(
            fixture
                .db
                .ledger_secondary()
                .count_documents(doc! { "user_id": &user.id, "kind": "burn" })
                .await
                .unwrap(),
            1
        );
    }

    // A receipt also repairs a genuinely missing post-commit audit row. The
    // repair uses the receipt's original balance, never a second balance write.
    fixture
        .db
        .ledger_secondary()
        .delete_one(doc! { "_id": &second_audit.id })
        .await
        .unwrap();
    let second_token = fixture.token(&second, ProductId::Secondary);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/credits/burn")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {second_token}")))
            .set_json(json!({
                "amount": 10.0,
                "reason": "generation",
                "session_id": "shared-burn-session",
            }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["total"].as_f64(), Some(90.0));
    let repaired = fixture
        .db
        .ledger_secondary()
        .find_one(doc! { "user_id": &second.id, "kind": "burn" })
        .await
        .unwrap()
        .expect("exact replay repairs the missing audit row");
    assert_eq!(repaired.delta, -10.0);
    assert_eq!(repaired.balance_after, 90.0);
    assert_eq!(repaired.note.as_deref(), Some("generation"));
    assert_eq!(repaired.ref_id.as_deref(), Some(second_ref));
    let second_after = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &second.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(second_after.total_credits(), 90.0);
    assert_eq!(
        fixture
            .db
            .ledger_secondary()
            .count_documents(doc! { "kind": "burn" })
            .await
            .unwrap(),
        2
    );
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires disposable MongoDB"]
async fn legacy_same_order_activation_and_renewal_backfill_without_expiry_extension() {
    // Activation recovery: ownership fields already prove this exact order was
    // applied, but the legacy marker array is absent.
    let activation_fixture = Fixture::new("legacyactivationowner").await;
    let activation_user = activation_fixture
        .user(ProductId::Secondary, "legacy-activation-owner", 0.0, 0.0)
        .await;
    let mut activation = order(
        "legacy-activation-owner-order",
        &activation_user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "manual",
    );
    activation_fixture.insert_order(&activation).await;
    let activation_key_id = seed_active_license(
        &activation_fixture,
        &activation_user.id,
        "creator",
        &activation.id,
        "00000000000000000000:legacy-activation",
        30,
    )
    .await;
    let activation_secret = activation_plaintext_for_order(&activation_fixture.cfg, &activation).unwrap();
    let activation_hash = livemorph_backend::routes::auth::hash_token(&activation_secret);
    activation_fixture
        .raw_access_keys()
        .update_one(
            doc! { "_id": &activation_key_id },
            doc! { "$set": { "key_hash": &activation_hash } },
        )
        .await
        .unwrap();
    let activation_expiry = activation_fixture
        .raw_access_keys()
        .find_one(doc! { "_id": &activation_key_id })
        .await
        .unwrap()
        .unwrap()
        .get_datetime("expires_at")
        .unwrap()
        .to_chrono()
        .timestamp_millis();
    for _ in 0..2 {
        settle_and_provision_in(
            &activation_fixture.db,
            &activation_fixture.cfg,
            &mut activation,
            ProductId::Secondary,
        )
        .await
        .expect("same-order activation recovery succeeds");
    }
    let activation_key = activation_fixture
        .raw_access_keys()
        .find_one(doc! { "_id": &activation_key_id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        activation_key.get_datetime("expires_at").unwrap().to_chrono().timestamp_millis(),
        activation_expiry,
        "same-order activation recovery must not add another year"
    );
    assert_eq!(activation_key.get_str("key_hash").unwrap(), activation_hash);
    assert_eq!(activation_key.get_str("activation_order_id").unwrap(), activation.id);
    assert_eq!(
        activation_key
            .get_array("applied_entitlement_orders")
            .unwrap()
            .iter()
            .filter(|id| id.as_str() == Some(activation.id.as_str()))
            .count(),
        1,
        "recovery backfills the marker exactly once"
    );

    // Renewal recovery has the same partial-legacy shape and must also backfill
    // metadata without extending expiry again.
    let renewal_fixture = Fixture::new("legacyrenewalowner").await;
    let renewal_user = renewal_fixture
        .user(ProductId::Secondary, "legacy-renewal-owner", 0.0, 0.0)
        .await;
    let mut renewal = order(
        "legacy-renewal-owner-order",
        &renewal_user.id,
        ProductId::Secondary,
        Some("renew"),
        "provisioned",
        "manual",
    );
    renewal_fixture.insert_order(&renewal).await;
    let renewal_key_id = seed_active_license(
        &renewal_fixture,
        &renewal_user.id,
        "creator",
        &renewal.id,
        "00000000000000000000:legacy-renewal",
        30,
    )
    .await;
    let renewal_expiry = renewal_fixture
        .raw_access_keys()
        .find_one(doc! { "_id": &renewal_key_id })
        .await
        .unwrap()
        .unwrap()
        .get_datetime("expires_at")
        .unwrap()
        .to_chrono()
        .timestamp_millis();
    for _ in 0..2 {
        settle_and_provision_in(
            &renewal_fixture.db,
            &renewal_fixture.cfg,
            &mut renewal,
            ProductId::Secondary,
        )
        .await
        .expect("same-order renewal recovery succeeds");
    }
    let renewal_key = renewal_fixture
        .raw_access_keys()
        .find_one(doc! { "_id": &renewal_key_id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        renewal_key.get_datetime("expires_at").unwrap().to_chrono().timestamp_millis(),
        renewal_expiry,
        "same-order renewal recovery must not add another year"
    );
    assert_eq!(renewal_key.get_str("license_order_id").unwrap(), renewal.id);
    assert_eq!(
        renewal_key
            .get_array("applied_entitlement_orders")
            .unwrap()
            .iter()
            .filter(|id| id.as_str() == Some(renewal.id.as_str()))
            .count(),
        1
    );
    for (fixture, order_id) in [(&activation_fixture, &activation.id), (&renewal_fixture, &renewal.id)] {
        assert_eq!(
            fixture
                .raw_orders(ProductId::Secondary)
                .find_one(doc! { "_id": order_id })
                .await
                .unwrap()
                .unwrap()
                .get_bool("entitlement_applied")
                .unwrap(),
            true
        );
    }
    activation_fixture.cleanup().await;
    renewal_fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires disposable MongoDB"]
async fn legacy_same_order_activation_without_key_sort_never_extends_expiry() {
    for missing_sort in [true, false] {
        let sort_mode = if missing_sort { "missing" } else { "empty" };
        let fixture = Fixture::new(&format!("act{sort_mode}sort")).await;
        let user = fixture
            .user(
                ProductId::Secondary,
                &format!("legacy-activation-{sort_mode}-sort-user"),
                0.0,
                0.0,
            )
            .await;
        let mut activation = order(
            &format!("legacy-activation-{sort_mode}-sort-order"),
            &user.id,
            ProductId::Secondary,
            Some("activation"),
            "provisioned",
            "manual",
        );
        fixture.insert_order(&activation).await;
        let key_id = seed_active_license(
            &fixture,
            &user.id,
            "creator",
            &activation.id,
            "00000000000000000000:legacy-sort-placeholder",
            30,
        )
        .await;
        let sort_update = if missing_sort {
            doc! { "$unset": { "license_order_sort": "" } }
        } else {
            doc! { "$set": { "license_order_sort": "" } }
        };
        fixture
            .raw_access_keys()
            .update_one(doc! { "_id": &key_id }, sort_update)
            .await
            .unwrap();
        let activation_secret =
            activation_plaintext_for_order(&fixture.cfg, &activation).unwrap();
        let activation_hash =
            livemorph_backend::routes::auth::hash_token(&activation_secret);
        fixture
            .raw_access_keys()
            .update_one(
                doc! { "_id": &key_id },
                doc! { "$set": { "key_hash": &activation_hash } },
            )
            .await
            .unwrap();
        let seeded = fixture
            .raw_access_keys()
            .find_one(doc! { "_id": &key_id })
            .await
            .unwrap()
            .unwrap();
        assert_eq!(seeded.get_str("license_order_id").unwrap(), activation.id);
        assert_eq!(seeded.get_str("activation_order_id").unwrap(), activation.id);
        assert!(seeded.get_array("applied_entitlement_orders").is_err());
        assert_eq!(
            seeded.get_str("license_order_sort").unwrap_or(""),
            "",
            "test must exercise the {sort_mode}-sort finalization branch"
        );
        let expiry = seeded
            .get_datetime("expires_at")
            .unwrap()
            .to_chrono()
            .timestamp_millis();

        // apply_user_plan gives the user this order's non-empty sort. With no
        // key sort, reconciliation therefore takes its user-wins branch; that
        // branch must recognize the SAME order rather than extending E again.
        for _ in 0..2 {
            settle_and_provision_in(
                &fixture.db,
                &fixture.cfg,
                &mut activation,
                ProductId::Secondary,
            )
            .await
            .expect("same-order missing/empty-sort recovery succeeds");
        }
        let recovered = fixture
            .raw_access_keys()
            .find_one(doc! { "_id": &key_id })
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            recovered
                .get_datetime("expires_at")
                .unwrap()
                .to_chrono()
                .timestamp_millis(),
            expiry,
            "{sort_mode}-sort same-order finalization must preserve E"
        );
        assert_eq!(
            recovered
                .get_array("applied_entitlement_orders")
                .unwrap()
                .iter()
                .filter(|id| id.as_str() == Some(activation.id.as_str()))
                .count(),
            1,
            "{sort_mode}-sort recovery backfills exactly one marker"
        );
        assert_eq!(recovered.get_str("key_hash").unwrap(), activation_hash);
        assert_eq!(
            fixture
                .raw_orders(ProductId::Secondary)
                .find_one(doc! { "_id": &activation.id })
                .await
                .unwrap()
                .unwrap()
                .get_bool("entitlement_applied")
                .unwrap(),
            true
        );
        fixture.cleanup().await;
    }
}

fn receive_barrier(receiver: &std::sync::mpsc::Receiver<()>, label: &str) {
    receiver
        .recv_timeout(std::time::Duration::from_secs(60))
        .unwrap_or_else(|error| panic!("{label}: barrier synchronization failed: {error}"));
}

fn install_license_interleave_barrier(older_order: &'static str, newer_order: &'static str) {
    let (newer_key_tx, newer_key_rx) = std::sync::mpsc::channel::<()>();
    let (older_user_tx, older_user_rx) = std::sync::mpsc::channel::<()>();
    let newer_key_rx = Arc::new(std::sync::Mutex::new(newer_key_rx));
    let older_user_rx = Arc::new(std::sync::Mutex::new(older_user_rx));
    set_license_interleave_hook(Some(std::sync::Arc::new(move |order_id, stage| {
        match (order_id, stage) {
            (order, LicenseInterleaveStage::BeforeKeyWrite) if order == older_order => {
                let receiver = newer_key_rx.lock().unwrap();
                receive_barrier(&receiver, "older key-write waits for newer key write");
            }
            (order, LicenseInterleaveStage::AfterKeyWrite) if order == newer_order => {
                newer_key_tx.send(()).expect("send newer key barrier");
                let receiver = older_user_rx.lock().unwrap();
                receive_barrier(&receiver, "newer key-write waits for older user write");
            }
            (order, LicenseInterleaveStage::AfterUserWrite) if order == older_order => {
                older_user_tx.send(()).expect("send older user barrier");
            }
            _ => {}
        }
    })));
}

async fn seed_active_license(
    fixture: &Fixture,
    user_id: &str,
    plan: &str,
    order_id: &str,
    order_sort: &str,
    expires_in_days: i64,
) -> String {
    let mut key = AccessKey::new(plan, 0.0);
    key.user_id = user_id.into();
    key.expires_at = Some(bson::DateTime::from_chrono(
        Utc::now() + chrono::Duration::days(expires_in_days),
    ));
    let mut document = mongodb::bson::to_document(&key).expect("serialize seeded license");
    document.insert("license_order_id", order_id);
    document.insert("license_order_sort", order_sort);
    document.insert("activation_order_id", order_id);
    document.insert("secret_version", "order-derived-v1");
    fixture
        .raw_access_keys()
        .insert_one(&document)
        .await
        .expect("insert seeded license");
    key.id
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "requires disposable MongoDB"]
async fn forced_license_interleavings_converge_activation_and_upgrade() {
    // Activation: older-HIGHER pro A versus newer-LOWER creator B.
    let fixture = Fixture::new("forcedactivation").await;
    let user = fixture
        .user(ProductId::Secondary, "forced-activation-user", 0.0, 0.0)
        .await;
    fixture
        .set_user(
            ProductId::Secondary,
            &user.id,
            doc! { "plan": "starter", "license_order_sort": "00000000000000000000:seed" },
        )
        .await;
    let seed_id = seed_active_license(
        &fixture,
        &user.id,
        "starter",
        "activation-seed",
        "00000000000000000000:seed",
        30,
    )
    .await;
    let mut higher = order(
        "activation-older-pro",
        &user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "manual",
    );
    higher.package_key = "pro".into();
    higher.plan = Some("pro".into());
    let mut lower = order(
        "activation-newer-creator",
        &user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "manual",
    );
    lower.package_key = "creator".into();
    lower.plan = Some("creator".into());
    lower.paid_at = Some(bson::DateTime::from_chrono(
        Utc::now() + chrono::Duration::seconds(2),
    ));
    fixture.insert_order(&higher).await;
    fixture.insert_order(&lower).await;
    install_license_interleave_barrier("activation-older-pro", "activation-newer-creator");
    let higher_fixture = fixture.clone();
    let lower_fixture = fixture.clone();
    let mut higher_for_task = higher.clone();
    let mut lower_for_task = lower.clone();
    let (higher_handle, lower_handle) = tokio::join!(
        tokio::spawn(async move {
            settle_and_provision_in(
                &higher_fixture.db,
                &higher_fixture.cfg,
                &mut higher_for_task,
                ProductId::Secondary,
            )
            .await
        }),
        tokio::spawn(async move {
            settle_and_provision_in(
                &lower_fixture.db,
                &lower_fixture.cfg,
                &mut lower_for_task,
                ProductId::Secondary,
            )
            .await
        }),
    );
    set_license_interleave_hook(None);
    assert!(higher_handle.unwrap().is_ok() && lower_handle.unwrap().is_ok());
    let key = fixture
        .raw_access_keys()
        .find_one(doc! { "user_id": &user.id, "active": true })
        .await
        .unwrap()
        .expect("activation convergence left no active key");
    let user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(key.get_str("plan").unwrap(), "pro");
    assert_eq!(user.get_str("plan").unwrap(), "pro");
    assert_eq!(key.get_str("license_order_id").unwrap(), "activation-older-pro");
    assert_eq!(user.get_str("license_order_id").unwrap(), "activation-older-pro");
    assert_eq!(key.get_str("activation_order_id").unwrap(), "activation-older-pro");
    assert_eq!(key.get_str("key_hash").unwrap(), user.get_str("access_key_hash").unwrap());
    assert_eq!(key.get_str("_id").unwrap(), seed_id.as_str());
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": "activation-older-pro" })
            .await
            .unwrap()
            .unwrap()
            .get_bool("entitlement_applied")
            .unwrap(),
        true
    );
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": "activation-newer-creator" })
            .await
            .unwrap()
            .unwrap()
            .get_str("entitlement_status")
            .unwrap(),
        "superseded"
    );

    // Upgrade: exact same older-HIGHER/newer-LOWER hazard without secret rotation.
    let upgrade_fixture = Fixture::new("forcedupgrade").await;
    let upgrade_user = upgrade_fixture
        .user(ProductId::Secondary, "forced-upgrade-user", 0.0, 0.0)
        .await;
    upgrade_fixture
        .set_user(
            ProductId::Secondary,
            &upgrade_user.id,
            doc! { "plan": "starter", "license_order_sort": "00000000000000000000:seed" },
        )
        .await;
    seed_active_license(
        &upgrade_fixture,
        &upgrade_user.id,
        "starter",
        "upgrade-seed",
        "00000000000000000000:seed",
        30,
    )
    .await;
    let mut pro_upgrade = order(
        "upgrade-older-pro",
        &upgrade_user.id,
        ProductId::Secondary,
        Some("upgrade"),
        "provisioned",
        "manual",
    );
    pro_upgrade.package_key = "pro".into();
    pro_upgrade.plan = Some("pro".into());
    let mut creator_upgrade = order(
        "upgrade-newer-creator",
        &upgrade_user.id,
        ProductId::Secondary,
        Some("upgrade"),
        "provisioned",
        "manual",
    );
    creator_upgrade.package_key = "creator".into();
    creator_upgrade.plan = Some("creator".into());
    creator_upgrade.paid_at = Some(bson::DateTime::from_chrono(
        Utc::now() + chrono::Duration::seconds(2),
    ));
    upgrade_fixture.insert_order(&pro_upgrade).await;
    upgrade_fixture.insert_order(&creator_upgrade).await;
    install_license_interleave_barrier("upgrade-older-pro", "upgrade-newer-creator");
    let pro_fixture = upgrade_fixture.clone();
    let creator_fixture = upgrade_fixture.clone();
    let mut pro_for_task = pro_upgrade.clone();
    let mut creator_for_task = creator_upgrade.clone();
    let (pro_handle, creator_handle) = tokio::join!(
        tokio::spawn(async move {
            settle_and_provision_in(
                &pro_fixture.db,
                &pro_fixture.cfg,
                &mut pro_for_task,
                ProductId::Secondary,
            )
            .await
        }),
        tokio::spawn(async move {
            settle_and_provision_in(
                &creator_fixture.db,
                &creator_fixture.cfg,
                &mut creator_for_task,
                ProductId::Secondary,
            )
            .await
        }),
    );
    set_license_interleave_hook(None);
    assert!(pro_handle.unwrap().is_ok() && creator_handle.unwrap().is_ok());
    let key = upgrade_fixture
        .raw_access_keys()
        .find_one(doc! { "user_id": &upgrade_user.id, "active": true })
        .await
        .unwrap()
        .expect("upgrade convergence left no active key");
    let user = upgrade_fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &upgrade_user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(key.get_str("plan").unwrap(), "pro");
    assert_eq!(user.get_str("plan").unwrap(), "pro");
    assert_eq!(key.get_str("license_order_id").unwrap(), "upgrade-older-pro");
    assert_eq!(user.get_str("license_order_id").unwrap(), "upgrade-older-pro");
    assert_eq!(key.get_str("key_hash").unwrap(), user.get_str("access_key_hash").unwrap());
    upgrade_fixture.cleanup().await;
    fixture.cleanup().await;
}

async fn assert_paid_upgrade_completion_order(lower_first: bool) {
    let fixture = Fixture::new(if lower_first { "paidlowerfirst" } else { "paidhigherfirst" }).await;
    let user = fixture
        .user(ProductId::Secondary, "paid-upgrade-order-user", 0.0, 0.0)
        .await;
    fixture
        .set_user(
            ProductId::Secondary,
            &user.id,
            doc! { "plan": "starter", "license_order_sort": "00000000000000000000:seed" },
        )
        .await;
    seed_active_license(
        &fixture,
        &user.id,
        "starter",
        "paid-upgrade-seed",
        "00000000000000000000:seed",
        30,
    )
    .await;

    let mut older_pro = order(
        "paid-upgrade-older-pro",
        &user.id,
        ProductId::Secondary,
        Some("upgrade"),
        "paid",
        "manual",
    );
    older_pro.package_key = "pro".into();
    older_pro.plan = Some("pro".into());
    older_pro.source_plan = Some("starter".into());
    let mut newer_creator = order(
        "paid-upgrade-newer-creator",
        &user.id,
        ProductId::Secondary,
        Some("upgrade"),
        "paid",
        "manual",
    );
    newer_creator.package_key = "creator".into();
    newer_creator.plan = Some("creator".into());
    newer_creator.source_plan = Some("starter".into());
    newer_creator.paid_at = Some(bson::DateTime::from_chrono(
        Utc::now() + chrono::Duration::seconds(2),
    ));
    assert_eq!(older_pro.source_plan.as_deref(), Some("starter"));
    assert_eq!(newer_creator.source_plan.as_deref(), Some("starter"));
    fixture.insert_order(&older_pro).await;
    fixture.insert_order(&newer_creator).await;

    let (first, second) = if lower_first {
        (newer_creator.clone(), older_pro.clone())
    } else {
        (older_pro.clone(), newer_creator.clone())
    };
    for mut current in [first, second] {
        settle_and_provision_in(&fixture.db, &fixture.cfg, &mut current, ProductId::Secondary)
            .await
            .unwrap_or_else(|error| panic!("paid upgrade settlement failed for {}: {error}", current.id));
    }

    let key = fixture
        .raw_access_keys()
        .find_one(doc! { "user_id": &user.id, "active": true })
        .await
        .unwrap()
        .expect("paid upgrades retain one active key");
    let raw_user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(key.get_str("plan").unwrap(), "pro");
    assert_eq!(raw_user.get_str("plan").unwrap(), "pro");
    assert_eq!(key.get_str("license_order_id").unwrap(), older_pro.id);
    assert_eq!(raw_user.get_str("license_order_id").unwrap(), older_pro.id);
    assert_eq!(key.get_str("key_hash").unwrap(), raw_user.get_str("access_key_hash").unwrap());
    assert_eq!(
        raw_user.get_f64("credit_balance").unwrap(),
        older_pro.credits + newer_creator.credits,
        "each paid order credits exactly once in either completion order"
    );
    for order_id in [&older_pro.id, &newer_creator.id] {
        let raw = fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": order_id })
            .await
            .unwrap()
            .unwrap();
        assert_eq!(raw.get_str("status").unwrap(), "provisioned", "no paid upgrade is refunded for completion order");
        assert_eq!(raw.get_str("source_plan").unwrap(), "starter");
    }
    let older_raw = fixture
        .raw_orders(ProductId::Secondary)
        .find_one(doc! { "_id": &older_pro.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(older_raw.get_bool("entitlement_applied").unwrap(), true);
    let newer_raw = fixture
        .raw_orders(ProductId::Secondary)
        .find_one(doc! { "_id": &newer_creator.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(newer_raw.get_str("entitlement_status").unwrap(), "superseded");
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires disposable MongoDB"]
async fn paid_upgrade_source_validation_is_independent_of_completion_order() {
    assert_paid_upgrade_completion_order(true).await;
    assert_paid_upgrade_completion_order(false).await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn order_status_and_sweeper_recover_upgrade_renewal_and_starter_entitlements() {
    let fixture = Fixture::new("allrecovery").await;
    let _admin = fixture
        .user(ProductId::Secondary, "all-recovery-admin", 0.0, 0.0)
        .await;
    let upgrade_user = fixture
        .user(ProductId::Secondary, "upgrade-recovery-user", 0.0, 0.0)
        .await;
    let renewal_user = fixture
        .user(ProductId::Secondary, "renewal-recovery-user", 0.0, 0.0)
        .await;
    let starter_user = fixture
        .user(ProductId::Secondary, "starter-recovery-user", 0.0, 0.0)
        .await;

    seed_active_license(
        &fixture,
        &upgrade_user.id,
        "starter",
        "upgrade-recovery-seed",
        "00000000000000000000:seed",
        30,
    )
    .await;
    let mut upgrade = order(
        "upgrade-recovery-order",
        &upgrade_user.id,
        ProductId::Secondary,
        Some("upgrade"),
        "provisioned",
        "paystack",
    );
    upgrade.plan = Some("creator".into());
    upgrade.package_key = "creator".into();
    fixture.insert_order(&upgrade).await;

    let base_expiry = Utc::now() + chrono::Duration::days(30);
    seed_active_license(
        &fixture,
        &renewal_user.id,
        "creator",
        "renewal-recovery-seed",
        "00000000000000000000:seed",
        30,
    )
    .await;
    let mut renewal = order(
        "renewal-recovery-order",
        &renewal_user.id,
        ProductId::Secondary,
        Some("renew"),
        "provisioned",
        "paystack",
    );
    fixture.insert_order(&renewal).await;

    let mut starter = order(
        "starter-recovery-order",
        &starter_user.id,
        ProductId::Secondary,
        Some("starter_pack"),
        "provisioned",
        "paystack",
    );
    fixture.insert_order(&starter).await;

    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::payments::configure)),
    )
    .await;
    let token = fixture.token(&upgrade_user, ProductId::Secondary);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::get()
            .uri(&format!("/api/v1/payments/orders/{}", upgrade.id))
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .to_request(),
    )
    .await;
    let status = response.status();
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(status, StatusCode::OK, "order-status recovery failed: {body}");
    assert_eq!(body["plan"].as_str(), Some("creator"));
    let upgrade_key = fixture
        .raw_access_keys()
        .find_one(doc! { "user_id": &upgrade_user.id, "active": true })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(upgrade_key.get_str("plan").unwrap(), "creator");
    assert_eq!(
        fixture
            .raw_users(ProductId::Secondary)
            .find_one(doc! { "_id": &upgrade_user.id })
            .await
            .unwrap()
            .unwrap()
            .get_str("plan")
            .unwrap(),
        "creator"
    );

    let swept = livemorph_backend::routes::payments::sweep_pending_orders(
        &fixture.db,
        &Arc::new(fixture.cfg.clone()),
    )
    .await
    .expect("sweep all entitlement crash windows");
    assert!(swept >= 2, "expected renewal and starter recovery");
    let renewal_key = fixture
        .raw_access_keys()
        .find_one(doc! { "user_id": &renewal_user.id, "active": true })
        .await
        .unwrap()
        .unwrap();
    let expected_expiry = base_expiry + chrono::Duration::days(365);
    assert_eq!(
        renewal_key.get_datetime("expires_at").unwrap().to_chrono().timestamp(),
        expected_expiry.timestamp()
    );
    let starter_raw = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &starter_user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(starter_raw.get_bool("starter_pack").unwrap(), true);
    assert_eq!(
        starter_raw.get_str("starter_pack_order_id").unwrap(),
        "starter-recovery-order"
    );
    for order_id in ["renewal-recovery-order", "starter-recovery-order"] {
        assert_eq!(
            fixture
                .raw_orders(ProductId::Secondary)
                .find_one(doc! { "_id": order_id })
                .await
                .unwrap()
                .unwrap()
                .get_bool("entitlement_applied")
                .unwrap(),
            true
        );
    }
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn credit_free_legacy_refunds_never_reverse_unrelated_wallet_funds() {
    let fixture = Fixture::new("legacycreditfree").await;
    let target = fixture
        .user(ProductId::Secondary, "legacy-credit-free-user", 321.0, 54.0)
        .await;
    let admin = fixture
        .user(ProductId::Secondary, "legacy-credit-free-admin", 0.0, 0.0)
        .await;
    fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .insert_one(doc! {
            "_id": "platform",
            "revenue_usd": 777.0,
            "decart_budget_usd": 444.0,
            "funded_orders": [],
            "refunded_orders": [],
            "updated_at": Utc::now(),
        })
        .await
        .expect("seed unrelated wallet");

    let mut endpoint_order = order(
        "legacy-endpoint-required",
        &target.id,
        ProductId::Secondary,
        Some("starter_pack"),
        "refund_required",
        "manual",
    );
    fixture.insert_order(&endpoint_order).await;
    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::payments::configure)),
    )
    .await;
    let token = fixture.token(&admin, ProductId::Secondary);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/payments/orders/refund")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({
                "order_id": endpoint_order.id,
                "admin_secret": fixture.cfg.admin_secret,
            }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);

    let mut sweeper_order = order(
        "legacy-sweeper-required",
        &target.id,
        ProductId::Secondary,
        Some("upgrade"),
        "refund_required",
        "manual",
    );
    fixture.insert_order(&sweeper_order).await;
    let mut already_order = order(
        "legacy-already-refunded",
        &target.id,
        ProductId::Secondary,
        Some("renew"),
        "refunded",
        "manual",
    );
    already_order.credit_applied = Some(false);
    fixture.insert_order(&already_order).await;
    for order in [&endpoint_order, &sweeper_order, &already_order] {
        fixture
            .raw_orders(ProductId::Secondary)
            .update_one(
                doc! { "_id": &order.id },
                doc! { "$set": { "refund_revoke_credits": false } },
            )
            .await
            .expect("mark credit-free legacy row");
    }
    let swept = livemorph_backend::routes::payments::sweep_pending_orders(
        &fixture.db,
        &Arc::new(fixture.cfg.clone()),
    )
    .await
    .expect("sweep legacy credit-free rows");
    assert!(swept >= 2, "expected required and already-refunded recovery");

    let wallet = fixture
        .db
        .db
        .collection::<Document>("platform_wallet")
        .find_one(doc! { "_id": "platform" })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(wallet.get_f64("revenue_usd").unwrap(), 777.0);
    assert_eq!(wallet.get_f64("decart_budget_usd").unwrap(), 444.0);
    assert_eq!(wallet.get_array("refunded_orders").unwrap().len(), 0);
    let user = fixture
        .users(ProductId::Secondary)
        .find_one(doc! { "_id": &target.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!((user.credit_balance, user.bonus_balance), (321.0, 54.0));
    for order_id in ["legacy-endpoint-required", "legacy-sweeper-required", "legacy-already-refunded"] {
        let order = fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": order_id })
            .await
            .unwrap()
            .unwrap();
        assert_eq!(order.get_str("status").unwrap(), "refunded");
        assert_eq!(order.get_bool("credit_applied").unwrap(), false);
        assert_eq!(order.get_str("wallet_reversal_status").unwrap(), "skipped_credit_free");
    }
    fixture.cleanup().await;
}

fn install_first_insert_barrier(older_order: &'static str, newer_order: &'static str) {
    let (key_inserted_tx, key_inserted_rx) = std::sync::mpsc::channel::<()>();
    let (newer_user_tx, newer_user_rx) = std::sync::mpsc::channel::<()>();
    let (older_user_tx, older_user_rx) = std::sync::mpsc::channel::<()>();
    let key_inserted_rx = Arc::new(std::sync::Mutex::new(key_inserted_rx));
    let newer_user_rx = Arc::new(std::sync::Mutex::new(newer_user_rx));
    let older_user_rx = Arc::new(std::sync::Mutex::new(older_user_rx));
    set_license_interleave_hook(Some(std::sync::Arc::new(move |order_id, stage| {
        match (order_id, stage) {
            // Do not let the newer/lower order insert before the older/higher
            // order. The old barrier only handled this schedule accidentally;
            // when the lower order inserted first, the older AfterKeyInsert
            // hook never ran and the test silently exercised another outcome.
            (order, LicenseInterleaveStage::BeforeKeyInsert) if order == newer_order => {
                let receiver = key_inserted_rx.lock().unwrap();
                receive_barrier(&receiver, "newer insert waits for older key insert");
            }
            (order, LicenseInterleaveStage::AfterKeyInsert) if order == older_order => {
                key_inserted_tx.send(()).expect("report older key inserted");
                let receiver = newer_user_rx.lock().unwrap();
                receive_barrier(&receiver, "older insert waits for newer user write");
            }
            (order, LicenseInterleaveStage::AfterUserWrite) if order == newer_order => {
                newer_user_tx.send(()).expect("send newer user barrier");
                let receiver = older_user_rx.lock().unwrap();
                receive_barrier(&receiver, "newer user write waits for older user write");
            }
            (order, LicenseInterleaveStage::AfterUserWrite) if order == older_order => {
                older_user_tx.send(()).expect("send older user barrier");
            }
            _ => {}
        }
    })));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "requires disposable MongoDB"]
async fn first_insert_barrier_converges_then_status_and_sweeper_recover() {
    use futures_util::TryStreamExt;
    let fixture = Fixture::new("firstinsert").await;
    let user = fixture
        .user(ProductId::Secondary, "first-insert-user", 0.0, 0.0)
        .await;
    assert_eq!(
        fixture
            .raw_access_keys()
            .count_documents(doc! { "user_id": &user.id })
            .await
            .unwrap(),
        0,
        "exact barrier requires no pre-seeded active license"
    );

    let mut higher = order(
        "first-insert-older-pro",
        &user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "manual",
    );
    higher.package_key = "pro".into();
    higher.plan = Some("pro".into());
    let mut lower = order(
        "first-insert-newer-creator",
        &user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "manual",
    );
    lower.package_key = "creator".into();
    lower.plan = Some("creator".into());
    lower.paid_at = Some(bson::DateTime::from_chrono(
        Utc::now() + chrono::Duration::seconds(2),
    ));
    fixture.insert_order(&higher).await;
    fixture.insert_order(&lower).await;

    install_first_insert_barrier(
        "first-insert-older-pro",
        "first-insert-newer-creator",
    );
    let higher_fixture = fixture.clone();
    let lower_fixture = fixture.clone();
    let mut higher_for_task = higher.clone();
    let mut lower_for_task = lower.clone();
    let (higher_handle, lower_handle) = tokio::join!(
        tokio::spawn(async move {
            settle_and_provision_in(
                &higher_fixture.db,
                &higher_fixture.cfg,
                &mut higher_for_task,
                ProductId::Secondary,
            )
            .await
        }),
        tokio::spawn(async move {
            settle_and_provision_in(
                &lower_fixture.db,
                &lower_fixture.cfg,
                &mut lower_for_task,
                ProductId::Secondary,
            )
            .await
        }),
    );
    set_license_interleave_hook(None);
    assert!(higher_handle.unwrap().is_ok() && lower_handle.unwrap().is_ok());

    let keys = fixture
        .raw_access_keys()
        .find(doc! { "user_id": &user.id })
        .await
        .unwrap()
        .try_collect::<Vec<Document>>()
        .await
        .unwrap();
    assert_eq!(keys.len(), 1, "first-insert race must not mint two keys");
    let key = &keys[0];
    let current_user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(key.get_str("plan").unwrap(), "pro");
    assert_eq!(current_user.get_str("plan").unwrap(), "pro");
    assert_eq!(key.get_str("license_order_id").unwrap(), "first-insert-older-pro");
    assert_eq!(current_user.get_str("license_order_id").unwrap(), "first-insert-older-pro");
    assert_eq!(key.get_str("license_order_sort").unwrap(), current_user.get_str("license_order_sort").unwrap());
    assert_eq!(key.get_str("activation_order_id").unwrap(), "first-insert-older-pro");
    assert_eq!(key.get_str("key_hash").unwrap(), current_user.get_str("access_key_hash").unwrap());
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": "first-insert-newer-creator" })
            .await
            .unwrap()
            .unwrap()
            .get_str("entitlement_status")
            .unwrap(),
        "superseded"
    );

    // A post-finalize crash must converge again through GET order status.
    fixture
        .raw_orders(ProductId::Secondary)
        .update_one(
            doc! { "_id": "first-insert-older-pro" },
            doc! { "$set": { "entitlement_applied": false, "entitlement_status": "crashed" } },
        )
        .await
        .expect("simulate post-finalize entitlement crash");
    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::payments::configure)),
    )
    .await;
    let token = fixture.token(&user, ProductId::Secondary);
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::get()
            .uri(&format!("/api/v1/payments/orders/{}", higher.id))
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = actix_test::read_body_json(response).await;
    assert_eq!(body["provisioned"].as_bool(), Some(true));
    assert_eq!(body["plan"].as_str(), Some("pro"));
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": "first-insert-older-pro" })
            .await
            .unwrap()
            .unwrap()
            .get_bool("entitlement_applied")
            .unwrap(),
        true
    );

    // The same convergence must hold through the sweeper crash-recovery path.
    fixture
        .raw_orders(ProductId::Secondary)
        .update_one(
            doc! { "_id": "first-insert-older-pro" },
            doc! { "$set": { "entitlement_applied": false, "entitlement_status": "crashed" } },
        )
        .await
        .expect("simulate second post-finalize crash");
    let swept = livemorph_backend::routes::payments::sweep_pending_orders(
        &fixture.db,
        &Arc::new(fixture.cfg.clone()),
    )
    .await
    .expect("sweep first-insert crash");
    assert!(swept >= 1);
    let key = fixture
        .raw_access_keys()
        .find_one(doc! { "user_id": &user.id, "active": true })
        .await
        .unwrap()
        .unwrap();
    let user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(key.get_str("plan").unwrap(), "pro");
    assert_eq!(user.get_str("plan").unwrap(), "pro");
    assert_eq!(key.get_str("license_order_id").unwrap(), "first-insert-older-pro");
    assert_eq!(user.get_str("license_order_id").unwrap(), "first-insert-older-pro");
    assert_eq!(key.get_str("key_hash").unwrap(), user.get_str("access_key_hash").unwrap());
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": "first-insert-older-pro" })
            .await
            .unwrap()
            .unwrap()
            .get_bool("entitlement_applied")
            .unwrap(),
        true
    );
    fixture.cleanup().await;
}

fn install_lower_first_insert_barrier(older_order: &'static str, newer_order: &'static str) {
    let (lower_inserted_tx, lower_inserted_rx) = std::sync::mpsc::channel::<()>();
    let lower_inserted_rx = Arc::new(std::sync::Mutex::new(lower_inserted_rx));
    set_license_interleave_hook(Some(std::sync::Arc::new(move |order_id, stage| {
        match (order_id, stage) {
            (order, LicenseInterleaveStage::AfterKeyInsert) if order == newer_order => {
                lower_inserted_tx.send(()).expect("report newer/lower key inserted first");
            }
            (order, LicenseInterleaveStage::BeforeKeyInsert) if order == older_order => {
                let receiver = lower_inserted_rx.lock().unwrap();
                receive_barrier(&receiver, "older/higher insert waits for newer/lower insert");
            }
            _ => {}
        }
    })));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "requires disposable MongoDB"]
async fn newer_lower_first_insert_converges_to_older_higher_plan() {
    use futures_util::TryStreamExt;
    let fixture = Fixture::new("lowerfirst").await;
    let user = fixture
        .user(ProductId::Secondary, "lower-first-user", 0.0, 0.0)
        .await;
    let mut higher = order(
        "lower-first-older-pro",
        &user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "manual",
    );
    higher.package_key = "pro".into();
    higher.plan = Some("pro".into());
    let mut lower = order(
        "lower-first-newer-creator",
        &user.id,
        ProductId::Secondary,
        Some("activation"),
        "provisioned",
        "manual",
    );
    lower.package_key = "creator".into();
    lower.plan = Some("creator".into());
    lower.paid_at = Some(bson::DateTime::from_chrono(
        Utc::now() + chrono::Duration::seconds(2),
    ));
    fixture.insert_order(&higher).await;
    fixture.insert_order(&lower).await;
    install_lower_first_insert_barrier("lower-first-older-pro", "lower-first-newer-creator");

    let higher_fixture = fixture.clone();
    let lower_fixture = fixture.clone();
    let mut higher_for_task = higher.clone();
    let mut lower_for_task = lower.clone();
    let (higher_handle, lower_handle) = tokio::join!(
        tokio::spawn(async move {
            settle_and_provision_in(
                &higher_fixture.db,
                &higher_fixture.cfg,
                &mut higher_for_task,
                ProductId::Secondary,
            )
            .await
        }),
        tokio::spawn(async move {
            settle_and_provision_in(
                &lower_fixture.db,
                &lower_fixture.cfg,
                &mut lower_for_task,
                ProductId::Secondary,
            )
            .await
        }),
    );
    set_license_interleave_hook(None);
    higher_handle.unwrap().expect("older/higher settlement succeeds");
    lower_handle.unwrap().expect("newer/lower settlement succeeds");

    let keys = fixture
        .raw_access_keys()
        .find(doc! { "user_id": &user.id })
        .await
        .unwrap()
        .try_collect::<Vec<Document>>()
        .await
        .unwrap();
    assert_eq!(keys.len(), 1, "both orders must converge onto one key");
    let key = &keys[0];
    let current_user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(key.get_str("plan").unwrap(), "pro");
    assert_eq!(current_user.get_str("plan").unwrap(), "pro");
    assert_eq!(key.get_str("license_order_id").unwrap(), higher.id);
    assert_eq!(current_user.get_str("license_order_id").unwrap(), higher.id);
    assert_eq!(key.get_str("activation_order_id").unwrap(), higher.id);
    assert_eq!(key.get_str("key_hash").unwrap(), current_user.get_str("access_key_hash").unwrap());
    let applied = key.get_array("applied_entitlement_orders").unwrap();
    assert_eq!(
        applied.first().and_then(|id| id.as_str()),
        Some(lower.id.as_str()),
        "this regression proves the newer/lower key inserted first"
    );
    assert!(applied.iter().any(|id| id.as_str() == Some(higher.id.as_str())));
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": &lower.id })
            .await
            .unwrap()
            .unwrap()
            .get_str("entitlement_status")
            .unwrap(),
        "superseded"
    );
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": &higher.id })
            .await
            .unwrap()
            .unwrap()
            .get_bool("entitlement_applied")
            .unwrap(),
        true
    );
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires disposable MongoDB"]
async fn secondary_activation_starter_upgrade_lifecycle_has_one_active_license() {
    use futures_util::TryStreamExt;

    let fixture = Fixture::new("lifecycle").await;
    let user = fixture
        .user(
            ProductId::Secondary,
            "lifecycle-user",
            0.0,
            0.0,
        )
        .await;
    set_plan_order_provider_init_hook(Some(std::sync::Arc::new(|_kind, _plan, _provider| {
        // Exact route-sequence regression must not contact Paystack. The hook
        // completes provider initialization locally; settlement below moves
        // the persisted orders through the same paid → provisioning lifecycle.
        Some(Ok(()))
    })));

    let cfg = Arc::new(fixture.cfg.clone());
    let app = actix_test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(
                web::scope("/api/v1")
                    .configure(routes::activation::configure)
                    .configure(routes::keys::configure),
            ),
    )
    .await;
    let token = fixture.token(&user, ProductId::Secondary);

    // Reproduce the live script's initial creator key. Validation binds it and
    // synchronizes user.plan to creator.
    let creator_response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/keys/dev-issue")
            .insert_header(("Content-Type", "application/json"))
            .set_json(json!({
                "plan": "creator",
                "admin_secret": fixture.cfg.admin_secret,
            }))
            .to_request(),
    )
    .await;
    let creator_status = creator_response.status();
    let creator_body = actix_test::read_body(creator_response).await;
    assert_eq!(
        creator_status,
        StatusCode::OK,
        "creator dev-issue failed: {}",
        String::from_utf8_lossy(&creator_body)
    );
    let creator_issue: Value = serde_json::from_slice(&creator_body).unwrap();
    let creator_key = creator_issue["key"].as_str().expect("creator key");
    let response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/keys/validate")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .insert_header(("Content-Type", "application/json"))
            .insert_header(("x-device-id", "lifecycle-device"))
            .set_json(json!({ "key": creator_key, "device_id": "lifecycle-device" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);

    // Exact script sequence: activation, starter pack, then starter→creator.
    let activation_response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/activation/pay")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .insert_header(("Content-Type", "application/json"))
            .set_json(json!({ "plan_id": "creator", "email": user.email }))
            .to_request(),
    )
    .await;
    assert_eq!(activation_response.status(), StatusCode::OK);
    let activation: Value = actix_test::read_body_json(activation_response).await;
    let activation_id = activation["order_id"].as_str().expect("activation order id");

    let starter_response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/starter-pack/pay")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .insert_header(("Content-Type", "application/json"))
            .set_json(json!({ "plan_id": "starter" }))
            .to_request(),
    )
    .await;
    assert_eq!(starter_response.status(), StatusCode::OK);
    let starter: Value = actix_test::read_body_json(starter_response).await;
    let starter_id = starter["order_id"].as_str().expect("starter order id");

    // Explicitly activate the script's starter grant. This must replace—not
    // coexist with—the prior creator key and avoid the unique-index 500.
    let starter_response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/keys/dev-issue")
            .insert_header(("Content-Type", "application/json"))
            .set_json(json!({
                "plan": "starter",
                "admin_secret": fixture.cfg.admin_secret,
            }))
            .to_request(),
    )
    .await;
    let starter_status = starter_response.status();
    let starter_body = actix_test::read_body(starter_response).await;
    assert_eq!(
        starter_status,
        StatusCode::OK,
        "starter dev-issue failed: {}",
        String::from_utf8_lossy(&starter_body)
    );
    let starter_issue: Value = serde_json::from_slice(&starter_body).unwrap();
    let starter_key = starter_issue["key"].as_str().expect("starter key");
    let replacement = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/keys/validate")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .insert_header(("Content-Type", "application/json"))
            .insert_header(("x-device-id", "lifecycle-device"))
            .set_json(json!({ "key": starter_key, "device_id": "lifecycle-device" }))
            .to_request(),
    )
    .await;
    assert_eq!(
        replacement.status(),
        StatusCode::OK,
        "explicit replacement activation failed"
    );
    let bound_user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    let bound_key = fixture
        .raw_access_keys()
        .find_one(doc! { "user_id": &user.id, "active": true })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(bound_user.get_str("plan").unwrap(), "starter");
    assert_eq!(bound_key.get_str("plan").unwrap(), "starter");
    assert_eq!(
        bound_user.get_str("access_key_hash").unwrap(),
        bound_key.get_str("key_hash").unwrap()
    );
    assert!(!bound_user.contains_key("license_order_id"));
    assert!(!bound_user.contains_key("license_order_sort"));

    // The user is back on starter, so the discounted upgrade endpoint must
    // create its order rather than return the observed 400.
    let upgrade_response = actix_test::call_service(
        &app,
        actix_test::TestRequest::post()
            .uri("/api/v1/upgrade/pay")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .insert_header(("Content-Type", "application/json"))
            .set_json(json!({ "plan_id": "creator", "email": user.email }))
            .to_request(),
    )
    .await;
    assert_eq!(
        upgrade_response.status(),
        StatusCode::OK,
        "upgrade order creation must not 400"
    );
    let upgrade: Value = actix_test::read_body_json(upgrade_response).await;
    let upgrade_id = upgrade["order_id"].as_str().expect("upgrade order id");
    assert_eq!(upgrade["amount_usd"].as_f64(), Some(50.0));
    set_plan_order_provider_init_hook(None);

    // Settle upgrade first, then activation, then starter. Every entitlement
    // must converge onto the single active license; none may insert a second.
    for (index, (order_id, kind)) in [
        (upgrade_id, "upgrade"),
        (activation_id, "activation"),
        (starter_id, "starter_pack"),
    ]
    .into_iter()
    .enumerate()
    {
        let paid_at = bson::DateTime::from_chrono(
            Utc::now() + chrono::Duration::seconds(index as i64),
        );
        fixture
            .raw_orders(ProductId::Secondary)
            .update_one(
                doc! { "_id": order_id, "status": "pending" },
                doc! { "$set": { "status": "paid", "paid_at": paid_at } },
            )
            .await
            .expect("mark endpoint-created order paid");
        let mut order: PaymentOrder = fixture
            .typed_orders(ProductId::Secondary)
            .find_one(doc! { "_id": order_id })
            .await
            .unwrap()
            .unwrap();
        assert_eq!(order.kind.as_deref(), Some(kind));
        order.status = "paid".into();
        order.paid_at = Some(paid_at);
        livemorph_backend::services::billing::settle_and_provision_in(
            &fixture.db,
            &fixture.cfg,
            &mut order,
            ProductId::Secondary,
        )
        .await
        .unwrap_or_else(|error| panic!("{kind} settlement failed: {error}"));
    }

    let keys = fixture
        .raw_access_keys()
        .find(doc! { "user_id": &user.id })
        .await
        .unwrap()
        .try_collect::<Vec<Document>>()
        .await
        .unwrap();
    let active: Vec<_> = keys
        .iter()
        .filter(|key| key.get_bool("active").unwrap_or(false))
        .collect();
    assert_eq!(active.len(), 1, "lifecycle must retain one active license");
    let key = active[0];
    let current_user = fixture
        .raw_users(ProductId::Secondary)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(key.get_str("plan").unwrap(), "creator");
    assert_eq!(current_user.get_str("plan").unwrap(), "creator");
    assert_eq!(
        key.get_str("key_hash").unwrap(),
        current_user.get_str("access_key_hash").unwrap()
    );
    assert_eq!(key.get_str("activation_order_id").unwrap(), activation_id);
    assert_eq!(key.get_str("license_order_id").unwrap(), activation_id);
    assert_eq!(
        current_user.get_str("license_order_id").unwrap(),
        activation_id
    );
    assert_eq!(
        key.get_str("license_order_sort").unwrap(),
        current_user.get_str("license_order_sort").unwrap()
    );
    assert_eq!(key.get_str("secret_version").unwrap(), "order-derived-v1");
    let activation_order = fixture
        .typed_orders(ProductId::Secondary)
        .find_one(doc! { "_id": activation_id })
        .await
        .unwrap()
        .unwrap();
    let activation_secret =
        activation_plaintext_for_order(&fixture.cfg, &activation_order).unwrap();
    let expected_hash = livemorph_backend::routes::auth::hash_token(&activation_secret);
    assert_eq!(key.get_str("key_hash").unwrap(), expected_hash);
    assert!(!key.contains_key("key"), "plaintext activation secret leaked");
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": activation_id })
            .await
            .unwrap()
            .unwrap()
            .get_bool("entitlement_applied")
            .unwrap(),
        true
    );
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": upgrade_id })
            .await
            .unwrap()
            .unwrap()
            .get_bool("entitlement_applied")
            .unwrap(),
        true
    );
    assert_eq!(
        fixture
            .raw_orders(ProductId::Secondary)
            .find_one(doc! { "_id": starter_id })
            .await
            .unwrap()
            .unwrap()
            .get_bool("entitlement_applied")
            .unwrap(),
        true
    );
    let persisted_activation = fixture
        .raw_orders(ProductId::Secondary)
        .find_one(doc! { "_id": activation_id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        persisted_activation.get_str("access_key_hash").unwrap(),
        expected_hash
    );
    assert_eq!(persisted_activation.get_str("plan").unwrap(), "creator");
    assert_eq!(
        fixture
            .raw_users(ProductId::Secondary)
            .find_one(doc! { "_id": &user.id })
            .await
            .unwrap()
            .unwrap()
            .get_str("starter_pack_order_id")
            .unwrap(),
        starter_id
    );

    // Prove the production uniqueness guard is still active: lifecycle code
    // must update/retire keys rather than weakening or bypassing this index.
    let mut duplicate = key.clone();
    duplicate.insert("_id", "forbidden-second-active-license");
    duplicate.insert("key_hash", Uuid::new_v4().simple().to_string());
    let error = fixture
        .raw_access_keys()
        .insert_one(duplicate)
        .await
        .expect_err("unique active-license index must reject a second active key");
    assert!(
        error.to_string().contains("one_active_key_per_user"),
        "unexpected duplicate-key error: {error}"
    );
    fixture.cleanup().await;
}
