//! Loopback regressions for refresh-token and payment-order product isolation.
//!
//! These tests execute the real Actix handlers against isolated MongoDB
//! databases. They never contact an external provider: refresh uses local JWTs,
//! verification uses provisioned/manual orders, and status/cancel need no
//! provider calls. Run explicitly with:
//!
//! LIVEMORPH_TEST_MONGODB_URI=mongodb://127.0.0.1:27017 \
//!   cargo test --test product_isolation_loopback -- --ignored --test-threads=1

use std::sync::Arc;

use actix_web::{http::StatusCode, test, web, App};
use chrono::Utc;
use jsonwebtoken::{encode, Algorithm, EncodingKey, Header};
use livemorph_backend::auth::{decode_refresh, issue_pair_for, middleware::JwtAuth, Claims};
use livemorph_backend::config::Config;
use livemorph_backend::db::{new_id, Db};
use livemorph_backend::models::{PaymentOrder, User};
use livemorph_backend::product::ProductId;
use livemorph_backend::routes;
use livemorph_backend::routes::auth::hash_token;
use mongodb::bson::doc;
use serde_json::{json, Value};
use uuid::Uuid;

const CUSTOM_SECONDARY_ID: &str = "custom-secondary-loopback";
const SHARED_USER_ID: &str = "shared-loopback-user";

struct LoopbackFixture {
    db: Db,
    cfg: Config,
}

impl LoopbackFixture {
    async fn new(label: &str) -> Self {
        product_id::init_custom_secondary();
        let suffix = Uuid::new_v4().simple().to_string();
        let mut cfg: Config = serde_json::from_value(json!({
            "mongodb_uri": "mongodb://127.0.0.1:27017",
            "jwt_secret": "product-isolation-loopback-secret-not-for-production",
            "decart_api_key": "not-used",
            "rust_env": "test"
        }))
        .expect("minimal loopback configuration deserializes");
        cfg.mongodb_uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI")
            .expect("set LIVEMORPH_TEST_MONGODB_URI to a disposable/local MongoDB");
        cfg.mongodb_db = format!("product_iso_{label}_{suffix}");
        cfg.mongodb_db_secondary = format!("product_iso_{label}_sec_{suffix}");
        cfg.secondary_product_id = CUSTOM_SECONDARY_ID.into();
        cfg.seed_starter_catalog = false;
        // Manual orders are local-only and let the wrong-product regression
        // prove that no sibling order was paid/provisioned.
        cfg.allow_manual_payments = true;
        let db = Db::connect(&cfg)
            .await
            .expect("isolated loopback MongoDB databases must connect");
        Self { db, cfg }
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

    fn refresh_tokens(&self, product: ProductId) -> mongodb::Collection<mongodb::bson::Document> {
        match product {
            ProductId::LiveMorph => self.db.refresh_tokens(),
            ProductId::Secondary => self.db.refresh_tokens_secondary(),
        }
    }

    async fn insert_user(&self, product: ProductId, credit_balance: f64) -> User {
        let mut user = User::new(
            format!("{SHARED_USER_ID}-{}@loopback.test", product.as_str()),
            Some(format!("{} Loopback", product.as_str())),
            0.0,
        );
        user.id = SHARED_USER_ID.into();
        user.product = product.as_str().into();
        user.credit_balance = credit_balance;
        self.users(product)
            .insert_one(&user)
            .await
            .expect("insert loopback user");
        user
    }

    async fn insert_refresh(&self, product: ProductId, token: &str) {
        self.refresh_tokens(product)
            .insert_one(doc! {
                "_id": new_id(),
                "user_id": SHARED_USER_ID,
                "token_hash": hash_token(token),
                "created_at": Utc::now(),
            })
            .await
            .expect("insert refresh token");
    }

    async fn refresh_count(&self, product: ProductId) -> u64 {
        self.refresh_tokens(product)
            .count_documents(doc! { "user_id": SHARED_USER_ID })
            .await
            .expect("count refresh tokens")
    }

    async fn refresh_hash_count(&self, product: ProductId, token: &str) -> u64 {
        self.refresh_tokens(product)
            .count_documents(doc! { "token_hash": hash_token(token) })
            .await
            .expect("count refresh token hash")
    }

    #[allow(clippy::too_many_arguments)]
    async fn insert_order(
        &self,
        storage: ProductId,
        id: &str,
        provider_ref: &str,
        provider: &str,
        status: &str,
        credits: f64,
        stale_legacy_product_field: bool,
    ) {
        let now = mongodb::bson::DateTime::from_chrono(Utc::now());
        let order = PaymentOrder {
            id: id.into(),
            user_id: SHARED_USER_ID.into(),
            // A stale legacy field must not override the authoritative store.
            product: if stale_legacy_product_field {
                "livemorph".into()
            } else {
                storage.as_str().into()
            },
            package_key: "basic".into(),
            credits,
            amount_usd: 5.0,
            amount_subunit: 750_000,
            currency: "NGN".into(),
            provider: provider.into(),
            status: status.into(),
            provider_ref: Some(provider_ref.into()),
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
            device_id: None,
            created_at: now,
            paid_at: None,
            claimed_at: None,
            provisioned_at: None,
            credit_applied: None,
            dev_mode: None,
        };
        self.orders(storage)
            .insert_one(&order)
            .await
            .expect("insert loopback order");
    }

    async fn order_status(&self, storage: ProductId, id: &str) -> String {
        self.orders(storage)
            .find_one(doc! { "_id": id })
            .await
            .expect("read loopback order")
            .expect("loopback order exists")
            .status
    }

    async fn user_balance(&self, storage: ProductId) -> f64 {
        self.users(storage)
            .find_one(doc! { "_id": SHARED_USER_ID })
            .await
            .expect("read loopback user")
            .expect("loopback user exists")
            .credit_balance
    }

    async fn cleanup(&self) {
        self.db.db.drop().await.expect("drop primary loopback DB");
        self.db
            .db_secondary
            .drop()
            .await
            .expect("drop secondary loopback DB");
    }
}

// Keep the OnceLock initialization in one tiny module so every test in this
// integration binary installs the same custom secondary wire id.
mod product_id {
    use super::{ProductId, CUSTOM_SECONDARY_ID};

