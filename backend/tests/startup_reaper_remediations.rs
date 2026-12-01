//! Focused execution regressions for startup orphan cleanup and the reaper's
//! durable stop/ack admission barrier.
//!
//! Run against an isolated MongoDB (never a development database):
//!
//! LIVEMORPH_TEST_MONGODB_URI=mongodb://127.0.0.1:27017 \
//!   cargo test --test startup_reaper_remediations -- --ignored --test-threads=1

use std::time::Duration;

use chrono::Utc;
use livemorph_backend::models::User;
use livemorph_backend::realtime::ProxyTasks;
use livemorph_backend::routes::streaming::{
    acknowledge_single_instance_startup_stops, claim_session_slot, cleanup_startup_orphans,
    finish_pending_session_stop, reap_stale_sessions, reconcile_session_slot_claims,
    reconcile_stopping_session_ids_with_tasks,
};
use mongodb::bson::{doc, Bson, Document};
use uuid::Uuid;

const TEST_TIMEOUT: Duration = Duration::from_secs(30);

struct Fixture {
    db: mongodb::Database,
    uri: String,
}

impl Fixture {
    async fn new(label: &str) -> Self {
        let uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI")
            .expect("set LIVEMORPH_TEST_MONGODB_URI to an isolated MongoDB");
        let client = mongodb::Client::with_uri_str(&uri)
            .await
            .expect("isolated MongoDB URI parses");
        let suffix = Uuid::new_v4().simple().to_string();
        Self {
            db: client.database(&format!("startup_reaper_{label}_{suffix}")),
            uri,
        }
    }

    fn sessions(&self) -> mongodb::Collection<Document> {
        self.db.collection("sessions")
    }

    fn raw_users(&self) -> mongodb::Collection<Document> {
        self.db.collection("users")
    }

    fn users(&self) -> mongodb::Collection<User> {
        self.raw_users().clone_with_type()
    }

    async fn insert_user(&self, id: &str, active_sessions: i32) {
        let mut user = User::new(format!("{id}@example.test"), None, 0.0);
        user.id = id.to_string();
        user.active_sessions = active_sessions;
        self.users()
            .insert_one(user)
            .await
            .expect("insert complete user for typed healer reads");
    }

    async fn insert_session(
        &self,
        id: &str,
        user_id: &str,
        activity_age_seconds: i64,
        fields: Document,
    ) {
        let mut row = doc! { "_id": id, "user_id": user_id };
        row.extend(activity_fields(activity_age_seconds));
        row.extend(fields);
        self.sessions()
            .insert_one(row)
            .await
            .expect("insert session");
    }

    async fn session(&self, id: &str) -> Document {
        self.sessions()
            .find_one(doc! { "_id": id })
            .await
            .expect("session lookup")
            .expect("session exists")
    }

    async fn user(&self, id: &str) -> Document {
        self.raw_users()
            .find_one(doc! { "_id": id })
            .await
            .expect("user lookup")
            .expect("user exists")
    }

    async fn cleanup(&self) {
        self.db.drop().await.expect("drop isolated test database");
    }
}

fn integer(row: &Document, field: &str) -> i64 {
    match row.get(field) {
        Some(Bson::Int32(value)) => i64::from(*value),
        Some(Bson::Int64(value)) => *value,
        _ => panic!("missing integer field {field}"),
    }
}

fn stopping_ids(row: &Document) -> Vec<String> {
    row.get_array("stopping_session_ids")
        .map(|ids| {
            ids.iter()
                .filter_map(|id| id.as_str().map(str::to_owned))
                .collect()
        })
        .unwrap_or_default()
}

fn activity_fields(age_seconds: i64) -> Document {
    let at = bson::DateTime::from_chrono(Utc::now() - chrono::Duration::seconds(age_seconds));
    doc! { "started_at": at, "last_activity_at": at }
}

