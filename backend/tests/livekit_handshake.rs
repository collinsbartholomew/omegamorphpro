use std::sync::Arc;

use actix_web::{http::StatusCode, test, web, App};
use livemorph_backend::auth::{issue_pair_for, middleware::JwtAuth};
use livemorph_backend::config::Config;
use livemorph_backend::db::Db;
use livemorph_backend::models::User;
use livemorph_backend::product::ProductId;
use livemorph_backend::realtime::claim_livekit_handshake;
use livemorph_backend::routes;
use mongodb::bson::doc;
use serde_json::{json, Value};
use uuid::Uuid;

struct Fixture {
    db: Db,
    cfg: Config,
}

impl Fixture {
    async fn new() -> Self {
        let suffix = Uuid::new_v4().simple().to_string();
        let mut cfg: Config = serde_json::from_value(json!({
            "mongodb_uri": "mongodb://127.0.0.1:27017",
            "jwt_secret": "livekit-loopback-secret-not-for-production",
            "decart_api_key": "not-used",
            "rust_env": "test"
        }))
        .expect("test config");
        cfg.mongodb_uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI")
            .expect("set LIVEMORPH_TEST_MONGODB_URI to an isolated MongoDB");
        cfg.mongodb_db = format!("livekit_primary_{suffix}");
        cfg.mongodb_db_secondary = format!("livekit_secondary_{suffix}");
        cfg.secondary_product_id = "secondary".into();
        cfg.public_base_url = "http://127.0.0.1:3877".into();
        cfg.seed_starter_catalog = false;
        let db = Db::connect(&cfg).await.expect("isolated MongoDB connects");
        Self { db, cfg }
    }

    async fn insert_user(&self) -> User {
        let mut user = User::new(
            "livekit@example.test".into(),
            Some("LiveKit Test".into()),
            0.0,
        );
        user.id = "livekit-user".into();
        user.product = "secondary".into();
        user.credit_balance = 1000.0;
        self.db
            .users_secondary()
            .insert_one(&user)
            .await
            .expect("insert user");
        user
    }

    fn app_config(&self) -> Arc<Config> {
        Arc::new(self.cfg.clone())
    }

    async fn start_intent(&self, user: &User, reconnect: Option<&str>) -> (String, String) {
        let cfg = self.app_config();
        let pair = issue_pair_for(
            &self.cfg,
            &user.id,
            &user.email,
            "secondary",
            user.token_version,
        )
        .expect("issue token pair");
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(self.db.clone()))
                .app_data(web::Data::new(cfg.clone()))
                .wrap(JwtAuth {
                    config: cfg,
                    db: self.db.clone(),
                })
                .service(web::scope("/api/v1").configure(routes::streaming::configure)),
        )
        .await;
        let mut payload = json!({"model": "lucy-2.1", "tier": "standard"});
        if let Some(intent_id) = reconnect {
            payload["session_id"] = json!(intent_id);
        }
        let request = test::TestRequest::post()
            .uri("/api/v1/streaming/session-start")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {}", pair.access_token)))
            .set_json(payload)
            .to_request();
        let response = test::call_service(&app, request).await;
        assert_eq!(response.status(), StatusCode::OK);
        let body: Value = test::read_body_json(response).await;
        assert_eq!(
            body["realtime_base_url"].as_str(),
            Some("ws://127.0.0.1:3877/api/v1/realtime")
        );
        let credential = body["api_key"]
            .as_str()
            .expect("handshake credential")
            .to_string();
        assert!(credential.len() >= 64);
        let session_id = body["session_id"].as_str().expect("intent id").to_string();
        let row = self
            .db
            .sessions_secondary()
            .find_one(doc! { "_id": &session_id })
            .await
            .expect("read intent")
            .expect("intent exists");
        assert!(row.get_str("handshake_token_hash").is_ok());
        assert!(!format!("{row:?}").contains(&credential));
        (credential, session_id)
    }

    async fn cleanup(&self) {
        self.db.db.drop().await.expect("drop primary test DB");
        self.db
            .db_secondary
            .drop()
            .await
            .expect("drop secondary test DB");
    }
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn livekit_handshake_is_single_use_scoped_and_expiring() {
    let fixture = Fixture::new().await;
    let user = fixture.insert_user().await;
    let (credential, intent_id) = fixture.start_intent(&user, None).await;
    let claimed = claim_livekit_handshake(&fixture.db, &credential, Some("lucy-2.1"))
        .await
        .expect("first claim succeeds");
    assert_eq!(claimed.user_id, user.id);
    assert_eq!(claimed.product, ProductId::Secondary);
    assert_eq!(claimed.intent_id, intent_id);
    assert_eq!(claimed.token_version, user.token_version);
    assert!(
        claim_livekit_handshake(&fixture.db, &credential, Some("lucy-2.1"))
            .await
            .is_err()
    );

    let (wrong_model, wrong_model_intent) = fixture.start_intent(&user, None).await;
    assert!(
        claim_livekit_handshake(&fixture.db, &wrong_model, Some("lucy-2.5"))
            .await
            .is_err()
    );
    let claimed = claim_livekit_handshake(&fixture.db, &wrong_model, Some("lucy-2.1"))
        .await
        .expect("model mismatch does not consume the credential");
    assert_eq!(claimed.intent_id, wrong_model_intent);

    let (rotated, rotated_intent) = fixture.start_intent(&user, Some(&wrong_model_intent)).await;
    assert_eq!(rotated_intent, wrong_model_intent);
    let claimed = claim_livekit_handshake(&fixture.db, &rotated, Some("lucy-2.1"))
        .await
        .expect("rotated credential keeps the same intent");
    assert_eq!(claimed.intent_id, wrong_model_intent);

    let (expired, expired_intent) = fixture.start_intent(&user, None).await;
    fixture
        .db
        .sessions_secondary()
        .update_one(
            doc! { "_id": expired_intent },
            doc! { "$set": { "handshake_expires_at": chrono::Utc::now() - chrono::Duration::seconds(1) } },
        )
        .await
        .expect("expire credential");
    assert!(
        claim_livekit_handshake(&fixture.db, &expired, Some("lucy-2.1"))
            .await
            .is_err()
    );
    fixture.cleanup().await;
}