    pub fn init_custom_secondary() {
        livemorph_backend::product::init_secondary_id(CUSTOM_SECONDARY_ID);
        assert_eq!(ProductId::Secondary.as_str(), CUSTOM_SECONDARY_ID);
    }
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated loopback MongoDB databases"]
async fn wrong_product_refresh_preserves_valid_tokens_in_both_directions_with_custom_secondary_id()
{
    let fixture = LoopbackFixture::new("refresh").await;
    let primary_user = fixture.insert_user(ProductId::LiveMorph, 11.0).await;
    let secondary_user = fixture.insert_user(ProductId::Secondary, 22.0).await;
    let primary_pair = issue_pair_for(
        &fixture.cfg,
        &primary_user.id,
        &primary_user.email,
        ProductId::LiveMorph.as_str(),
        primary_user.token_version,
    )
    .expect("issue primary pair");
    let secondary_pair = issue_pair_for(
        &fixture.cfg,
        &secondary_user.id,
        &secondary_user.email,
        CUSTOM_SECONDARY_ID,
        secondary_user.token_version,
    )
    .expect("issue custom-secondary pair");

    fixture
        .insert_refresh(ProductId::LiveMorph, &primary_pair.refresh_token)
        .await;
    fixture
        .insert_refresh(ProductId::Secondary, &secondary_pair.refresh_token)
        .await;
    // A second session detects any erroneous reuse-revocation delete_many.
    fixture
        .insert_refresh(ProductId::LiveMorph, "primary-sentinel-session")
        .await;
    fixture
        .insert_refresh(ProductId::Secondary, "secondary-sentinel-session")
        .await;

    let cfg = Arc::new(fixture.cfg.clone());
    let app = test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::auth::configure_public)),
    )
    .await;

    // LiveMorph token presented as the custom secondary product: reject and
    // preserve both the presented token and the unrelated session.
    let wrong = test::TestRequest::post()
        .uri("/api/v1/auth/refresh")
        .insert_header(("X-Frontend-Id", CUSTOM_SECONDARY_ID))
        .set_json(json!({ "refresh_token": primary_pair.refresh_token }))
        .to_request();
    assert_eq!(
        test::call_service(&app, wrong).await.status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(fixture.refresh_count(ProductId::LiveMorph).await, 2);
    assert_eq!(
        fixture
            .refresh_hash_count(ProductId::LiveMorph, &primary_pair.refresh_token)
            .await,
        1
    );

    let correct = test::TestRequest::post()
        .uri("/api/v1/auth/refresh")
        .insert_header(("X-Frontend-Id", "livemorph"))
        .set_json(json!({ "refresh_token": primary_pair.refresh_token }))
        .to_request();
    let response = test::call_service(&app, correct).await;
    assert_eq!(response.status(), StatusCode::OK);
    let rotated: Value = test::read_body_json(response).await;
    let rotated_primary = rotated["refresh_token"].as_str().unwrap();
    assert_eq!(
        decode_refresh(&fixture.cfg, rotated_primary)
            .unwrap()
            .aud
            .as_deref(),
        Some("livemorph")
    );
    assert_eq!(
        fixture
            .refresh_hash_count(ProductId::LiveMorph, &primary_pair.refresh_token)
            .await,
        0
    );
    assert_eq!(
        fixture
            .refresh_hash_count(ProductId::LiveMorph, rotated_primary)
            .await,
        1
    );
    assert_eq!(fixture.refresh_count(ProductId::LiveMorph).await, 2);

    // Reverse direction: custom-secondary token presented as LiveMorph must
    // likewise remain usable by its legitimate product request.
    let wrong = test::TestRequest::post()
        .uri("/api/v1/auth/refresh")
        .insert_header(("X-Frontend-Id", "livemorph"))
        .set_json(json!({ "refresh_token": secondary_pair.refresh_token }))
        .to_request();
    assert_eq!(
        test::call_service(&app, wrong).await.status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(fixture.refresh_count(ProductId::Secondary).await, 2);
    assert_eq!(
        fixture
            .refresh_hash_count(ProductId::Secondary, &secondary_pair.refresh_token)
            .await,
        1
    );

    let correct = test::TestRequest::post()
        .uri("/api/v1/auth/refresh")
        .insert_header(("X-Frontend-Id", CUSTOM_SECONDARY_ID))
        .set_json(json!({ "refresh_token": secondary_pair.refresh_token }))
        .to_request();
    let response = test::call_service(&app, correct).await;
    assert_eq!(response.status(), StatusCode::OK);
    let rotated: Value = test::read_body_json(response).await;
    let rotated_secondary = rotated["refresh_token"].as_str().unwrap();
    assert_eq!(
        decode_refresh(&fixture.cfg, rotated_secondary)
            .unwrap()
            .aud
            .as_deref(),
        Some(CUSTOM_SECONDARY_ID)
    );
    assert_eq!(
        fixture
            .refresh_hash_count(ProductId::Secondary, &secondary_pair.refresh_token)
            .await,
        0
    );
    assert_eq!(
        fixture
            .refresh_hash_count(ProductId::Secondary, rotated_secondary)
            .await,
        1
    );
    assert_eq!(fixture.refresh_count(ProductId::Secondary).await, 2);

    let replay = test::TestRequest::post()
        .uri("/api/v1/auth/refresh")
        .insert_header(("X-Frontend-Id", "livemorph"))
        .set_json(json!({ "refresh_token": primary_pair.refresh_token }))
        .to_request();
    assert_eq!(
        test::call_service(&app, replay).await.status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(fixture.refresh_count(ProductId::LiveMorph).await, 0);
    assert_eq!(fixture.refresh_count(ProductId::Secondary).await, 2);
    assert_eq!(
        fixture
            .refresh_hash_count(ProductId::Secondary, rotated_secondary)
            .await,
        1
    );

    // Legacy tokens have no audience, so the storage check itself must happen
    // before deletion. This direction exercises that pre-claim lookup path.
    let now = Utc::now();
    let legacy_token = encode(
        &Header::new(Algorithm::HS256),
        &Claims {
            sub: secondary_user.id.clone(),
            email: secondary_user.email.clone(),
            typ: "refresh".into(),
            iss: fixture.cfg.jwt_issuer.clone(),
            exp: (now + chrono::Duration::hours(1)).timestamp(),
            iat: now.timestamp(),
            jti: Uuid::new_v4().to_string(),
            aud: None,
            ver: secondary_user.token_version,
        },
        &EncodingKey::from_secret(fixture.cfg.jwt_secret.as_bytes()),
    )
    .expect("issue legacy aud-less refresh token");
    fixture
        .insert_refresh(ProductId::Secondary, &legacy_token)
        .await;
    let wrong = test::TestRequest::post()
        .uri("/api/v1/auth/refresh")
        .insert_header(("X-Frontend-Id", "livemorph"))
        .set_json(json!({ "refresh_token": &legacy_token }))
        .to_request();
    assert_eq!(
        test::call_service(&app, wrong).await.status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(fixture.refresh_count(ProductId::Secondary).await, 3);
    assert_eq!(
        fixture
            .refresh_hash_count(ProductId::Secondary, &legacy_token)
            .await,
        1
    );
    let correct = test::TestRequest::post()
        .uri("/api/v1/auth/refresh")
        .insert_header(("X-Frontend-Id", CUSTOM_SECONDARY_ID))
        .set_json(json!({ "refresh_token": &legacy_token }))
        .to_request();
    let response = test::call_service(&app, correct).await;
    assert_eq!(response.status(), StatusCode::OK);
    let rotated: Value = test::read_body_json(response).await;
    assert_eq!(
        decode_refresh(&fixture.cfg, rotated["refresh_token"].as_str().unwrap())
            .unwrap()
            .aud
            .as_deref(),
        Some(CUSTOM_SECONDARY_ID)
    );
    assert_eq!(fixture.refresh_count(ProductId::Secondary).await, 3);
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated loopback MongoDB databases"]
async fn verify_status_and_cancel_never_cross_stores_when_user_and_order_ids_collide() {
    let fixture = LoopbackFixture::new("payments").await;
    let primary_user = fixture.insert_user(ProductId::LiveMorph, 101.0).await;
    let secondary_user = fixture.insert_user(ProductId::Secondary, 202.0).await;
    let primary_access = issue_pair_for(
        &fixture.cfg,
        &primary_user.id,
        &primary_user.email,
        "livemorph",
        primary_user.token_version,
    )
    .unwrap()
    .access_token;
    let secondary_access = issue_pair_for(
        &fixture.cfg,
        &secondary_user.id,
        &secondary_user.email,
        CUSTOM_SECONDARY_ID,
        secondary_user.token_version,
    )
    .unwrap()
    .access_token;

    // Every id and provider_ref below exists in BOTH DBs for the SAME user id.
    // Secondary rows deliberately carry the legacy primary product field.
    for (storage, verify_credits, status_credits, cancel_credits) in [
        (ProductId::LiveMorph, 11.0, 33.0, 55.0),
        (ProductId::Secondary, 22.0, 44.0, 66.0),
    ] {
        let stale = storage == ProductId::Secondary;
        fixture
            .insert_order(
                storage,
                "verify-shared",
                "verify-ref-shared",
                "paystack",
                "provisioned",
                verify_credits,
                stale,
            )
            .await;
        fixture
            .insert_order(
                storage,
                "status-shared",
                "status-ref-shared",
                "paystack",
                "provisioned",
                status_credits,
                stale,
            )
            .await;
        fixture
            .insert_order(
                storage,
                "cancel-shared",
                "cancel-ref-shared",
                "paystack",
                "pending",
                cancel_credits,
                stale,
            )
            .await;
    }

    let cfg = Arc::new(fixture.cfg.clone());
    let app = test::init_service(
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

    let verify_request =
        |product: &'static str, access: &str, id: &str, reference: Option<&str>| {
            test::TestRequest::post()
                .uri("/api/v1/payments/orders/verify")
                .insert_header(("X-Frontend-Id", product))
                .insert_header(("Authorization", format!("Bearer {access}")))
                .set_json(json!({ "order_id": id, "reference": reference }))
                .to_request()
        };
    let status_request = |product: &'static str, access: &str, id_or_reference: &str| {
        test::TestRequest::get()
            .uri(&format!("/api/v1/payments/orders/{id_or_reference}"))
            .insert_header(("X-Frontend-Id", product))
            .insert_header(("Authorization", format!("Bearer {access}")))
            .to_request()
    };
    let cancel_request = |product: &'static str, access: &str, id: &str| {
        test::TestRequest::post()
            .uri("/api/v1/payments/orders/cancel")
            .insert_header(("X-Frontend-Id", product))
            .insert_header(("Authorization", format!("Bearer {access}")))
            .set_json(json!({ "order_id": id }))
            .to_request()
    };

    // Colliding rows: secondary must not inherit the old primary-first result,
    // and primary must independently retain its own values.
    let response = test::call_service(
        &app,
        verify_request(
            CUSTOM_SECONDARY_ID,
            &secondary_access,
            "verify-shared",
            None,
        ),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = test::read_body_json(response).await;
    assert_eq!(body["credits"].as_f64(), Some(22.0));
    assert_eq!(body["balance"]["credit_balance"].as_f64(), Some(202.0));
    assert_eq!(
        body["balance"]["product"].as_str(),
        Some(CUSTOM_SECONDARY_ID)
    );

    let response = test::call_service(
        &app,
        verify_request("livemorph", &primary_access, "verify-shared", None),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = test::read_body_json(response).await;
    assert_eq!(body["credits"].as_f64(), Some(11.0));
    assert_eq!(body["balance"]["credit_balance"].as_f64(), Some(101.0));

    // Exercise status's provider_ref fallback with the same collision.
    let response = test::call_service(
        &app,
        status_request(CUSTOM_SECONDARY_ID, &secondary_access, "status-ref-shared"),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = test::read_body_json(response).await;
    assert_eq!(body["order_id"].as_str(), Some("status-shared"));
    assert_eq!(body["credits"].as_f64(), Some(44.0));
    assert_eq!(body["balance"]["credit_balance"].as_f64(), Some(202.0));

    let response = test::call_service(
        &app,
        status_request("livemorph", &primary_access, "status-shared"),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = test::read_body_json(response).await;
    assert_eq!(body["credits"].as_f64(), Some(33.0));
    assert_eq!(body["balance"]["credit_balance"].as_f64(), Some(101.0));

    let response = test::call_service(
        &app,
        cancel_request(CUSTOM_SECONDARY_ID, &secondary_access, "cancel-shared"),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        fixture
            .order_status(ProductId::Secondary, "cancel-shared")
            .await,
        "cancelled"
    );
    assert_eq!(
        fixture
            .order_status(ProductId::LiveMorph, "cancel-shared")
            .await,
        "pending"
    );

    let response = test::call_service(
        &app,
        cancel_request("livemorph", &primary_access, "cancel-shared"),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        fixture
            .order_status(ProductId::LiveMorph, "cancel-shared")
            .await,
        "cancelled"
    );

    // Opposite-store-only rows must be invisible in both directions. Pending
    // manual verification rows prove that a wrong lookup cannot provision;
    // provisioned status rows prove that no balance/details are exposed.
    for (storage, id, reference, status, provider) in [
        (
            ProductId::LiveMorph,
            "primary-only-verify",
            "primary-only-verify-ref",
            "pending",
            "manual",
        ),
        (
            ProductId::Secondary,
            "secondary-only-verify",
            "secondary-only-verify-ref",
            "pending",
            "manual",
        ),
        (
            ProductId::LiveMorph,
            "primary-only-status",
            "primary-only-status-ref",
            "provisioned",
            "paystack",
        ),
        (
            ProductId::Secondary,
            "secondary-only-status",
            "secondary-only-status-ref",
            "provisioned",
            "paystack",
        ),
        (
            ProductId::LiveMorph,
            "primary-only-cancel",
            "primary-only-cancel-ref",
            "pending",
            "paystack",
        ),
        (
            ProductId::Secondary,
            "secondary-only-cancel",
            "secondary-only-cancel-ref",
            "pending",
            "paystack",
        ),
    ] {
        fixture
            .insert_order(
                storage,
                id,
                reference,
                provider,
                status,
                999.0,
                storage == ProductId::Secondary,
            )
            .await;
    }

    for (request_product, access, reference) in [
        (
            CUSTOM_SECONDARY_ID,
            &secondary_access,
            "primary-only-verify-ref",
        ),
        ("livemorph", &primary_access, "secondary-only-verify-ref"),
    ] {
        let response = test::call_service(
            &app,
            verify_request(
                request_product,
                access,
                "absent-in-request-store",
                Some(reference),
            ),
        )
        .await;
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
    }
    assert_eq!(
        fixture
            .order_status(ProductId::LiveMorph, "primary-only-verify")
            .await,
        "pending"
    );
    assert_eq!(
        fixture
            .order_status(ProductId::Secondary, "secondary-only-verify")
            .await,
        "pending"
    );
    assert_eq!(fixture.user_balance(ProductId::LiveMorph).await, 101.0);
    assert_eq!(fixture.user_balance(ProductId::Secondary).await, 202.0);

    for (request_product, access, reference) in [
        (
            CUSTOM_SECONDARY_ID,
            &secondary_access,
            "primary-only-status-ref",
        ),
        ("livemorph", &primary_access, "secondary-only-status-ref"),
    ] {
        let response =
            test::call_service(&app, status_request(request_product, access, reference)).await;
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
    }

    for (request_product, access, id) in [
        (
            CUSTOM_SECONDARY_ID,
            &secondary_access,
            "primary-only-cancel",
        ),
        ("livemorph", &primary_access, "secondary-only-cancel"),
    ] {
        let response = test::call_service(&app, cancel_request(request_product, access, id)).await;
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
    }
    assert_eq!(
        fixture
            .order_status(ProductId::LiveMorph, "primary-only-cancel")
            .await,
        "pending"
    );
    assert_eq!(
        fixture
            .order_status(ProductId::Secondary, "secondary-only-cancel")
            .await,
        "pending"
    );

    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated loopback MongoDB databases"]
async fn null_device_id_binds_on_password_login() {
    let fixture = LoopbackFixture::new("device-bind").await;
    let email = format!("device-{}@loopback.test", Uuid::new_v4().simple());
    let password = "DevicePass123!";
    fixture
        .db
        .db
        .collection::<mongodb::bson::Document>("users")
        .insert_one(doc! {
            "_id": new_id(),
            "email": &email,
            "password_hash": livemorph_backend::auth::hash_password(password).expect("hash login password"),
            "credit_balance": 100.0,
            "bonus_balance": 0.0,
            "is_active": true,
            "token_version": 0_i64,
            "device_id": null,
            "product": "livemorph",
            "created_at": Utc::now(),
            "updated_at": Utc::now(),
        })
        .await
        .expect("insert user with null device id");
    let cfg = Arc::new(fixture.cfg.clone());
    let app = test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::auth::configure_public)),
    )
    .await;
    let response = test::call_service(
        &app,
        test::TestRequest::post()
            .uri("/api/v1/auth/login")
            .insert_header(("X-Frontend-Id", "livemorph"))
            .set_json(json!({
                "email": email,
                "password": password,
                "device_id": "loopback-device-1",
            }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let user = fixture
        .db
        .users()
        .find_one(doc! { "email": &email })
        .await
        .expect("read bound user")
        .expect("bound user exists");
    assert_eq!(user.device_id.as_deref(), Some("loopback-device-1"));
    fixture.cleanup().await;
}