async fn assert_admission_blocked(fixture: &Fixture, user_id: &str) {
    assert_eq!(
        claim_session_slot(&fixture.users(), user_id, 1)
            .await
            .expect("claim attempt")
            .matched_count,
        0,
        "a pending old-upstream stop must block replacement admission"
    );
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn startup_uses_credential_and_intent_timeouts_and_preserves_heartbeats() {
    tokio::time::timeout(TEST_TIMEOUT, async {
        let fixture = Fixture::new("lifetimes").await;
        fixture.insert_user("lifetimes-user", 0).await;
        let user_id = "lifetimes-user";

        // This row reproduces defect A: its activity is older than 90 seconds,
        // but its unconsumed 300-second credential is still valid.
        fixture
            .insert_session(
                "intent-valid",
                user_id,
                120,
                doc! {
                    "status": "live",
                    "instance_id": "this-replica",
                    "handshake_expires_at": bson::DateTime::from_chrono(
                        Utc::now() + chrono::Duration::seconds(180),
                    ),
                },
            )
            .await;
        fixture
            .insert_session(
                "intent-expired",
                user_id,
                301,
                doc! {
                    "status": "live",
                    "handshake_expires_at": bson::DateTime::from_chrono(
                        Utc::now() - chrono::Duration::seconds(1),
                    ),
                },
            )
            .await;
        fixture
            .insert_session(
                "legacy-intent-valid",
                user_id,
                299,
                doc! { "status": "live" },
            )
            .await;
        fixture
            .insert_session(
                "legacy-intent-expired",
                user_id,
                301,
                doc! { "status": "live" },
            )
            .await;
        fixture
            .insert_session(
                "connected-intent-quiet",
                user_id,
                120,
                doc! {
                    "status": "live",
                    "handshake_consumed_at": bson::DateTime::from_chrono(Utc::now()),
                    "handshake_expires_at": bson::DateTime::from_chrono(
                        Utc::now() - chrono::Duration::seconds(1),
                    ),
                },
            )
            .await;
        fixture
            .insert_session(
                "connected-intent-stale",
                user_id,
                301,
                doc! {
                    "status": "live",
                    "handshake_consumed_at": bson::DateTime::from_chrono(Utc::now()),
                },
            )
            .await;

        // Another replica's quiet but heartbeating WS must survive startup.
        fixture
            .insert_session(
                "ws-other-fresh",
                user_id,
                30,
                doc! {
                    "status": "generating",
                    "instance_id": "another-replica",
                    "slot_claimed": false,
                },
            )
            .await;
        // Legacy rows have no instance id. Old started_at must not override a
        // fresh heartbeat from another still-running replica.
        fixture
            .insert_session(
                "ws-legacy-fresh",
                user_id,
                30,
                doc! {
                    "status": "generating",
                    "slot_claimed": false,
                    "started_at": bson::DateTime::from_chrono(
                        Utc::now() - chrono::Duration::minutes(30),
                    ),
                },
            )
            .await;
        fixture
            .insert_session(
                "ws-other-stale",
                user_id,
                120,
                doc! {
                    "status": "generating",
                    "instance_id": "another-replica",
                    "slot_claimed": false,
                },
            )
            .await;
        // A row owned by this process is orphaned even with a fresh heartbeat:
        // startup has destroyed the process's previous sockets.
        fixture
            .insert_session(
                "ws-owned-fresh",
                user_id,
                0,
                doc! {
                    "status": "connecting",
                    "instance_id": "this-replica",
                    "slot_claimed": false,
                },
            )
            .await;

        let tasks = ProxyTasks::default();
        let (fresh_tx, fresh_rx) = tokio::sync::watch::channel(false);
        let (stale_tx, stale_rx) = tokio::sync::watch::channel(false);
        let (owned_tx, owned_rx) = tokio::sync::watch::channel(false);
        tasks.register_stop_only("ws-other-fresh", fresh_tx);
        tasks.register_stop_only("ws-other-stale", stale_tx);
        tasks.register_stop_only("ws-owned-fresh", owned_tx);

        let transitioned = cleanup_startup_orphans(
            &fixture.sessions(),
            &fixture.users(),
            Some(&tasks),
            Utc::now(),
            "this-replica",
            false,
        )
        .await
        .expect("startup cleanup succeeds");
        assert_eq!(transitioned, 5);

        for id in [
            "intent-valid",
            "legacy-intent-valid",
            "connected-intent-quiet",
            "ws-other-fresh",
            "ws-legacy-fresh",
        ] {
            assert_ne!(
                fixture.session(id).await.get_str("status").unwrap(),
                "ended",
                "{id} must survive startup cleanup"
            );
        }
        for id in [
            "intent-expired",
            "legacy-intent-expired",
            "connected-intent-stale",
            "ws-other-stale",
            "ws-owned-fresh",
        ] {
            let row = fixture.session(id).await;
            assert_eq!(row.get_str("status").unwrap(), "ended", "{id}");
            assert_eq!(row.get_str("end_reason").unwrap(), "server_restart");
        }
        assert!(!*fresh_rx.borrow(), "fresh other-replica WS was stopped");
        assert!(*stale_rx.borrow(), "stale WS did not receive stop");
        assert!(*owned_rx.borrow(), "owned WS did not receive stop");

        // Live intents and explicitly unclaimed WS rows never owned a slot.
        assert_eq!(integer(&fixture.user(user_id).await, "active_sessions"), 0);
        assert!(stopping_ids(&fixture.user(user_id).await).is_empty());
        fixture.cleanup().await;
    })
    .await
    .expect("startup lifetime regression exceeded hard timeout");
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn reaper_stop_ack_blocks_replacement_until_old_upstream_ack() {
    tokio::time::timeout(TEST_TIMEOUT, async {
        let fixture = Fixture::new("reapack").await;
        fixture.insert_user("reaper-user", 1).await;
        fixture
            .insert_session(
                "reaper-old-ws",
                "reaper-user",
                601,
                doc! {
                    "status": "generating",
                    "instance_id": "replica-a",
                    "slot_claimed": true,
                },
            )
            .await;
        let tasks = ProxyTasks::default();
        let (stop_tx, stop_rx) = tokio::sync::watch::channel(false);
        tasks.register_stop_only("reaper-old-ws", stop_tx);

        assert_eq!(
            reap_stale_sessions(
                &fixture.sessions(),
                &fixture.users(),
                Some(&tasks),
                Utc::now() - chrono::Duration::minutes(10),
            )
            .await
            .expect("reaper succeeds"),
            1
        );
        assert!(*stop_rx.borrow(), "reaper did not interrupt old upstream");

        let ended = fixture.session("reaper-old-ws").await;
        assert_eq!(ended.get_str("status").unwrap(), "ended");
        assert_eq!(ended.get_str("end_reason").unwrap(), "reaper_timeout");
        assert!(ended.get_bool("stop_pending").unwrap());
        assert!(ended.get_datetime("stop_pending_at").is_ok());
        let user = fixture.user("reaper-user").await;
        assert_eq!(integer(&user, "active_sessions"), 0);
        assert_eq!(stopping_ids(&user), vec!["reaper-old-ws"]);

        // This is the replacement race: active_sessions already has capacity,
        // but the durable stopping id must keep admission closed until teardown.
        assert_admission_blocked(&fixture, "reaper-user").await;
        assert!(finish_pending_session_stop(
            &fixture.sessions(),
            &fixture.users(),
            "reaper-user",
            "reaper-old-ws",
        )
        .await
        .expect("proxy acknowledgement"));
        let acknowledged = fixture.session("reaper-old-ws").await;
        assert!(!acknowledged.get_bool("stop_pending").unwrap());
        assert!(acknowledged.get_datetime("stopped_at").is_ok());
        assert!(!acknowledged.contains_key("stop_pending_at"));
        assert!(stopping_ids(&fixture.user("reaper-user").await).is_empty());
        assert_eq!(
            claim_session_slot(&fixture.users(), "reaper-user", 1)
                .await
                .expect("replacement claim")
                .matched_count,
            1,
            "acknowledged teardown must reopen admission"
        );
        fixture.cleanup().await;
    })
    .await
    .expect("reaper acknowledgement regression exceeded hard timeout");
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn startup_bulk_path_releases_each_slot_once_behind_stop_barriers() {
    tokio::time::timeout(TEST_TIMEOUT, async {
        let fixture = Fixture::new("bulkack").await;
        fixture.insert_user("bulk-user", 2).await;
        for (id, status) in [("bulk-ws-a", "connecting"), ("bulk-ws-b", "generating")] {
            fixture
                .insert_session(
                    id,
                    "bulk-user",
                    0,
                    doc! {
                        "status": status,
                        "instance_id": "this-replica",
                        "slot_claimed": true,
                    },
                )
                .await;
        }
        fixture
            .insert_session(
                "bulk-unclaimed-ws",
                "bulk-user",
                0,
                doc! {
                    "status": "connecting",
                    "instance_id": "this-replica",
                    "slot_claimed": false,
                },
            )
            .await;
        fixture
            .insert_session(
                "bulk-expired-intent",
                "bulk-user",
                301,
                doc! {
                    "status": "live",
                    "handshake_expires_at": bson::DateTime::from_chrono(
                        Utc::now() - chrono::Duration::seconds(1),
                    ),
                },
            )
            .await;

        let tasks = ProxyTasks::default();
        let (a_tx, a_rx) = tokio::sync::watch::channel(false);
        let (b_tx, b_rx) = tokio::sync::watch::channel(false);
        tasks.register_stop_only("bulk-ws-a", a_tx);
        tasks.register_stop_only("bulk-ws-b", b_tx);
        assert_eq!(
            cleanup_startup_orphans(
                &fixture.sessions(),
                &fixture.users(),
                Some(&tasks),
                Utc::now(),
                "this-replica",
                false,
            )
            .await
            .expect("bulk startup cleanup"),
            4
        );
        assert!(*a_rx.borrow() && *b_rx.borrow());
        let user = fixture.user("bulk-user").await;
        assert_eq!(integer(&user, "active_sessions"), 0);
        let mut ids = stopping_ids(&user);
        ids.sort();
        assert_eq!(ids, vec!["bulk-ws-a", "bulk-ws-b"]);
        assert!(!fixture
            .session("bulk-unclaimed-ws")
            .await
            .get_bool("stop_pending")
            .unwrap());
        assert!(!fixture
            .session("bulk-expired-intent")
            .await
            .get_bool("stop_pending")
            .unwrap());

        assert_admission_blocked(&fixture, "bulk-user").await;
        assert!(finish_pending_session_stop(
            &fixture.sessions(),
            &fixture.users(),
            "bulk-user",
            "bulk-ws-a",
        )
        .await
        .unwrap());
        assert_admission_blocked(&fixture, "bulk-user").await;
        assert!(finish_pending_session_stop(
            &fixture.sessions(),
            &fixture.users(),
            "bulk-user",
            "bulk-ws-b",
        )
        .await
        .unwrap());
        assert_eq!(
            claim_session_slot(&fixture.users(), "bulk-user", 1)
                .await
                .unwrap()
                .matched_count,
            1
        );

        // A later startup/reaper pass cannot re-release either old slot.
        assert_eq!(
            cleanup_startup_orphans(
                &fixture.sessions(),
                &fixture.users(),
                Some(&tasks),
                Utc::now(),
                "this-replica",
                false,
            )
            .await
            .unwrap(),
            0
        );
        assert_eq!(
            integer(&fixture.user("bulk-user").await, "active_sessions"),
            1
        );
        assert!(stopping_ids(&fixture.user("bulk-user").await).is_empty());
        fixture.cleanup().await;
    })
    .await
    .expect("startup bulk regression exceeded hard timeout");
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI with enableTestCommands=1"]
async fn interrupted_stop_tail_signals_and_recovers_without_opening_unacknowledged_upstream() {
    tokio::time::timeout(TEST_TIMEOUT, async {
        let fixture = Fixture::new("stopfail").await;
        fixture.insert_user("stop-failure-user", 1).await;
        fixture
            .insert_session(
                "stop-failure-ws",
                "stop-failure-user",
                601,
                doc! {
                    "status": "generating",
                    "instance_id": "replica-a",
                    "slot_claimed": true,
                },
            )
            .await;
        let tasks = ProxyTasks::default();
        let (stop_tx, stop_rx) = tokio::sync::watch::channel(false);
        tasks.register_stop_only("stop-failure-ws", stop_tx);
        let admin = mongodb::Client::with_uri_str(&fixture.uri)
            .await
            .unwrap()
            .database("admin");
        let fail_update = doc! {
            "configureFailPoint": "failCommand",
            "mode": { "times": 1 },
            "data": { "errorCode": 8000, "failCommands": ["update"] },
        };
        admin.run_command(fail_update.clone()).await.unwrap();
        let interrupted = reap_stale_sessions(
            &fixture.sessions(),
            &fixture.users(),
            Some(&tasks),
            Utc::now() - chrono::Duration::minutes(10),
        )
        .await;
        assert!(interrupted.is_err(), "the user-side durable tail is injected to fail");
        admin
            .run_command(doc! {
                "configureFailPoint": "failCommand",
                "mode": "off",
                "data": { "errorCode": 8000, "failCommands": ["update"] },
            })
            .await
            .unwrap();

        assert!(
            *stop_rx.borrow(),
            "an interrupted durable tail must not suppress the proxy stop signal"
        );
        let ended = fixture.session("stop-failure-ws").await;
        assert_eq!(ended.get_str("status").unwrap(), "ended");
        assert!(ended.get_bool("stop_pending").unwrap());
        let user = fixture.user("stop-failure-user").await;
        assert_eq!(integer(&user, "active_sessions"), 1);
        assert!(stopping_ids(&user).is_empty());
        assert_admission_blocked(&fixture, "stop-failure-user").await;
        assert_eq!(
            reconcile_session_slot_claims(&fixture.sessions(), &fixture.users())
                .await
                .unwrap(),
            0,
            "the slot healer must fail closed on an unacknowledged ended row"
        );
        assert_eq!(
            integer(&fixture.user("stop-failure-user").await, "active_sessions"),
            1
        );

        // Simulate recovery long after the process/registry entry is gone. The
        // row-side scan reconstructs the missing user barrier, but age alone is
        // not proof that a remote upstream closed and must not synthesize ACK.
        fixture
            .sessions()
            .update_one(
                doc! { "_id": "stop-failure-ws" },
                doc! { "$set": {
                    "stop_pending_at": bson::DateTime::from_chrono(
                        Utc::now() - chrono::Duration::hours(2),
                    ),
                } },
            )
            .await
            .unwrap();
        let empty_registry = ProxyTasks::default();
        assert_eq!(
            reconcile_stopping_session_ids_with_tasks(
                &fixture.sessions(),
                &fixture.users(),
                Some(&empty_registry),
                Utc::now() - chrono::Duration::hours(1),
            )
            .await
            .unwrap(),
            1
        );
        assert_eq!(
            stopping_ids(&fixture.user("stop-failure-user").await),
            vec!["stop-failure-ws"]
        );
        assert!(fixture
            .session("stop-failure-ws")
            .await
            .get_bool("stop_pending")
            .unwrap());
        assert_admission_blocked(&fixture, "stop-failure-user").await;

        assert!(finish_pending_session_stop(
            &fixture.sessions(),
            &fixture.users(),
            "stop-failure-user",
            "stop-failure-ws",
        )
        .await
        .unwrap());
        assert!(stopping_ids(&fixture.user("stop-failure-user").await).is_empty());
        assert!(!fixture
            .session("stop-failure-ws")
            .await
            .get_bool("stop_pending")
            .unwrap());
        // The interrupted decrement never landed. Once real teardown ACK is
        // durable, the ordinary CAS healer can safely repair that stale count.
        assert_admission_blocked(&fixture, "stop-failure-user").await;
        assert_eq!(
            reconcile_session_slot_claims(&fixture.sessions(), &fixture.users())
                .await
                .unwrap(),
            1
        );
        assert_eq!(
            claim_session_slot(&fixture.users(), "stop-failure-user", 1)
                .await
                .unwrap()
                .matched_count,
            1
        );
        fixture.cleanup().await;
    })
    .await
    .expect("interrupted stop-tail regression exceeded hard timeout");
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB"]
async fn single_instance_restart_acknowledges_dead_owner_and_admits_replacement() {
    tokio::time::timeout(TEST_TIMEOUT, async {
        let fixture = Fixture::new("restart").await;
        fixture.insert_user("restart-active", 1).await;
        fixture
            .insert_session(
                "restart-active-ws",
                "restart-active",
                600,
                doc! {
                    "status": "generating",
                    "instance_id": "dead-replica",
                    "slot_claimed": true,
                },
            )
            .await;
        fixture.insert_user("restart-tail", 1).await;
        fixture
            .insert_session(
                "restart-tail-ws",
                "restart-tail",
                600,
                doc! {
                    "status": "ended",
                    "instance_id": "dead-replica",
                    "slot_claimed": true,
                    "stop_pending": true,
                },
            )
            .await;
        let empty_registry = ProxyTasks::default();
        assert_eq!(
            cleanup_startup_orphans(
                &fixture.sessions(),
                &fixture.users(),
                Some(&empty_registry),
                Utc::now(),
                "new-replica",
                true,
            )
            .await
            .unwrap(),
            1
        );
        assert!(fixture.session("restart-active-ws").await.get_bool("stop_pending").unwrap());
        assert_admission_blocked(&fixture, "restart-active").await;
        assert_admission_blocked(&fixture, "restart-tail").await;

        assert_eq!(
            acknowledge_single_instance_startup_stops(&fixture.sessions(), &fixture.users())
                .await
                .unwrap(),
            2
        );
        for id in ["restart-active-ws", "restart-tail-ws"] {
            assert!(!fixture.session(id).await.get_bool("stop_pending").unwrap());
        }
        for user_id in ["restart-active", "restart-tail"] {
            assert!(stopping_ids(&fixture.user(user_id).await).is_empty());
        }
        assert_eq!(
            reconcile_session_slot_claims(&fixture.sessions(), &fixture.users())
                .await
                .unwrap(),
            1
        );
        for user_id in ["restart-active", "restart-tail"] {
            assert_eq!(
                claim_session_slot(&fixture.users(), user_id, 1)
                    .await
                    .unwrap()
                    .matched_count,
                1
            );
        }
        fixture.cleanup().await;
    })
    .await
    .expect("single-instance restart regression exceeded hard timeout");
}
