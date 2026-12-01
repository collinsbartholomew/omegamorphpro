//! Focused execution regressions for auth/realtime remediations.
//!
//! These tests use random isolated MongoDB databases and local Actix handlers;
//! they never contact Google, Decart, or a payment provider. Run explicitly:
//!
//! LIVEMORPH_TEST_MONGODB_URI=mongodb://127.0.0.1:27017 \
//!   cargo test --test auth_realtime_remediations -- --ignored --test-threads=1

use std::sync::Arc;

use actix_web::{http::StatusCode, middleware::Logger, test, web, App, HttpServer, ResponseError};
use chrono::Utc;
use futures_util::{future::join_all, SinkExt, StreamExt};
use livemorph_backend::auth::{issue_pair_for, middleware::JwtAuth};
use livemorph_backend::config::Config;
use livemorph_backend::db::Db;
use livemorph_backend::models::{AccessKey, User};
use livemorph_backend::product::ProductId;
use livemorph_backend::realtime::{claim_livekit_handshake, note_upstream_generation, ProxyTasks};
use livemorph_backend::routes;
use livemorph_backend::routes::auth::{
    hash_token, upsert_google_user, upsert_google_user_with_barrier_for_test,
};
use mongodb::bson::{doc, Document};
use serde_json::json;
use uuid::Uuid;

struct Fixture {
    db: Db,
    cfg: Config,
}

impl Fixture {
    async fn new(label: &str) -> Self {
        let suffix = Uuid::new_v4().simple().to_string();
        let mut cfg: Config = serde_json::from_value(json!({
            "mongodb_uri": "mongodb://127.0.0.1:27017",
            "jwt_secret": "auth-realtime-remediation-secret-not-for-production",
            "decart_api_key": "not-used",
            "rust_env": "test"
        }))
        .expect("test config deserializes");
        cfg.mongodb_uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI")
            .expect("set LIVEMORPH_TEST_MONGODB_URI to an isolated MongoDB");
        cfg.mongodb_db = format!("ar_{label}_p_{suffix}");
        cfg.mongodb_db_secondary = format!("ar_{label}_s_{suffix}");
        cfg.secondary_product_id = "secondary".into();
        cfg.public_base_url = "http://127.0.0.1:3877".into();
        cfg.seed_starter_catalog = false;
        let db = Db::connect(&cfg).await.expect("isolated MongoDB connects");
        Self { db, cfg }
    }

    fn users(&self) -> mongodb::Collection<User> {
        self.db.users_secondary()
    }

    fn sessions(&self) -> mongodb::Collection<Document> {
        self.db.sessions_secondary()
    }

    async fn insert_user(&self, email: &str) -> User {
        let mut user = User::new(email.into(), Some("Regression User".into()), 0.0);
        user.product = "secondary".into();
        user.credit_balance = 100.0;
        self.users().insert_one(&user).await.expect("insert user");
        user
    }

    fn access_token(&self, user: &User) -> String {
        issue_pair_for(
            &self.cfg,
            &user.id,
            &user.email,
            "secondary",
            user.token_version,
        )
        .expect("issue access token")
        .access_token
    }

