//! Focused execution regressions for the backend RTC proxy defects.
//!
//! MongoDB/websocket cases use an isolated database and loopback servers only:
//! LIVEMORPH_TEST_MONGODB_URI=mongodb://127.0.0.1:27017 \
//!   cargo test --test rtc_proxy_defects -- --ignored --test-threads=1

use std::sync::Arc;
use std::time::Duration;

use actix_web::{http::StatusCode, web, App, HttpServer};
use chrono::Utc;
use futures_util::{SinkExt, StreamExt};
use livemorph_backend::auth::{issue_pair_for, middleware::JwtAuth};
use livemorph_backend::config::Config;
use livemorph_backend::db::Db;
use livemorph_backend::models::User;
use livemorph_backend::product::ProductId;
use livemorph_backend::realtime::ProxyTasks;
use livemorph_backend::routes;
use livemorph_backend::routes::auth::hash_token;
use livemorph_backend::routes::streaming::{
    admission_credits_sufficient, check_live_intent_revocation, check_session_revocation,
    required_credits_to_start, SessionRevocation,
};
use mongodb::bson::{doc, Document};
use serde_json::{json, Value};
use tokio_tungstenite::tungstenite::Message as WsMessage;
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
            "jwt_secret": "rtc-proxy-defects-secret-not-for-production",
            "decart_api_key": "not-used",
            "rust_env": "test"
        }))
        .expect("test config deserializes");
        cfg.mongodb_uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI")
            .expect("set LIVEMORPH_TEST_MONGODB_URI to an isolated MongoDB");
        cfg.mongodb_db = format!("rtc_{label}_p_{suffix}");
        cfg.mongodb_db_secondary = format!("rtc_{label}_s_{suffix}");
        cfg.secondary_product_id = "secondary".into();
        cfg.public_base_url = "http://127.0.0.1:3877".into();
        cfg.seed_starter_catalog = false;
        // These tests exercise admission and wire behavior, not slot ownership.
        cfg.max_concurrent_sessions = 0;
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
        let mut user = User::new(email.into(), Some("RTC Regression".into()), 0.0);
        user.product = "secondary".into();
        user.tier = "pro".into();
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

    async fn set_balance(&self, user: &User, balance: f64) {
        self.users()
            .update_one(
                doc! { "_id": &user.id },
                doc! { "$set": { "credit_balance": balance, "bonus_balance": 0.0 } },
            )
            .await
            .expect("set exact test balance");
    }

    async fn insert_intent(&self, user: &User, credential: &str, tier: &str) -> String {
        let id = Uuid::new_v4().simple().to_string();
        self.sessions()
            .insert_one(doc! {
                "_id": &id,
                "user_id": &user.id,
                "model": "lucy-2.1",
                "tier": tier,
                "status": "live",
                "product": "secondary",
                "handshake_token_hash": hash_token(credential),
                "handshake_expires_at": Utc::now() + chrono::Duration::seconds(300),
                "started_at": Utc::now(),
                "last_activity_at": bson::DateTime::from_chrono(Utc::now()),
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

struct WireServer {
    address: std::net::SocketAddr,
    handle: actix_web::dev::ServerHandle,
    task: tokio::task::JoinHandle<std::io::Result<()>>,
    tasks: web::Data<ProxyTasks>,
}

impl WireServer {
    fn start(fixture: &Fixture, cfg: Config) -> Self {
        let cfg = Arc::new(cfg);
        let db = fixture.db.clone();
        let tasks = web::Data::new(ProxyTasks::default());
        let server = HttpServer::new({
            let tasks = tasks.clone();
            move || {
                App::new()
                    .app_data(web::Data::new(db.clone()))
                    .app_data(web::Data::new(cfg.clone()))
                    .app_data(tasks.clone())
                    .wrap(JwtAuth {
                        config: cfg.clone(),
                        db: db.clone(),
                    })
                    .service(
                        web::scope("/api/v1")
                            .configure(routes::realtime::configure)
                            .configure(routes::streaming::configure),
                    )
            }
        })
        .bind(("127.0.0.1", 0))
        .unwrap();
        let address = server.addrs()[0];
        let server = server.run();
        let handle = server.handle();
        let task = actix_web::rt::spawn(server);
        Self {
            address,
            handle,
            task,
            tasks,
        }
    }

    async fn stop(self) {
        tokio::time::timeout(Duration::from_secs(5), self.tasks.close_all())
            .await
            .expect("proxy tasks stop");
        tokio::time::timeout(Duration::from_secs(5), self.handle.stop(true))
            .await
            .expect("HTTP server stops");
        tokio::time::timeout(Duration::from_secs(5), self.task)
            .await
            .expect("HTTP server task joined")
            .unwrap()
            .unwrap();
    }
}

async fn spawn_upstream(
    connections: usize,
    acknowledge_valid_prompt: bool,
) -> (std::net::SocketAddr, tokio::task::JoinHandle<()>) {
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
        .await
        .unwrap();
    let address = listener.local_addr().unwrap();
    let task = tokio::spawn(async move {
        for connection in 0..connections {
            let (socket, _) = listener.accept().await.unwrap();
            let mut socket = tokio_tungstenite::accept_async(socket).await.unwrap();
            let join = tokio::time::timeout(Duration::from_secs(5), socket.next())
                .await
                .expect("proxy must forward livekit_join")
                .expect("join frame")
                .expect("valid join frame");
            let join: Value = serde_json::from_str(join.to_text().unwrap()).unwrap();
            assert_eq!(join["type"], "livekit_join");
            socket
                .send(WsMessage::Text(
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
            while let Some(frame) = socket.next().await {
                let Ok(frame) = frame else { break };
                match frame {
                    WsMessage::Text(text) if acknowledge_valid_prompt => {
                        let command: Value = serde_json::from_str(&text).unwrap();
                        assert_eq!(command["type"], "prompt");
                        assert_eq!(command["prompt"], "still-connected");
                        socket
                            .send(WsMessage::Text(
                                json!({ "type": "prompt_ack", "success": true })
                                    .to_string()
                                    .into(),
                            ))
                            .await
                            .unwrap();
                    }
                    WsMessage::Close(_) => break,
                    _ => {}
                }
            }
        }
    });
    (address, task)
}

fn sdk_stream_uri(address: std::net::SocketAddr, credential: &str) -> String {
    // Decart 0.3.3 buildStreamUrl() uses this query-credential compatibility path.
    format!(
        "ws://{address}/api/v1/realtime/v1/stream?api_key={credential}&model=lucy-2.1&user_agent=decart-sdk-cpp%2F0.3.3"
    )
}

async fn connect_sdk(
    uri: &str,
) -> tokio_tungstenite::WebSocketStream<
    tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
> {
    let (socket, response) = tokio::time::timeout(
        Duration::from_secs(5),
        tokio_tungstenite::connect_async(uri),
    )
    .await
    .expect("SDK websocket handshake bounded")
    .expect("SDK websocket upgrades");
    assert_eq!(
        response.status().as_u16(),
        StatusCode::SWITCHING_PROTOCOLS.as_u16()
    );
    socket
}

async fn join_and_read_room_info(
    socket: &mut tokio_tungstenite::WebSocketStream<
        tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
    >,
) {
    socket
        .send(WsMessage::Text(
            json!({ "type": "livekit_join" }).to_string().into(),
        ))
        .await
        .unwrap();
    let room = tokio::time::timeout(Duration::from_secs(5), socket.next())
        .await
        .expect("room info bounded")
        .expect("room info frame")
        .expect("valid room info frame");
    let room: Value = serde_json::from_str(room.to_text().unwrap()).unwrap();
    assert_eq!(room["type"], "livekit_room_info");
}

async fn next_json(
    socket: &mut tokio_tungstenite::WebSocketStream<
        tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
    >,
) -> Value {
    let frame = tokio::time::timeout(Duration::from_secs(5), socket.next())
        .await
        .expect("next SDK event bounded")
        .expect("control socket remains open")
        .expect("valid websocket frame");
    serde_json::from_str(frame.to_text().unwrap()).expect("JSON control event")
}

async fn websocket_handshake_error(uri: &str) -> u16 {
    match tokio::time::timeout(
        Duration::from_secs(5),
        tokio_tungstenite::connect_async(uri),
    )
    .await
    .expect("rejected handshake bounded")
    {
        Err(tokio_tungstenite::tungstenite::Error::Http(response)) => {
            response.status().as_u16()
        }
        Err(error) => panic!("unexpected WebSocket error: {error}"),
        Ok(_) => panic!("handshake unexpectedly upgraded"),
    }
}

async fn rest_start(address: std::net::SocketAddr, token: &str, tier: &str) -> (u16, Value) {
    let response = tokio::time::timeout(
        Duration::from_secs(5),
        reqwest::Client::new()
            .post(format!("http://{address}/api/v1/streaming/session-start"))
            .header("Authorization", format!("Bearer {token}"))
            .header("X-Frontend-Id", "secondary")
            .json(&json!({ "model": "lucy-2.1", "tier": tier }))
            .send(),
    )
    .await
    .expect("REST admission bounded")
    .expect("REST admission response");
    let status = response.status().as_u16();
    let body = response.json::<Value>().await.unwrap();
    (status, body)
}

#[test]
fn shared_admission_threshold_is_max_of_minimum_and_effective_first_tick() {
    let mut cfg: Config = serde_json::from_value(json!({
        "mongodb_uri": "mongodb://127.0.0.1:27017",
        "jwt_secret": "rtc-admission-secret-not-for-production",
        "decart_api_key": "not-used",
        "rust_env": "test"
    }))
    .unwrap();
    cfg.min_credits_to_start = 5.0;
    cfg.credits_per_second = 6.0;
    cfg.hd_credit_multiplier = 1.5;

    for (tier, first_tick) in [("standard", 6.0), ("hd", 9.0)] {
        assert_eq!(required_credits_to_start(&cfg, tier), first_tick);
        assert!(!admission_credits_sufficient(
            first_tick - 0.001,
            &cfg,
            tier
        ));
        assert!(admission_credits_sufficient(first_tick, &cfg, tier));
        assert!(admission_credits_sufficient(
            first_tick + 0.001,
            &cfg,
            tier
        ));
    }

    // The first tick does not weaken a deliberately higher operator floor.
    cfg.min_credits_to_start = 12.0;
    assert_eq!(required_credits_to_start(&cfg, "standard"), 12.0);
    assert_eq!(required_credits_to_start(&cfg, "hd"), 12.0);
    assert!(!admission_credits_sufficient(11.999, &cfg, "hd"));
    assert!(admission_credits_sufficient(12.0, &cfg, "hd"));
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn rest_and_ws_enforce_standard_and_hd_first_tick_boundaries() {
    let fixture = Fixture::new("admit").await;
    let user = fixture.insert_user("rtc-admission@example.test").await;
    let token = fixture.access_token(&user);
    let (upstream_addr, upstream_task) = spawn_upstream(2, false).await;
    let mut cfg = fixture.cfg.clone();
    cfg.min_credits_to_start = 5.0;
    cfg.credits_per_second = 6.0;
    cfg.hd_credit_multiplier = 1.5;
    cfg.decart_signaling_url = format!("ws://{upstream_addr}/v1/stream");
    let server = WireServer::start(&fixture, cfg);

    // Expected values are intentionally independent of the helper under test.
    for (index, (tier, first_tick)) in [("standard", 6.0), ("hd", 9.0)].into_iter().enumerate() {
        fixture.set_balance(&user, first_tick - 0.001).await;
        let (rest_status, _) = rest_start(server.address, &token, tier).await;
        assert_eq!(rest_status, StatusCode::PAYMENT_REQUIRED.as_u16());

        let below_credential = format!("{:x}", index + 1).repeat(64);
        let below_intent = fixture
            .insert_intent(&user, &below_credential, tier)
            .await;
        let below_uri = sdk_stream_uri(server.address, &below_credential);
        assert_eq!(
            websocket_handshake_error(&below_uri).await,
            StatusCode::PAYMENT_REQUIRED.as_u16(),
            "{tier} WS must not admit with only the lower minimum balance"
        );
        assert!(fixture
            .sessions()
            .find_one(doc! {
                "_id": &below_intent,
                "handshake_consumed_at": { "$exists": false }
            })
            .await
            .unwrap()
            .is_some());

        fixture.set_balance(&user, first_tick).await;
        let (rest_status, start) = rest_start(server.address, &token, tier).await;
        assert_eq!(rest_status, StatusCode::OK.as_u16());
        let credential = start["api_key"].as_str().unwrap();
        let intent_id = start["session_id"].as_str().unwrap();
        assert_eq!(
            fixture
                .sessions()
                .find_one(doc! { "_id": intent_id })
                .await
                .unwrap()
                .unwrap()
                .get_str("tier")
                .unwrap(),
            tier
        );
        let mut socket = connect_sdk(&sdk_stream_uri(server.address, credential)).await;
        join_and_read_room_info(&mut socket).await;
        let _ = socket.close(None).await;
    }

    tokio::time::timeout(Duration::from_secs(5), upstream_task)
        .await
        .expect("both exact-boundary upstream sessions completed")
        .unwrap();
    server.stop().await;
    fixture.cleanup().await;
}

async fn configure_failpoint(
    admin: &mongodb::Database,
    fail_commands: &[&str],
    times: i32,
) -> Document {
    let spec = doc! {
        "configureFailPoint": "failCommand",
        "mode": { "times": times },
        "data": {
            "errorCode": 8000,
            "failCommands": fail_commands,
        },
    };
    admin.run_command(spec.clone()).await.expect("enable failCommand");
    spec
}

async fn disable_failpoint(admin: &mongodb::Database, spec: Document) {
    let mut off = spec;
    off.insert("mode", "off");
    admin.run_command(off).await.expect("disable failCommand");
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI with enableTestCommands=1"]
async fn mongo_failcommand_lookup_errors_do_not_revoke_healthy_realtime_sessions() {
    let fixture = Fixture::new("revoke").await;
    let user = fixture.insert_user("rtc-revocation@example.test").await;
    fixture
        .sessions()
        .insert_many(vec![
            doc! {
                "_id": "ws-healthy",
                "user_id": &user.id,
                "status": "generating",
                "started_at": Utc::now(),
            },
            doc! {
                "_id": "intent-healthy",
                "user_id": &user.id,
                "status": "live",
                "started_at": Utc::now(),
            },
        ])
        .await
        .unwrap();
    let admin = mongodb::Client::with_uri_str(&fixture.cfg.mongodb_uri)
        .await
        .unwrap()
        .database("admin");

    assert_eq!(
        check_session_revocation(
            &fixture.db,
            ProductId::Secondary,
            &user.id,
            "ws-healthy",
            Some("intent-healthy"),
            user.token_version,
            true,
        )
        .await,
        SessionRevocation::Continue
    );

    let count_failure = configure_failpoint(&admin, &["count", "aggregate"], 3).await;
    assert_eq!(
        tokio::time::timeout(
            Duration::from_secs(4),
            check_session_revocation(
                &fixture.db,
                ProductId::Secondary,
                &user.id,
                "ws-healthy",
                None,
                user.token_version,
                true,
            ),
        )
        .await
        .expect("WS-count failure budget is bounded"),
        SessionRevocation::Continue,
        "a failed count is not a successful zero-row count"
    );
    disable_failpoint(&admin, count_failure).await;

    let user_failure = configure_failpoint(&admin, &["find"], 3).await;
    assert_eq!(
        tokio::time::timeout(
            Duration::from_secs(4),
            check_session_revocation(
                &fixture.db,
                ProductId::Secondary,
                &user.id,
                "ws-healthy",
                None,
                user.token_version,
                true,
            ),
        )
        .await
        .expect("user-lookup failure budget is bounded"),
        SessionRevocation::Continue,
        "a failed user lookup is not proof of revocation"
    );
    disable_failpoint(&admin, user_failure).await;

    let intent_failure = configure_failpoint(&admin, &["count", "aggregate"], 3).await;
    assert_eq!(
        tokio::time::timeout(
            Duration::from_secs(4),
            check_live_intent_revocation(
                &fixture.db,
                ProductId::Secondary,
                &user.id,
                "intent-healthy",
            ),
        )
        .await
        .expect("intent-count failure budget is bounded"),
        SessionRevocation::Continue,
        "a failed intent count is not proof that the intent ended"
    );
    disable_failpoint(&admin, intent_failure).await;

    // Successful terminal evidence still terminates; only storage errors are nonfatal.
    fixture
        .sessions()
        .update_one(
            doc! { "_id": "ws-healthy" },
            doc! { "$set": { "status": "ended" } },
        )
        .await
        .unwrap();
    assert_eq!(
        check_session_revocation(
            &fixture.db,
            ProductId::Secondary,
            &user.id,
            "ws-healthy",
            None,
            user.token_version,
            true,
        )
        .await,
        SessionRevocation::End("session_ended")
    );
    fixture
        .sessions()
        .update_one(
            doc! { "_id": "ws-healthy" },
            doc! { "$set": { "status": "generating" } },
        )
        .await
        .unwrap();
    fixture
        .users()
        .update_one(
            doc! { "_id": &user.id },
            doc! { "$set": { "is_active": false } },
        )
        .await
        .unwrap();
    assert_eq!(
        check_session_revocation(
            &fixture.db,
            ProductId::Secondary,
            &user.id,
            "ws-healthy",
            None,
            user.token_version,
            true,
        )
        .await,
        SessionRevocation::End("session_revoked")
    );
    fixture
        .sessions()
        .update_one(
            doc! { "_id": "intent-healthy" },
            doc! { "$set": { "status": "ended" } },
        )
        .await
        .unwrap();
    assert_eq!(
        check_live_intent_revocation(
            &fixture.db,
            ProductId::Secondary,
            &user.id,
            "intent-healthy",
        )
        .await,
        SessionRevocation::End("intent_ended")
    );
    fixture.cleanup().await;
}

#[actix_web::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn decart_033_prompt_validation_failures_are_nonfatal_wire_acks() {
    let fixture = Fixture::new("wire").await;
    let user = fixture.insert_user("rtc-sdk-wire@example.test").await;
    let credential = "a".repeat(64);
    fixture
        .insert_intent(&user, &credential, "standard")
        .await;
    let (upstream_addr, upstream_task) = spawn_upstream(1, true).await;
    let mut cfg = fixture.cfg.clone();
    cfg.decart_signaling_url = format!("ws://{upstream_addr}/v1/stream");
    let server = WireServer::start(&fixture, cfg);
    let mut socket = connect_sdk(&sdk_stream_uri(server.address, &credential)).await;
    join_and_read_room_info(&mut socket).await;

    let too_long = "x".repeat(4001);
    socket
        .send(WsMessage::Text(
            json!({ "type": "prompt", "prompt": too_long })
                .to_string()
                .into(),
        ))
        .await
        .unwrap();
    let prompt_rejection = next_json(&mut socket).await;
    assert_eq!(
        prompt_rejection,
        json!({
            "type": "prompt_ack",
            "prompt": too_long,
            "success": false,
            "error": "prompt_too_long",
        })
    );

    socket
        .send(WsMessage::Text(
            json!({
                "type": "set_image",
                "image_data": "aGVsbG8=",
                "prompt": too_long,
            })
            .to_string()
            .into(),
        ))
        .await
        .unwrap();
    let image_rejection = next_json(&mut socket).await;
    assert_eq!(
        image_rejection,
        json!({ "type": "set_image_ack", "success": false, "error": "prompt_too_long" })
    );

    // v0.3.3 sendPrompt waits for PromptAck with the EXACT original prompt;
    // setImageData/setImageRef wait only for SetImageAck's type. The local
    // validation failures above therefore need prompt correlation only for
    // prompt. A successful subsequent command proves validation did not close
    // the socket and that neither rejected command reached the provider. The
    // fake provider deliberately omits prompt from its success ACK; the proxy
    // must restore it before the native waiter's exact-match check.
    socket
        .send(WsMessage::Text(
            json!({ "type": "prompt", "prompt": "still-connected" })
                .to_string()
                .into(),
        ))
        .await
        .unwrap();
    assert_eq!(
        next_json(&mut socket).await,
        json!({ "type": "prompt_ack", "prompt": "still-connected", "success": true })
    );

    let _ = socket.close(None).await;
    tokio::time::timeout(Duration::from_secs(5), upstream_task)
        .await
        .expect("upstream saw only join and the valid prompt")
        .unwrap();
    server.stop().await;
    fixture.cleanup().await;
}