    async fn insert_intent(&self, user: &User, credential: &str) -> String {
        let id = Uuid::new_v4().simple().to_string();
        self.sessions()
            .insert_one(doc! {
                "_id": &id,
                "user_id": &user.id,
                "model": "lucy-2.1",
                "tier": "standard",
                "status": "live",
                "product": "secondary",
                "handshake_token_hash": hash_token(credential),
                "handshake_expires_at": Utc::now() + chrono::Duration::seconds(300),
                "started_at": Utc::now(),
            })
            .await
            .expect("insert LiveKit intent");
        id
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

#[derive(Clone, Default)]
struct SharedLogs(Arc<std::sync::Mutex<Vec<u8>>>);

struct SharedLogWriter(Arc<std::sync::Mutex<Vec<u8>>>);

impl std::io::Write for SharedLogWriter {
    fn write(&mut self, buffer: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(buffer);
        Ok(buffer.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for SharedLogs {
    type Writer = SharedLogWriter;

    fn make_writer(&'a self) -> Self::Writer {
        SharedLogWriter(self.0.clone())
    }
}

impl SharedLogs {
    fn clear_and_install(&self) {
        self.0.lock().unwrap().clear();
        let _ = tracing_subscriber::fmt()
            .with_ansi(false)
            .with_max_level(tracing::Level::INFO)
            .with_writer(self.clone())
            .try_init();
    }

    fn text(&self) -> String {
        String::from_utf8_lossy(&self.0.lock().unwrap()).into_owned()
    }
}

struct OperatorFlag;

impl OperatorFlag {
    fn unavailable() -> Self {
        std::env::set_var("STREAMING_UNAVAILABLE", "1");
        Self
    }
}

impl Drop for OperatorFlag {
    fn drop(&mut self) {
        std::env::remove_var("STREAMING_UNAVAILABLE");
    }
}

fn peer(last_octet: u8) -> std::net::SocketAddr {
    std::net::SocketAddr::from(([10, 240, 0, last_octet], 31_337))
}

struct WireServer {
    address: std::net::SocketAddr,
    handle: actix_web::dev::ServerHandle,
    task: tokio::task::JoinHandle<std::io::Result<()>>,
    tasks: web::Data<ProxyTasks>,
}

impl WireServer {
    async fn stop(self) {
        tokio::time::timeout(std::time::Duration::from_secs(5), self.tasks.close_all())
            .await
            .expect("proxy tasks stop");
        tokio::time::timeout(std::time::Duration::from_secs(5), self.handle.stop(true))
            .await
            .expect("HTTP server stops");
        tokio::time::timeout(std::time::Duration::from_secs(5), self.task)
            .await
            .expect("HTTP server task joined")
            .unwrap()
            .unwrap();
    }
}

fn start_wire_server(
    fixture: &Fixture,
    cfg: Config,
    tasks: web::Data<ProxyTasks>,
) -> WireServer {
    let cfg = Arc::new(cfg);
    let db = fixture.db.clone();
    let server = HttpServer::new({
        let tasks = tasks.clone();
        move || {
            App::new()
                .app_data(web::Data::new(db.clone()))
                .app_data(web::Data::new(cfg.clone()))
                .app_data(tasks.clone())
                .wrap(Logger::new(r#"%a "%m %U" %s %b "%{User-Agent}i" %T"#))
                .service(web::scope("/api/v1").configure(routes::realtime::configure))
        }
    })
    .bind(("127.0.0.1", 0))
    .unwrap();
    let address = server.addrs()[0];
    let server = server.run();
    let handle = server.handle();
    let task = actix_web::rt::spawn(server);
    WireServer {
        address,
        handle,
        task,
        tasks,
    }
}

async fn spawn_strict_upstream(
    connections: usize,
    flood_client: bool,
    hold_open: bool,
) -> (std::net::SocketAddr, tokio::task::JoinHandle<()>) {
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
    let address = listener.local_addr().unwrap();
    let task = tokio::spawn(async move {
        for connection in 0..connections {
            let (socket, _) = listener.accept().await.unwrap();
            let mut socket = tokio_tungstenite::accept_async(socket).await.unwrap();
            let join = tokio::time::timeout(
                std::time::Duration::from_secs(5),
                socket.next(),
            )
            .await
            .expect("client must send livekit_join")
            .expect("join frame")
            .expect("valid join frame");
            let join: serde_json::Value = serde_json::from_str(join.to_text().unwrap()).unwrap();
            assert_eq!(join["type"], "livekit_join");
            socket
                .send(tokio_tungstenite::tungstenite::Message::Text(
                    json!({
                        "type": "livekit_room_info",
                        "session_id": format!("decart-room-{connection}"),
                        "room_name": format!("room-{connection}"),
                        "livekit_url": "ws://127.0.0.1:39000",
                        "token": "not-a-real-room-token"
                    })
                    .to_string()
                    .into(),
                ))
                .await
                .unwrap();
            if flood_client {
                let payload = "x".repeat(512 * 1024);
                for _ in 0..48 {
                    socket
                        .send(tokio_tungstenite::tungstenite::Message::Text(
                            payload.clone().into(),
                        ))
                        .await
                        .unwrap();
                }
            }
            if flood_client || hold_open {
                // Cleanup must not depend on a convenient upstream close.
                let _ = tokio::time::timeout(
                    std::time::Duration::from_secs(20),
                    socket.next(),
                )
                .await;
            } else {
                let _ = socket.close(None).await;
            }
        }
    });
    (address, task)
}

fn numeric_field(document: &Document, field: &str) -> i64 {
    match document.get(field) {
        Some(bson::Bson::Int32(value)) => i64::from(*value),
        Some(bson::Bson::Int64(value)) => *value,
        _ => 0,
    }
}

async fn websocket_handshake_error(uri: &str) -> u16 {
    match tokio_tungstenite::connect_async(uri).await {
        Err(tokio_tungstenite::tungstenite::Error::Http(response)) => {
            response.status().as_u16()
        }
        Err(error) => panic!("unexpected WebSocket error: {error}"),
        Ok(_) => panic!("handshake unexpectedly upgraded"),
    }
}

async fn wait_for_stop_ack(fixture: &Fixture, user_id: &str, ws_id: &str) {
    tokio::time::timeout(std::time::Duration::from_secs(7), async {
        loop {
            let row = fixture
                .sessions()
                .find_one(doc! { "_id": ws_id, "user_id": user_id })
                .await
                .unwrap()
                .unwrap();
            let user = fixture
                .db
                .db_secondary
                .collection::<Document>("users")
                .find_one(doc! { "_id": user_id })
                .await
                .unwrap()
                .unwrap();
            if !row.get_bool("stop_pending").unwrap_or(false)
                && user
                    .get_array("stopping_session_ids")
                    .map(|ids| ids.is_empty())
                    .unwrap_or(true)
            {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
    })
    .await
    .expect("proxy acknowledges pending stop");
}

async fn join_and_read_room_info(
    socket: &mut tokio_tungstenite::WebSocketStream<
        tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
    >,
) {
    socket
        .send(tokio_tungstenite::tungstenite::Message::Text(
            json!({ "type": "livekit_join" }).to_string().into(),
        ))
        .await
        .unwrap();
    let room = tokio::time::timeout(std::time::Duration::from_secs(5), socket.next())
        .await
        .expect("room info bounded")
        .expect("room info frame")
        .expect("valid room info frame");
    let room: serde_json::Value = serde_json::from_str(room.to_text().unwrap()).unwrap();
    assert_eq!(room["type"], "livekit_room_info");
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn google_updates_preserve_unowned_fields_and_duplicate_emails_do_not_merge_accounts() {
    let fixture = Fixture::new("oauth").await;
    let mut subject = fixture.insert_user("subject-old@example.test").await;
    subject.google_sub = Some("google-subject-1".into());
    fixture
        .users()
        .replace_one(doc! { "_id": &subject.id }, &subject)
        .await
        .unwrap();
    fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .update_one(
            doc! { "_id": &subject.id },
            doc! { "$set": { "concurrent_extension": { "claim": "keep-me" } } },
        )
        .await
        .unwrap();
    let other = fixture.insert_user("occupied@example.test").await;

    let returned = upsert_google_user(
        &fixture.db,
        &fixture.cfg,
        ProductId::Secondary,
        "occupied@example.test",
        "google-subject-1",
        Some("New Google Name".into()),
    )
    .await
    .expect("duplicate changed email must not become a 500");
    assert_eq!(returned.id, subject.id);
    assert_eq!(returned.email, "subject-old@example.test");

    let raw = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &subject.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        raw.get_document("concurrent_extension")
            .unwrap()
            .get_str("claim")
            .unwrap(),
        "keep-me",
        "targeted update must not replace fields absent from the User model"
    );
    assert_eq!(raw.get_f64("credit_balance").unwrap(), 100.0);
    assert!(raw.get("last_login_at").is_some());
    let other_after = fixture
        .users()
        .find_one(doc! { "_id": &other.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(other_after.email, "occupied@example.test");
    assert_eq!(other_after.google_sub, None);
    fixture.cleanup().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn concurrent_google_first_login_has_one_winner_without_duplicate_key_500() {
    let fixture = Fixture::new("oauthrace").await;
    let email = "oauth-race@example.test";
    let barrier = Arc::new(tokio::sync::Barrier::new(2));
    let first_barrier = barrier.clone();
    let second_barrier = barrier.clone();
    let (first, second) = tokio::join!(
        async {
            upsert_google_user_with_barrier_for_test(
                &fixture.db,
                &fixture.cfg,
                ProductId::Secondary,
                email,
                "same-google-subject",
                Some("First".into()),
                first_barrier.as_ref(),
            )
            .await
        },
        async {
            upsert_google_user_with_barrier_for_test(
                &fixture.db,
                &fixture.cfg,
                ProductId::Secondary,
                email,
                "same-google-subject",
                Some("Second".into()),
                second_barrier.as_ref(),
            )
            .await
        }
    );
    let first = first.expect("first concurrent callback succeeds");
    let second = second.expect("duplicate insert loser re-reads the winner");
    assert_eq!(first.id, second.id);
    assert_eq!(fixture.users().count_documents(doc! {}).await.unwrap(), 1);

    let conflict = upsert_google_user(
        &fixture.db,
        &fixture.cfg,
        ProductId::Secondary,
        email,
        "different-google-subject",
        None,
    )
    .await
    .expect_err("a distinct Google subject must not steal the linked account");
    assert_eq!(conflict.status_code(), StatusCode::CONFLICT);
    let stored = fixture.users().find_one(doc! {}).await.unwrap().unwrap();
    assert_eq!(stored.google_sub.as_deref(), Some("same-google-subject"));
    fixture.cleanup().await;
}
#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn secondary_account_deletion_purges_only_owned_access_keys() {
    let fixture = Fixture::new("delete").await;
    let user = fixture.insert_user("delete-me@example.test").await;
    let other = fixture.insert_user("keep-me@example.test").await;
    let mut owned = AccessKey::new("pro", 0.0);
    owned.user_id = user.id.clone();
    let mut unrelated = AccessKey::new("pro", 0.0);
    unrelated.user_id = other.id.clone();
    fixture
        .db
        .access_keys_secondary()
        .insert_many(vec![owned, unrelated])
        .await
        .unwrap();

    let cfg = Arc::new(fixture.cfg.clone());
    let app = test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::auth::configure_protected)),
    )
    .await;
    let response = test::call_service(
        &app,
        test::TestRequest::post()
            .uri("/api/v1/auth/delete_account")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header((
                "Authorization",
                format!("Bearer {}", fixture.access_token(&user)),
            ))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        fixture
            .db
            .access_keys_secondary()
            .count_documents(doc! { "user_id": &user.id })
            .await
            .unwrap(),
        0
    );
    assert_eq!(
        fixture
            .db
            .access_keys_secondary()
            .count_documents(doc! { "user_id": &other.id })
            .await
            .unwrap(),
        1
    );
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn concurrent_background_first_upserts_all_succeed_and_leave_one_row() {
    let fixture = Fixture::new("bg").await;
    let user = fixture.insert_user("background-race@example.test").await;
    let cfg = Arc::new(fixture.cfg.clone());
    let app = test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::streaming::configure)),
    )
    .await;
    let token = fixture.access_token(&user);
    let responses = join_all((0..24).map(|index| {
        let request = test::TestRequest::post()
            .uri("/api/v1/streaming/background-select")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {token}")))
            .set_json(json!({ "preset_id": if index % 2 == 0 { "studio" } else { "forest" } }))
            .to_request();
        test::call_service(&app, request)
    }))
    .await;
    for response in responses {
        assert_eq!(response.status(), StatusCode::OK);
    }
    assert_eq!(
        fixture
            .db
            .db_secondary
            .collection::<Document>("background_selections")
            .count_documents(doc! { "user_id": &user.id })
            .await
            .unwrap(),
        1
    );
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn operator_and_rate_limit_preflights_do_not_create_or_consume_credentials() {
    let fixture = Fixture::new("preflight").await;
    let user = fixture.insert_user("preflight@example.test").await;
    let cfg = Arc::new(fixture.cfg.clone());

    {
        let _operator = OperatorFlag::unavailable();
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(fixture.db.clone()))
                .app_data(web::Data::new(cfg.clone()))
                .wrap(JwtAuth {
                    config: cfg.clone(),
                    db: fixture.db.clone(),
                })
                .service(web::scope("/api/v1").configure(routes::streaming::configure)),
        )
        .await;
        let response = test::call_service(
            &app,
            test::TestRequest::post()
                .uri("/api/v1/streaming/session-start")
                .peer_addr(peer(1))
                .insert_header(("X-Frontend-Id", "secondary"))
                .insert_header((
                    "Authorization",
                    format!("Bearer {}", fixture.access_token(&user)),
                ))
                .set_json(json!({ "model": "lucy-2.1" }))
                .to_request(),
        )
        .await;
        assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);
        assert_eq!(fixture.sessions().count_documents(doc! {}).await.unwrap(), 0);
    }

    // Exhaust this unique peer's REST bucket. The handler must reject before it
    // generates a credential or inserts/revalidates an intent.
    let ip = peer(2).ip().to_string();
    for _ in 0..10 {
        assert!(livemorph_backend::auth::check_rate_limit(
            &ip,
            "session-start",
            10,
            60
        ));
    }
    let app = test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .wrap(JwtAuth {
                config: cfg.clone(),
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::streaming::configure)),
    )
    .await;
    let response = test::call_service(
        &app,
        test::TestRequest::post()
            .uri("/api/v1/streaming/session-start")
            .peer_addr(peer(2))
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header((
                "Authorization",
                format!("Bearer {}", fixture.access_token(&user)),
            ))
            .set_json(json!({ "model": "lucy-2.1" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(fixture.sessions().count_documents(doc! {}).await.unwrap(), 0);
    fixture.cleanup().await;
}

async fn realtime_response(
    fixture: &Fixture,
    credential: &str,
    request_peer: std::net::SocketAddr,
    production: bool,
    subprotocol: Option<String>,
) -> StatusCode {
    let mut cfg = fixture.cfg.clone();
    if production {
        cfg.rust_env = "production".into();
    }
    let cfg = Arc::new(cfg);
    let app = test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg))
            .wrap(Logger::new(r#"%a "%m %U" %s %b "%{User-Agent}i" %T"#))
            .service(web::scope("/api/v1").configure(routes::realtime::configure)),
    )
    .await;
    // Exact ordering and final SDK user_agent parameter emitted by Decart C++
    // 0.3.3 buildStreamUrl() + SignalingChannel::openAndJoin().
    let sdk_user_agent = "decart-sdk-cpp%2F0.3.3%20%28linux%3B%20x64%29%20integration%2Flivemorph-qt";
    let uri = if production && subprotocol.is_some() {
        format!("/api/v1/realtime/v1/stream?model=lucy-2.1&user_agent={sdk_user_agent}")
    } else {
        format!("/api/v1/realtime/v1/stream?api_key={credential}&model=lucy-2.1&user_agent={sdk_user_agent}")
    };
    let mut request = test::TestRequest::get()
        .uri(&uri)
        .peer_addr(request_peer)
        .insert_header(("Connection", "Upgrade"))
        .insert_header(("Upgrade", "websocket"))
        .insert_header(("Sec-WebSocket-Version", "13"))
        .insert_header(("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ=="))
        .insert_header(("X-Frontend-Id", "secondary"));
    if let Some(protocols) = subprotocol {
        request = request.insert_header(("Sec-WebSocket-Protocol", protocols));
    }
    test::call_service(&app, request.to_request()).await.status()
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn decart_033_query_and_subprotocol_complete_real_websocket_upgrades() {
    let fixture = Fixture::new("wswire").await;
    let user = fixture.insert_user("ws-wire@example.test").await;
    let (upstream_addr, upstream_task) = spawn_strict_upstream(2, false, true).await;
    let mut cfg = fixture.cfg.clone();
    cfg.rust_env = "production".into();
    cfg.decart_signaling_url = format!("ws://{upstream_addr}/v1/stream");
    let server = start_wire_server(&fixture, cfg, web::Data::new(ProxyTasks::default()));

    use tokio_tungstenite::tungstenite::client::IntoClientRequest;
    let sdk_user_agent = "decart-sdk-cpp%2F0.3.3%20%28linux%3B%20x64%29%20integration%2Flivemorph-qt";
    for (credential, use_subprotocol) in [("f".repeat(64), false), ("1".repeat(64), true)] {
        let intent = fixture.insert_intent(&user, &credential).await;
        let uri = if use_subprotocol {
            format!("ws://{}/api/v1/realtime/v1/stream?model=lucy-2.1&user_agent={sdk_user_agent}", server.address)
        } else {
            format!("ws://{}/api/v1/realtime/v1/stream?api_key={credential}&model=lucy-2.1&user_agent={sdk_user_agent}", server.address)
        };
        if !use_subprotocol {
            let ordinary_get = uri.clone().replacen("ws://", "http://", 1);
            let response = reqwest::get(ordinary_get).await.unwrap();
            assert_eq!(response.status().as_u16(), 400);
            assert!(fixture
                .sessions()
                .find_one(doc! { "_id": &intent, "handshake_consumed_at": { "$exists": false } })
                .await
                .unwrap()
                .is_some(),
                "ordinary GET must not consume the one-time credential");
        }

        let mut request = uri.into_client_request().unwrap();
        if use_subprotocol {
            request.headers_mut().insert(
                "Sec-WebSocket-Protocol",
                format!("livekit, livemorph-auth.{credential}")
                    .parse()
                    .unwrap(),
            );
        }
        let (mut socket, response) = tokio::time::timeout(
            std::time::Duration::from_secs(5),
            tokio_tungstenite::connect_async(request),
        )
        .await
        .expect("WebSocket handshake bounded")
        .expect("production WebSocket upgrade succeeds after ordinary GET");
        assert_eq!(response.status().as_u16(), 101);
        if use_subprotocol {
            assert_eq!(
                response
                    .headers()
                    .get("Sec-WebSocket-Protocol")
                    .and_then(|value| value.to_str().ok()),
                Some("livekit")
            );
            assert!(!format!("{:?}", response.headers()).contains(&credential));
        }
        assert!(fixture
            .sessions()
            .find_one(doc! { "_id": &intent, "handshake_consumed_at": { "$exists": true } })
            .await
            .unwrap()
            .is_some());
        join_and_read_room_info(&mut socket).await;
        let linked_ws = fixture
            .sessions()
            .find_one(doc! { "intent_id": &intent, "user_id": &user.id })
            .await
            .unwrap()
            .expect("production WS row persists parent intent_id");
        assert_eq!(linked_ws.get_str("intent_id").unwrap(), intent);
        let _ = socket.close(None).await;
    }

    tokio::time::timeout(std::time::Duration::from_secs(5), upstream_task)
        .await
        .expect("both strict mock upstream connections completed")
        .unwrap();
    server.stop().await;
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn realtime_operator_and_ip_throttle_leave_one_time_credential_reusable() {
    let fixture = Fixture::new("wspreflight").await;
    let user = fixture.insert_user("ws-preflight@example.test").await;

    let operator_credential = "a".repeat(64);
    fixture.insert_intent(&user, &operator_credential).await;
    {
        let _operator = OperatorFlag::unavailable();
        assert_eq!(
            realtime_response(&fixture, &operator_credential, peer(3), false, None).await,
            StatusCode::SERVICE_UNAVAILABLE
        );
    }
    claim_livekit_handshake(&fixture.db, &operator_credential, Some("lucy-2.1"))
        .await
        .expect("operator rejection did not consume the credential");

    let limited_credential = "b".repeat(64);
    fixture.insert_intent(&user, &limited_credential).await;
    let ip = peer(4).ip().to_string();
    for _ in 0..40 {
        assert!(livemorph_backend::auth::check_rate_limit(
            &ip,
            "ws-realtime-ip",
            40,
            60
        ));
    }
    assert_eq!(
        realtime_response(&fixture, &limited_credential, peer(4), false, None).await,
        StatusCode::TOO_MANY_REQUESTS
    );
    claim_livekit_handshake(&fixture.db, &limited_credential, Some("lucy-2.1"))
        .await
        .expect("rate-limited request did not consume the credential");
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn production_accepts_decart_033_query_and_subprotocol_without_logging_secrets() {
    let fixture = Fixture::new("wscred").await;
    let user = fixture.insert_user("ws-credential@example.test").await;
    let logs = SharedLogs::default();
    logs.clear_and_install();
    let (upstream_addr, upstream_task) = spawn_strict_upstream(1, false, true).await;
    let mut cfg = fixture.cfg.clone();
    cfg.rust_env = "production".into();
    cfg.decart_signaling_url = format!("ws://{upstream_addr}/v1/stream");
    let server = start_wire_server(&fixture, cfg, web::Data::new(ProxyTasks::default()));

    let query_credential = "c".repeat(64);
    let query_intent = fixture.insert_intent(&user, &query_credential).await;
    let sdk_user_agent = "decart-sdk-cpp%2F0.3.3%20%28linux%3B%20x64%29%20integration%2Flivemorph-qt";
    let uri = format!(
        "ws://{}/api/v1/realtime/v1/stream?api_key={query_credential}&model=lucy-2.1&user_agent={sdk_user_agent}",
        server.address
    );
    let ordinary_get = uri.clone().replacen("ws://", "http://", 1);
    assert_eq!(reqwest::get(ordinary_get).await.unwrap().status().as_u16(), 400);
    assert!(fixture
        .sessions()
        .find_one(doc! { "_id": &query_intent, "handshake_consumed_at": { "$exists": false } })
        .await
        .unwrap()
        .is_some());
    let (mut socket, response) = tokio::time::timeout(
        std::time::Duration::from_secs(5),
        tokio_tungstenite::connect_async(&uri),
    )
    .await
    .expect("production handshake bounded")
    .expect("Decart 0.3.3 query handshake must upgrade");
    assert_eq!(response.status().as_u16(), 101);
    join_and_read_room_info(&mut socket).await;
    assert!(fixture
        .sessions()
        .find_one(doc! { "_id": &query_intent, "handshake_consumed_at": { "$exists": true } })
        .await
        .unwrap()
        .is_some());
    let _ = socket.close(None).await;
    tokio::time::timeout(std::time::Duration::from_secs(5), upstream_task)
        .await
        .expect("strict mock upstream completed")
        .unwrap();
    server.stop().await;
    let logged = logs.text();
    assert!(logged.contains("/api/v1/realtime/v1/stream"), "access log was executed: {logged}");
    assert!(!logged.contains(&query_credential), "credential leaked to logs: {logged}");
    assert!(!logged.contains("api_key="), "query leaked to logs: {logged}");
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn linked_activity_keeps_intent_and_ws_alive_beyond_ten_minutes() {
    let fixture = Fixture::new("activity").await;
    let user = fixture.insert_user("activity@example.test").await;
    let intent = fixture.insert_intent(&user, &"2".repeat(64)).await;
    let old = Utc::now() - chrono::Duration::minutes(11);
    fixture
        .sessions()
        .update_one(
            doc! { "_id": &intent },
            doc! { "$set": { "started_at": old, "last_activity_at": old } },
        )
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "ws-old-active",
            "user_id": &user.id,
            "intent_id": &intent,
            "status": "generating",
            "slot_claimed": true,
            "started_at": old,
            "last_activity_at": old,
        })
        .await
        .unwrap();
    let cutoff = Utc::now() - chrono::Duration::minutes(10);
    assert_eq!(
        fixture
            .sessions()
            .count_documents(routes::streaming::stale_session_filter(cutoff))
            .await
            .unwrap(),
        2
    );
    let now = bson::DateTime::from_chrono(Utc::now());
    routes::streaming::touch_linked_session_activity(
        &fixture.db,
        ProductId::Secondary,
        &user.id,
        "ws-old-active",
        Some(&intent),
        now,
    )
    .await
    .unwrap();
    assert_eq!(
        fixture
            .sessions()
            .count_documents(routes::streaming::stale_session_filter(cutoff))
            .await
            .unwrap(),
        0,
        "active W traffic must refresh I as well as W"
    );
    let intent_row = fixture.sessions().find_one(doc! { "_id": &intent }).await.unwrap().unwrap();
    assert_eq!(intent_row.get_datetime("last_activity_at").unwrap(), &now);

    // A later touch cannot resurrect an intent that has already ended.
    fixture
        .sessions()
        .update_one(doc! { "_id": &intent }, doc! { "$set": { "status": "ended" } })
        .await
        .unwrap();
    routes::streaming::touch_linked_session_activity(
        &fixture.db,
        ProductId::Secondary,
        &user.id,
        "ws-old-active",
        Some(&intent),
        bson::DateTime::from_chrono(Utc::now() + chrono::Duration::seconds(1)),
    )
    .await
    .unwrap();
    let ended_intent = fixture.sessions().find_one(doc! { "_id": &intent }).await.unwrap().unwrap();
    assert_eq!(ended_intent.get_str("status").unwrap(), "ended");
    assert_eq!(ended_intent.get_datetime("last_activity_at").unwrap(), &now);
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn ending_parent_intent_stops_every_linked_ws_and_preserves_legacy_end_paths() {
    let fixture = Fixture::new("parentend").await;
    let user = fixture.insert_user("parent-end@example.test").await;
    let intent = fixture.insert_intent(&user, &"3".repeat(64)).await;
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "active_sessions": 2 } })
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_many(vec![
            doc! { "_id": "ws-parent-1", "user_id": &user.id, "intent_id": &intent, "status": "generating", "slot_claimed": true, "started_at": Utc::now() },
            doc! { "_id": "ws-parent-2", "user_id": &user.id, "intent_id": &intent, "status": "connecting", "slot_claimed": true, "started_at": Utc::now() },
        ])
        .await
        .unwrap();
    let tasks = web::Data::new(ProxyTasks::default());
    let (first_tx, first_rx) = tokio::sync::watch::channel(false);
    let (second_tx, second_rx) = tokio::sync::watch::channel(false);
    tasks.register_stop_only("ws-parent-1", first_tx);
    tasks.register_stop_only("ws-parent-2", second_tx);
    let cfg = Arc::new(fixture.cfg.clone());
    let app = test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .app_data(tasks.clone())
            .wrap(JwtAuth { config: cfg, db: fixture.db.clone() })
            .service(web::scope("/api/v1").configure(routes::streaming::configure)),
    )
    .await;
    let token = fixture.access_token(&user);
    let end = |session_id: Option<&str>| {
        let token = token.clone();
        let app = &app;
        let session_id = session_id.map(str::to_string);
        async move {
            test::call_service(
                &app,
                test::TestRequest::post()
                    .uri("/api/v1/streaming/end")
                    .insert_header(("X-Frontend-Id", "secondary"))
                    .insert_header(("Authorization", format!("Bearer {token}")))
                    .set_json(json!({ "session_id": session_id }))
                    .to_request(),
            )
            .await
        }
    };
    assert_eq!(end(Some(&intent)).await.status(), StatusCode::OK);
    assert!(*first_rx.borrow() && *second_rx.borrow());
    assert_eq!(
        fixture
            .sessions()
            .count_documents(doc! {
                "_id": { "$in": [&intent, "ws-parent-1", "ws-parent-2"] },
                "status": "ended",
            })
            .await
            .unwrap(),
        3
    );
    assert_eq!(
        fixture.users().find_one(doc! { "_id": &user.id }).await.unwrap().unwrap().active_sessions,
        0
    );

    // Legacy direct-W ending remains supported when no parent link exists.
    fixture
        .sessions()
        .insert_one(doc! { "_id": "legacy-direct-w", "user_id": &user.id, "status": "generating", "slot_claimed": true, "started_at": Utc::now() })
        .await
        .unwrap();
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "active_sessions": 1 } })
        .await
        .unwrap();
    let (legacy_tx, legacy_rx) = tokio::sync::watch::channel(false);
    tasks.register_stop_only("legacy-direct-w", legacy_tx);
    assert_eq!(end(Some("legacy-direct-w")).await.status(), StatusCode::OK);
    assert!(*legacy_rx.borrow());

    // Legacy end-all also closes unlinked rows.
    fixture
        .sessions()
        .insert_one(doc! { "_id": "legacy-end-all-w", "user_id": &user.id, "status": "generating", "slot_claimed": true, "started_at": Utc::now() })
        .await
        .unwrap();
    let (all_tx, all_rx) = tokio::sync::watch::channel(false);
    tasks.register_stop_only("legacy-end-all-w", all_tx);
    assert_eq!(end(None).await.status(), StatusCode::OK);
    assert!(*all_rx.borrow());
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn stalled_client_cannot_block_proxy_cleanup_or_slot_release() {
    let fixture = Fixture::new("stalled").await;
    let user = fixture.insert_user("stalled-client@example.test").await;
    let credential = "4".repeat(64);
    let intent = fixture.insert_intent(&user, &credential).await;
    let (upstream_addr, upstream_task) = spawn_strict_upstream(1, true, true).await;
    let mut cfg = fixture.cfg.clone();
    cfg.rust_env = "production".into();
    cfg.decart_signaling_url = format!("ws://{upstream_addr}/v1/stream");
    let server = start_wire_server(&fixture, cfg, web::Data::new(ProxyTasks::default()));
    let uri = format!(
        "ws://{}/api/v1/realtime/v1/stream?api_key={credential}&model=lucy-2.1&user_agent=decart-sdk-cpp%2F0.3.3",
        server.address
    );
    let (mut socket, response) = tokio_tungstenite::connect_async(uri).await.unwrap();
    assert_eq!(response.status().as_u16(), 101);
    join_and_read_room_info(&mut socket).await;
    // Do not read again: 24 MiB is queued toward a non-reading client.
    tokio::time::sleep(std::time::Duration::from_millis(250)).await;
    let ws_row = fixture
        .sessions()
        .find_one(doc! { "intent_id": &intent, "status": "generating" })
        .await
        .unwrap()
        .expect("WS row persisted with parent intent");
    let ws_id = ws_row.get_str("_id").unwrap().to_string();
    tokio::time::timeout(
        std::time::Duration::from_secs(3),
        server.tasks.close_session(&ws_id),
    )
    .await
    .expect("stalled client close must be bounded");
    tokio::time::timeout(std::time::Duration::from_secs(6), async {
        loop {
            let active = fixture
                .users()
                .find_one(doc! { "_id": &user.id })
                .await
                .unwrap()
                .unwrap()
                .active_sessions;
            let status = fixture
                .sessions()
                .find_one(doc! { "_id": &ws_id })
                .await
                .unwrap()
                .unwrap()
                .get_str("status")
                .unwrap()
                .to_string();
            if active == 0 && status == "ended" {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
    })
    .await
    .expect("stalled writer/drain must not prevent terminal cleanup");
    upstream_task.abort();
    let _ = upstream_task.await;
    drop(socket);
    server.stop().await;
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn streaming_end_stops_ws_owner_even_when_row_was_already_ended() {
    let fixture = Fixture::new("endws").await;
    let user = fixture.insert_user("end-ws@example.test").await;
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "active_sessions": 1 } })
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "ws-owned-active",
            "user_id": &user.id,
            "status": "generating",
            "slot_claimed": true,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    let tasks = web::Data::new(ProxyTasks::default());
    let (stop_tx, stop_rx) = tokio::sync::watch::channel(false);
    tasks.register_stop_only("ws-owned-active", stop_tx);
    let cfg = Arc::new(fixture.cfg.clone());
    let app = test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(cfg.clone()))
            .app_data(tasks.clone())
            .wrap(JwtAuth {
                config: cfg,
                db: fixture.db.clone(),
            })
            .service(web::scope("/api/v1").configure(routes::streaming::configure)),
    )
    .await;
    let response = tokio::time::timeout(
        std::time::Duration::from_millis(250),
        test::call_service(
            &app,
            test::TestRequest::post()
                .uri("/api/v1/streaming/end")
                .insert_header(("X-Frontend-Id", "secondary"))
                .insert_header((
                    "Authorization",
                    format!("Bearer {}", fixture.access_token(&user)),
                ))
                .set_json(json!({ "session_id": "ws-owned-active", "reason": "test-stop" }))
                .to_request(),
        ),
    )
    .await
    .expect("REST end must not wait behind the WS writer");
    assert_eq!(response.status(), StatusCode::OK);
    assert!(*stop_rx.borrow(), "proxy cancellation was signaled");
    assert_eq!(
        fixture
            .users()
            .find_one(doc! { "_id": &user.id })
            .await
            .unwrap()
            .unwrap()
            .active_sessions,
        0
    );
    assert_eq!(
        fixture
            .sessions()
            .find_one(doc! { "_id": "ws-owned-active" })
            .await
            .unwrap()
            .unwrap()
            .get_str("status")
            .unwrap(),
        "ended"
    );

    // A reaper may have ended the row while its proxy is still tearing down.
    // REST end must still signal that registered WS rather than skipping it.
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "ws-owned-ended",
            "user_id": &user.id,
            "status": "ended",
            "slot_claimed": true,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    let (ended_tx, ended_rx) = tokio::sync::watch::channel(false);
    tasks.register_stop_only("ws-owned-ended", ended_tx);
    let response = test::call_service(
        &app,
        test::TestRequest::post()
            .uri("/api/v1/streaming/end")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header((
                "Authorization",
                format!("Bearer {}", fixture.access_token(&user)),
            ))
            .set_json(json!({ "session_id": "ws-owned-ended" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    assert!(*ended_rx.borrow());
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn rest_read_commit_transition_uses_actual_owner_and_admission_waits_for_stop_ack() {
    let fixture = Fixture::new("ownerrace").await;
    let user = fixture.insert_user("owner-race@example.test").await;
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "active_sessions": 1 } })
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "owner-race-w",
            "user_id": &user.id,
            "status": "connecting",
            "slot_claimed": false,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    let stale_read = fixture
        .sessions()
        .find_one(doc! { "_id": "owner-race-w" })
        .await
        .unwrap()
        .unwrap();
    assert!(!stale_read.get_bool("slot_claimed").unwrap());

    // Exact ordering: REST snapshot false → WS commits true → REST transition.
    assert!(routes::streaming::commit_connecting_slot(
        &fixture.sessions(),
        &user.id,
        "owner-race-w",
    )
    .await
    .unwrap());
    let outcome = routes::streaming::end_session_row_and_release(
        &fixture.sessions(),
        &fixture.users(),
        &user.id,
        "owner-race-w",
        "connecting",
        "test-race",
    )
    .await
    .unwrap();
    assert!(outcome.transitioned && outcome.slot_released);
    let ended = fixture.sessions().find_one(doc! { "_id": "owner-race-w" }).await.unwrap().unwrap();
    assert!(ended.get_bool("stop_pending").unwrap());
    let raw_user = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(numeric_field(&raw_user, "active_sessions"), 0);
    assert_eq!(raw_user.get_array("stopping_session_ids").unwrap().len(), 1);

    // Even with active_sessions already zero, the old upstream's pending stop
    // blocks a new claim until the proxy acknowledges cleanup.
    assert_eq!(
        routes::streaming::claim_session_slot(&fixture.users(), &user.id, 1)
            .await
            .unwrap()
            .matched_count,
        0
    );
    assert!(routes::streaming::finish_pending_session_stop(
        &fixture.sessions(),
        &fixture.users(),
        &user.id,
        "owner-race-w",
    )
    .await
    .unwrap());
    assert!(!routes::streaming::finish_pending_session_stop(
        &fixture.sessions(),
        &fixture.users(),
        &user.id,
        "owner-race-w",
    )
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
    assert_eq!(numeric_field(&raw_user, "active_sessions"), 0);
    assert!(raw_user.get_array("stopping_session_ids").unwrap().is_empty());
    assert_eq!(
        routes::streaming::claim_session_slot(&fixture.users(), &user.id, 1)
            .await
            .unwrap()
            .matched_count,
        1
    );
    // A duplicate REST transition cannot release or increment stopping again.
    assert_eq!(
        routes::streaming::end_session_row_and_release(
            &fixture.sessions(),
            &fixture.users(),
            &user.id,
            "owner-race-w",
            "connecting",
            "duplicate",
        )
        .await
        .unwrap(),
        routes::streaming::SessionEndOutcome::default()
    );
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn direct_ws_end_covers_stale_active_status_and_late_provider_events_cannot_resurrect() {
    let fixture = Fixture::new("directstatus").await;

    // Replica B's REST snapshot says connecting; replica A promotes the same
    // row before B's atomic transition. B must still end and release exactly once.
    let first = fixture.insert_user("direct-status-first@example.test").await;
    fixture
        .users()
        .update_one(doc! { "_id": &first.id }, doc! { "$set": { "active_sessions": 1 } })
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "direct-status-first-w",
            "user_id": &first.id,
            "status": "connecting",
            "slot_claimed": true,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    assert!(note_upstream_generation(
        &fixture.db,
        ProductId::Secondary,
        "direct-status-first-w",
        Some("decart-direct-first"),
    )
    .await
    .unwrap());
    let outcome = routes::streaming::end_session_row_and_release(
        &fixture.sessions(),
        &fixture.users(),
        &first.id,
        "direct-status-first-w",
        "connecting",
        "replica-b-stale-snapshot",
    )
    .await
    .unwrap();
    assert!(outcome.transitioned && outcome.slot_released);
    assert_eq!(
        fixture.users().find_one(doc! { "_id": &first.id }).await.unwrap().unwrap().active_sessions,
        0
    );
    assert_eq!(
        routes::streaming::end_session_row_and_release(
            &fixture.sessions(),
            &fixture.users(),
            &first.id,
            "direct-status-first-w",
            "connecting",
            "idempotent-retry",
        )
        .await
        .unwrap(),
        routes::streaming::SessionEndOutcome::default(),
        "a retry with the same stale snapshot cannot release twice"
    );

    // Reverse the race: REST ends first, then the provider's delayed event
    // arrives. It must be rejected rather than resurrecting revocation state.
    assert!(!note_upstream_generation(
        &fixture.db,
        ProductId::Secondary,
        "direct-status-first-w",
        Some("decart-direct-first-late"),
    )
    .await
    .unwrap());
    assert_eq!(
        routes::streaming::check_session_revocation(
            &fixture.db,
            ProductId::Secondary,
            &first.id,
            "direct-status-first-w",
            None,
            first.token_version,
            false,
        )
        .await,
        routes::streaming::SessionRevocation::End("session_ended")
    );
    let ended = fixture
        .sessions()
        .find_one(doc! { "_id": "direct-status-first-w" })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(ended.get_str("status").unwrap(), "ended");
    assert_eq!(ended.get_str("decart_session_id").unwrap(), "decart-direct-first");

    let second = fixture.insert_user("direct-status-second@example.test").await;
    fixture
        .users()
        .update_one(doc! { "_id": &second.id }, doc! { "$set": { "active_sessions": 1 } })
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "direct-status-second-w",
            "user_id": &second.id,
            "status": "connecting",
            "slot_claimed": true,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    assert!(routes::streaming::end_session_row_and_release(
        &fixture.sessions(),
        &fixture.users(),
        &second.id,
        "direct-status-second-w",
        "connecting",
        "rest-wins",
    )
    .await
    .unwrap()
    .transitioned);
    assert!(!note_upstream_generation(
        &fixture.db,
        ProductId::Secondary,
        "direct-status-second-w",
        None,
    )
    .await
    .unwrap());
    assert_eq!(
        routes::streaming::check_session_revocation(
            &fixture.db,
            ProductId::Secondary,
            &second.id,
            "direct-status-second-w",
            None,
            second.token_version,
            false,
        )
        .await,
        routes::streaming::SessionRevocation::End("session_ended")
    );
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn ack_before_rest_user_update_converges_and_admits() {
    let fixture = Fixture::new("ackfirst").await;
    let user = fixture.insert_user("ack-first@example.test").await;
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "active_sessions": 1 } })
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "ack-first-w",
            "user_id": &user.id,
            "status": "generating",
            "slot_claimed": true,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    let transition_done = Arc::new(tokio::sync::Barrier::new(2));
    let continue_user_update = Arc::new(tokio::sync::Barrier::new(2));
    let end_transition = transition_done.clone();
    let end_continue = continue_user_update.clone();
    let end = async {
        routes::streaming::end_session_row_and_release_with_barriers_for_test(
            &fixture.sessions(),
            &fixture.users(),
            &user.id,
            "ack-first-w",
            "generating",
            "ack-before-user-update",
            end_transition.as_ref(),
            end_continue.as_ref(),
        )
        .await
    };
    let acknowledge_first = async {
        transition_done.wait().await;
        assert!(routes::streaming::finish_pending_session_stop(
            &fixture.sessions(),
            &fixture.users(),
            &user.id,
            "ack-first-w",
        )
        .await
        .unwrap());
        continue_user_update.wait().await;
    };
    let (outcome, _) = tokio::join!(end, acknowledge_first);
    assert!(outcome.unwrap().slot_released);
    let row = fixture.sessions().find_one(doc! { "_id": "ack-first-w" }).await.unwrap().unwrap();
    assert!(!row.get_bool("stop_pending").unwrap());
    let raw_user = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert!(raw_user.get_array("stopping_session_ids").unwrap().is_empty());
    assert_eq!(numeric_field(&raw_user, "active_sessions"), 0);
    assert_eq!(
        routes::streaming::claim_session_slot(&fixture.users(), &user.id, 1)
            .await
            .unwrap()
            .matched_count,
        1
    );

    // Simulate a crash after ack cleared the marker but before the late REST
    // add could be cleaned. The reaper/startup reconciler must repair it too.
    let crash = fixture.insert_user("ack-crash-leftover@example.test").await;
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "ack-crash-leftover-w",
            "user_id": &crash.id,
            "status": "ended",
            "stop_pending": false,
            "slot_claimed": true,
        })
        .await
        .unwrap();
    fixture
        .users()
        .update_one(
            doc! { "_id": &crash.id },
            doc! { "$addToSet": { "stopping_session_ids": "ack-crash-leftover-w" } },
        )
        .await
        .unwrap();
    assert_eq!(
        routes::streaming::claim_session_slot(&fixture.users(), &crash.id, 1)
            .await
            .unwrap()
            .matched_count,
        0
    );
    assert_eq!(
        routes::streaming::reconcile_stopping_session_ids(
            &fixture.sessions(),
            &fixture.users(),
            Utc::now(),
        )
        .await
        .unwrap(),
        1
    );
    assert_eq!(
        routes::streaming::claim_session_slot(&fixture.users(), &crash.id, 1)
            .await
            .unwrap()
            .matched_count,
        1
    );
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn ack_first_write_before_rest_late_add_cannot_strand_stopping_id() {
    let fixture = Fixture::new("ackinterleave").await;
    let user = fixture.insert_user("ack-interleave@example.test").await;
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "active_sessions": 1 } })
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "ack-interleave-w",
            "user_id": &user.id,
            "status": "generating",
            "slot_claimed": true,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();

    let transition_done = Arc::new(tokio::sync::Barrier::new(2));
    let continue_user_update = Arc::new(tokio::sync::Barrier::new(2));
    let ack_first_write_done = Arc::new(tokio::sync::Barrier::new(2));
    let continue_ack_pull = Arc::new(tokio::sync::Barrier::new(2));

    let end_sessions = fixture.sessions();
    let end_users = fixture.users();
    let end_user_id = user.id.clone();
    let end_transition = transition_done.clone();
    let end_continue = continue_user_update.clone();
    let end_task = tokio::spawn(async move {
        routes::streaming::end_session_row_and_release_with_barriers_for_test(
            &end_sessions,
            &end_users,
            &end_user_id,
            "ack-interleave-w",
            "generating",
            "ack-interleave",
            end_transition.as_ref(),
            end_continue.as_ref(),
        )
        .await
    });

    transition_done.wait().await;
    let ack_sessions = fixture.sessions();
    let ack_users = fixture.users();
    let ack_user_id = user.id.clone();
    let ack_first = ack_first_write_done.clone();
    let ack_continue = continue_ack_pull.clone();
    let ack_task = tokio::spawn(async move {
        routes::streaming::finish_pending_session_stop_with_barriers_for_test(
            &ack_sessions,
            &ack_users,
            &ack_user_id,
            "ack-interleave-w",
            ack_first.as_ref(),
            ack_continue.as_ref(),
        )
        .await
    });

    // Exact old-defect schedule with the hook after ACK's first write:
    // ACK pull(empty) → REST late-add/observe pending → ACK clear(false).
    // With clear-before-pull, REST instead observes the ACK and performs the
    // compensating pull; both orderings must converge without a reaper delay.
    ack_first_write_done.wait().await;
    continue_user_update.wait().await;
    let outcome = end_task.await.unwrap().unwrap();
    assert!(outcome.transitioned && outcome.slot_released);
    continue_ack_pull.wait().await;
    assert!(ack_task.await.unwrap().unwrap());

    let row = fixture
        .sessions()
        .find_one(doc! { "_id": "ack-interleave-w" })
        .await
        .unwrap()
        .unwrap();
    assert!(!row.get_bool("stop_pending").unwrap());
    let raw_user = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert!(
        raw_user.get_array("stopping_session_ids").unwrap().is_empty(),
        "no acknowledged id may remain to block a replacement"
    );
    assert_eq!(numeric_field(&raw_user, "active_sessions"), 0);
    assert_eq!(
        routes::streaming::claim_session_slot(&fixture.users(), &user.id, 1)
            .await
            .unwrap()
            .matched_count,
        1
    );
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI with enableTestCommands=1"]
async fn ack_user_mutation_failure_keeps_durable_id_and_retry_admits() {
    let fixture = Fixture::new("ackfail").await;
    let user = fixture.insert_user("ack-failure@example.test").await;
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "active_sessions": 1 } })
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "ack-failure-w",
            "user_id": &user.id,
            "status": "generating",
            "slot_claimed": true,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    routes::streaming::end_session_row_and_release(
        &fixture.sessions(),
        &fixture.users(),
        &user.id,
        "ack-failure-w",
        "generating",
        "failure-injection",
    )
    .await
    .unwrap();

    let admin = mongodb::Client::with_uri_str(&fixture.cfg.mongodb_uri)
        .await
        .unwrap()
        .database("admin");
    let fail_update = doc! {
        "configureFailPoint": "failCommand",
        "mode": { "times": 1 },
        "data": { "errorCode": 8000, "failCommands": ["update"] },
    };
    admin.run_command(fail_update.clone()).await.unwrap();
    let failure = routes::streaming::finish_pending_session_stop(
        &fixture.sessions(),
        &fixture.users(),
        &user.id,
        "ack-failure-w",
    )
    .await;
    assert!(failure.is_err(), "injected user mutation must fail");
    admin
        .run_command(doc! {
            "configureFailPoint": "failCommand",
            "mode": "off",
            "data": { "errorCode": 8000, "failCommands": ["update"] },
        })
        .await
        .unwrap();

    let row = fixture.sessions().find_one(doc! { "_id": "ack-failure-w" }).await.unwrap().unwrap();
    assert!(
        !row.get_bool("stop_pending").unwrap(),
        "ACK is recorded before the fallible user pull"
    );
    assert!(row.get_datetime("stopped_at").is_ok());
    let raw_user = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        raw_user.get_array("stopping_session_ids").unwrap().len(),
        1,
        "a failed pull must leave the durable admission barrier intact"
    );
    assert_eq!(
        routes::streaming::claim_session_slot(&fixture.users(), &user.id, 1)
            .await
            .unwrap()
            .matched_count,
        0
    );

    assert!(routes::streaming::finish_pending_session_stop(
        &fixture.sessions(),
        &fixture.users(),
        &user.id,
        "ack-failure-w",
    )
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
    assert!(raw_user.get_array("stopping_session_ids").unwrap().is_empty());
    assert_eq!(
        routes::streaming::claim_session_slot(&fixture.users(), &user.id, 1)
            .await
            .unwrap()
            .matched_count,
        1
    );
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn credit_and_capacity_gate_retries_reuse_the_same_credential() {
    let fixture = Fixture::new("gatereTry").await;
    let user = fixture.insert_user("gate-retry@example.test").await;
    let (upstream_addr, upstream_task) = spawn_strict_upstream(2, false, true).await;
    let mut cfg = fixture.cfg.clone();
    cfg.rust_env = "production".into();
    cfg.decart_signaling_url = format!("ws://{upstream_addr}/v1/stream");
    let server = start_wire_server(&fixture, cfg, web::Data::new(ProxyTasks::default()));

    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "credit_balance": 0.0, "bonus_balance": 0.0 } })
        .await
        .unwrap();
    let credit_credential = "6".repeat(64);
    let credit_intent = fixture.insert_intent(&user, &credit_credential).await;
    let credit_uri = format!(
        "ws://{}/api/v1/realtime/v1/stream?api_key={credit_credential}&model=lucy-2.1&user_agent=decart-sdk-cpp%2F0.3.3",
        server.address
    );
    assert_eq!(websocket_handshake_error(&credit_uri).await, 402);
    assert!(fixture
        .sessions()
        .find_one(doc! { "_id": &credit_intent, "handshake_consumed_at": { "$exists": false } })
        .await
        .unwrap()
        .is_some());
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "credit_balance": 100.0 } })
        .await
        .unwrap();
    let (mut credit_socket, response) = tokio_tungstenite::connect_async(&credit_uri).await.unwrap();
    assert_eq!(response.status().as_u16(), 101);
    join_and_read_room_info(&mut credit_socket).await;
    let _ = credit_socket.close(None).await;

    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if fixture.users().find_one(doc! { "_id": &user.id }).await.unwrap().unwrap().active_sessions == 0 {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
    })
    .await
    .unwrap();

    // Fill the only slot with a different owner row, then retry after freeing it.
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "other-capacity-owner",
            "user_id": &user.id,
            "status": "generating",
            "slot_claimed": true,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "active_sessions": 1, "stopping_session_ids": [] } })
        .await
        .unwrap();
    let capacity_credential = "7".repeat(64);
    let capacity_intent = fixture.insert_intent(&user, &capacity_credential).await;
    let capacity_uri = format!(
        "ws://{}/api/v1/realtime/v1/stream?api_key={capacity_credential}&model=lucy-2.1&user_agent=decart-sdk-cpp%2F0.3.3",
        server.address
    );
    assert_eq!(websocket_handshake_error(&capacity_uri).await, 429);
    assert!(fixture
        .sessions()
        .find_one(doc! { "_id": &capacity_intent, "handshake_consumed_at": { "$exists": false } })
        .await
        .unwrap()
        .is_some());
    fixture
        .sessions()
        .update_one(doc! { "_id": "other-capacity-owner" }, doc! { "$set": { "status": "ended" } })
        .await
        .unwrap();
    fixture
        .users()
        .update_one(doc! { "_id": &user.id }, doc! { "$set": { "active_sessions": 0, "stopping_session_ids": [] } })
        .await
        .unwrap();
    let (mut capacity_socket, response) = tokio_tungstenite::connect_async(&capacity_uri).await.unwrap();
    assert_eq!(response.status().as_u16(), 101);
    join_and_read_room_info(&mut capacity_socket).await;
    let _ = capacity_socket.close(None).await;

    tokio::time::timeout(std::time::Duration::from_secs(5), upstream_task)
        .await
        .unwrap()
        .unwrap();
    server.stop().await;
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn replica_b_direct_w_end_stops_replica_a_linked_and_legacy_proxies() {
    let fixture = Fixture::new("replica").await;
    let user = fixture.insert_user("replica-end@example.test").await;
    let (upstream_addr, upstream_task) = spawn_strict_upstream(2, false, true).await;
    let mut cfg = fixture.cfg.clone();
    cfg.rust_env = "production".into();
    cfg.decart_signaling_url = format!("ws://{upstream_addr}/v1/stream");
    let server = start_wire_server(&fixture, cfg, web::Data::new(ProxyTasks::default()));

    // Replica B shares MongoDB but has an empty local registry.
    let replica_b_cfg = Arc::new(fixture.cfg.clone());
    let replica_b = test::init_service(
        App::new()
            .app_data(web::Data::new(fixture.db.clone()))
            .app_data(web::Data::new(replica_b_cfg.clone()))
            .app_data(web::Data::new(ProxyTasks::default()))
            .wrap(JwtAuth { config: replica_b_cfg, db: fixture.db.clone() })
            .service(web::scope("/api/v1").configure(routes::streaming::configure)),
    )
    .await;
    let credential = "8".repeat(64);
    let intent = fixture.insert_intent(&user, &credential).await;
    let uri = format!(
        "ws://{}/api/v1/realtime/v1/stream?api_key={credential}&model=lucy-2.1&user_agent=decart-sdk-cpp%2F0.3.3",
        server.address
    );
    let (mut linked_socket, response) = tokio_tungstenite::connect_async(uri).await.unwrap();
    assert_eq!(response.status().as_u16(), 101);
    join_and_read_room_info(&mut linked_socket).await;
    let linked_w = fixture
        .sessions()
        .find_one(doc! { "intent_id": &intent, "status": "generating" })
        .await
        .unwrap()
        .unwrap();
    let linked_id = linked_w.get_str("_id").unwrap().to_string();
    let response = test::call_service(
        &replica_b,
        test::TestRequest::post()
            .uri("/api/v1/streaming/end")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {}", fixture.access_token(&user))))
            .set_json(json!({ "session_id": &linked_id, "reason": "replica-b-direct-w" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    tokio::time::timeout(std::time::Duration::from_secs(6), linked_socket.next())
        .await
        .expect("replica-A linked proxy stops on ended W");
    wait_for_stop_ack(&fixture, &user.id, &linked_id).await;
    assert_eq!(
        fixture.sessions().find_one(doc! { "_id": &intent }).await.unwrap().unwrap().get_str("status").unwrap(),
        "live",
        "direct-W end must not end the parent intent"
    );

    // Legacy unlinked JWT path: no session_id/intent_id exists at all.
    let legacy_uri = format!("ws://{}/api/v1/realtime?model=lucy-2.1", server.address);
    use tokio_tungstenite::tungstenite::client::IntoClientRequest;
    let mut request = legacy_uri.into_client_request().unwrap();
    request.headers_mut().insert(
        "Authorization",
        format!("Bearer {}", fixture.access_token(&user)).parse().unwrap(),
    );
    request.headers_mut().insert("X-Frontend-Id", "secondary".parse().unwrap());
    let (mut legacy_socket, response) = tokio_tungstenite::connect_async(request).await.unwrap();
    assert_eq!(response.status().as_u16(), 101);
    join_and_read_room_info(&mut legacy_socket).await;
    let legacy_w = fixture
        .sessions()
        .find_one(doc! {
            "user_id": &user.id,
            "status": "generating",
            "intent_id": null,
        })
        .await
        .unwrap()
        .unwrap();
    let legacy_id = legacy_w.get_str("_id").unwrap().to_string();
    let response = test::call_service(
        &replica_b,
        test::TestRequest::post()
            .uri("/api/v1/streaming/end")
            .insert_header(("X-Frontend-Id", "secondary"))
            .insert_header(("Authorization", format!("Bearer {}", fixture.access_token(&user))))
            .set_json(json!({ "session_id": &legacy_id, "reason": "replica-b-direct-w" }))
            .to_request(),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    tokio::time::timeout(std::time::Duration::from_secs(6), legacy_socket.next())
        .await
        .expect("replica-A legacy proxy stops on ended W");
    wait_for_stop_ack(&fixture, &user.id, &legacy_id).await;

    tokio::time::timeout(std::time::Duration::from_secs(5), upstream_task)
        .await
        .unwrap()
        .unwrap();
    server.stop().await;
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn rest_end_before_registration_blocks_commit_and_proxy_start() {
    let fixture = Fixture::new("prereg").await;
    let user = fixture.insert_user("pre-registration@example.test").await;
    let intent = fixture.insert_intent(&user, &"5".repeat(64)).await;
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "ws-race-before-commit",
            "user_id": &user.id,
            "intent_id": &intent,
            "status": "connecting",
            "slot_claimed": false,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    let claim = routes::streaming::claim_session_slot(&fixture.users(), &user.id, 1)
        .await
        .unwrap();
    assert_eq!(claim.matched_count, 1);

    // Deterministic interleaving: REST end lands after W insert/claim but before
    // the commit and registration checks used by realtime_ws.
    fixture
        .sessions()
        .update_one(
            doc! { "_id": "ws-race-before-commit", "status": "connecting" },
            doc! { "$set": { "status": "ended", "ended_at": Utc::now() } },
        )
        .await
        .unwrap();
    assert!(!routes::streaming::commit_connecting_slot(
        &fixture.sessions(),
        &user.id,
        "ws-race-before-commit",
    )
    .await
    .unwrap());
    assert!(!routes::streaming::registration_is_live(
        &fixture.sessions(),
        &user.id,
        "ws-race-before-commit",
        Some(&intent),
    )
    .await
    .unwrap());
    let row = fixture
        .sessions()
        .find_one(doc! { "_id": "ws-race-before-commit" })
        .await
        .unwrap()
        .unwrap();
    assert!(!row.get_bool("slot_claimed").unwrap());

    // Even after a successful W commit, ending I before registration must abort.
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "ws-race-after-commit",
            "user_id": &user.id,
            "intent_id": &intent,
            "status": "connecting",
            "slot_claimed": false,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    assert!(routes::streaming::commit_connecting_slot(
        &fixture.sessions(),
        &user.id,
        "ws-race-after-commit",
    )
    .await
    .unwrap());
    fixture
        .sessions()
        .update_one(doc! { "_id": &intent }, doc! { "$set": { "status": "ended" } })
        .await
        .unwrap();
    assert!(!routes::streaming::registration_is_live(
        &fixture.sessions(),
        &user.id,
        "ws-race-after-commit",
        Some(&intent),
    )
    .await
    .unwrap());
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn slot_healer_preserves_pending_claims_and_repairs_quiescent_counters() {
    let fixture = Fixture::new("heal").await;
    let pending = fixture.insert_user("pending-claim@example.test").await;
    fixture
        .users()
        .update_one(
            doc! { "_id": &pending.id },
            doc! { "$set": { "active_sessions": 1 } },
        )
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "pending-slot-row",
            "user_id": &pending.id,
            "status": "connecting",
            "slot_claimed": false,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    assert_eq!(
        routes::streaming::reconcile_session_slot_claims(
            &fixture.sessions(),
            &fixture.users(),
        )
        .await
        .unwrap(),
        0,
        "pending ownership commit must pause healing"
    );
    // Insert W2, then start the REAL claim and healer on one barrier. The
    // healer may run on either side of the atomic claim, but must not erase it.
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "pending-slot-row-2",
            "user_id": &pending.id,
            "status": "connecting",
            "slot_claimed": false,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    let barrier = Arc::new(tokio::sync::Barrier::new(2));
    let claim_barrier = barrier.clone();
    let heal_barrier = barrier.clone();
    let fixture_ref = &fixture;
    let pending_id = pending.id.clone();
    let (second_claim, _) = tokio::join!(
        async move {
            claim_barrier.wait().await;
            routes::streaming::claim_session_slot(&fixture_ref.users(), &pending_id, 2).await
        },
        async move {
            heal_barrier.wait().await;
            routes::streaming::reconcile_session_slot_claims(
                &fixture_ref.sessions(),
                &fixture_ref.users(),
            )
            .await
        }
    );
    assert_eq!(second_claim.unwrap().matched_count, 1);
    fixture
        .sessions()
        .update_many(
            doc! { "_id": { "$in": ["pending-slot-row", "pending-slot-row-2"] } },
            doc! { "$set": { "slot_claimed": true } },
        )
        .await
        .unwrap();
    assert_eq!(
        fixture
            .users()
            .find_one(doc! { "_id": &pending.id })
            .await
            .unwrap()
            .unwrap()
            .active_sessions,
        2
    );

    let stale = fixture.insert_user("stale-counter@example.test").await;
    fixture
        .users()
        .update_one(doc! { "_id": &stale.id }, doc! { "$set": { "active_sessions": 5 } })
        .await
        .unwrap();
    let undercounted = fixture.insert_user("undercounted@example.test").await;
    fixture
        .users()
        .update_one(
            doc! { "_id": &undercounted.id },
            doc! { "$set": { "active_sessions": 0 } },
        )
        .await
        .unwrap();
    fixture
        .sessions()
        .insert_one(doc! {
            "_id": "claimed-slot-row",
            "user_id": &undercounted.id,
            "status": "generating",
            "slot_claimed": true,
            "started_at": Utc::now(),
        })
        .await
        .unwrap();
    routes::streaming::reconcile_session_slot_claims(
        &fixture.sessions(),
        &fixture.users(),
    )
    .await
    .unwrap();
    assert_eq!(
        fixture
            .users()
            .find_one(doc! { "_id": &stale.id })
            .await
            .unwrap()
            .unwrap()
            .active_sessions,
        0
    );
    assert_eq!(
        fixture
            .users()
            .find_one(doc! { "_id": &undercounted.id })
            .await
            .unwrap()
            .unwrap()
            .active_sessions,
        1
    );
    assert_eq!(
        fixture
            .users()
            .find_one(doc! { "_id": &pending.id })
            .await
            .unwrap()
            .unwrap()
            .active_sessions,
        2,
        "final healer must preserve both actual claims for the pending user"
    );

    // Deterministic ABA regression: the healer observed (count=1, epoch=7).
    // A new claim and an old release restore count=1 but advance epoch=8, so
    // the stale write must not match even though a counter-only CAS would.
    let aba = fixture.insert_user("aba-claim@example.test").await;
    fixture
        .users()
        .update_one(
            doc! { "_id": &aba.id },
            doc! { "$set": { "active_sessions": 1, "session_claim_epoch": 7_i64 } },
        )
        .await
        .unwrap();
    let stale_filter = routes::streaming::slot_claim_cas_filter(&aba.id, 1, 7);
    fixture
        .users()
        .update_one(
            doc! { "_id": &aba.id },
            doc! { "$inc": { "active_sessions": 1, "session_claim_epoch": 1 } },
        )
        .await
        .unwrap();
    fixture
        .users()
        .update_one(doc! { "_id": &aba.id }, doc! { "$inc": { "active_sessions": -1 } })
        .await
        .unwrap();
    let stale_write = fixture
        .users()
        .update_one(stale_filter, doc! { "$set": { "active_sessions": 0 } })
        .await
        .unwrap();
    assert_eq!(stale_write.matched_count, 0);
    let raw_aba = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &aba.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(raw_aba.get_i32("active_sessions").unwrap(), 1);
    assert_eq!(raw_aba.get_i64("session_claim_epoch").unwrap(), 8);
    fixture.cleanup().await;
}
