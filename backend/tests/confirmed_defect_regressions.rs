//! Provider-free regressions for four confirmed backend defects.
//!
//! These tests call the same pure selection/validation/replay helpers used by
//! the handlers. They do not start a server, contact payment/OAuth/Decart
//! providers, or issue any MongoDB operation.

use actix_web::ResponseError;
use livemorph_backend::config::Config;
use livemorph_backend::routes::auth::{
    account_tombstone_update, oauth_cleanup_links, OAuthCleanupLinks,
};
use livemorph_backend::routes::credits::{burn_replay_response, burn_request_hash};
use livemorph_backend::routes::payments::users_for_order_location;
use mongodb::bson::{doc, Document};
use serde_json::{json, Value};

fn test_config(default_model: &str, allowlist: Option<&str>) -> Config {
    let mut cfg: Config = serde_json::from_value(json!({
        "mongodb_uri": "mongodb://127.0.0.1:27017",
        "jwt_secret": "unit-test-secret-unit-test-secret-unit-test-secret",
        "decart_api_key": "not-used",
        "rust_env": "development"
    }))
    .expect("minimal test config deserializes");
    cfg.decart_default_model = default_model.into();
    cfg.decart_allowed_models = allowlist.map(str::to_string);
    cfg
}

#[tokio::test]
async fn legacy_secondary_order_balance_uses_authoritative_lookup_location() {
    // Constructing a client and databases only builds local handles. No Mongo
    // operation is awaited, so this test needs neither a server nor a provider.
    let client = mongodb::Client::with_uri_str("mongodb://127.0.0.1:27017")
        .await
        .expect("local client options parse");
    let primary = client.database("primary_orders_test");
    let secondary = client.database("secondary_orders_test");

    // This is the stale value found on a legacy secondary order. The selector
    // deliberately has no product-field input: only `is_secondary` can choose.
    let stale_order = doc! { "product": "livemorph" };
    assert_eq!(stale_order.get_str("product").unwrap(), "livemorph");
    let selected = users_for_order_location(&primary, &secondary, true);
    assert_eq!(selected.namespace().db, "secondary_orders_test");
    assert_eq!(selected.name(), "users");

    let selected_primary = users_for_order_location(&primary, &secondary, false);
    assert_eq!(selected_primary.namespace().db, "primary_orders_test");
}

fn stored_burn(hash: &str, original: &Value) -> Document {
    doc! {
        // Current balances intentionally differ from the receipt: an exact
        // retry must not rebuild a response from these later values.
        "credit_balance": 1.0,
        "bonus_balance": 2.0,
        "burn_sessions": ["session-1"],
        "burn_receipts": [doc! {
            "session_id": "session-1",
            "request_hash": hash,
            "response": mongodb::bson::to_document(original).unwrap(),
        }],
    }
}

#[test]
fn burn_request_hash_binds_amount_and_reason() {
    let original = burn_request_hash(2.5, Some("generation"));
    assert_eq!(original, burn_request_hash(2.5, Some("generation")));
    assert_ne!(original, burn_request_hash(2.5001, Some("generation")));
    assert_ne!(original, burn_request_hash(2.5, Some("different-reason")));
    assert_ne!(original, burn_request_hash(2.5, None));
    assert_eq!(original.len(), 64);
}

#[test]
fn exact_burn_retry_returns_original_response() {
    let original = json!({
        "ok": true,
        "credit_balance": 70.0,
        "bonus_balance": 20.0,
        "total": 90.0,
        "product": "secondary"
    });
    let hash = burn_request_hash(10.0, Some("generation"));
    let user = stored_burn(&hash, &original);
    let before = user.clone();

    let replay = burn_replay_response(Some(&user), "session-1", &hash)
        .expect("exact retry is accepted")
        .expect("stored response is returned");
    assert_eq!(replay, original);
    assert_eq!(
        user, before,
        "replay classification never mutates user state"
    );
    assert_eq!(
        burn_replay_response(None, "session-1", &hash).unwrap(),
        None,
        "a missing receipt is a fresh request"
    );
}

#[test]
fn changed_burn_retry_is_409_and_does_not_mutate_receipt() {
    let original = json!({
        "ok": true,
        "credit_balance": 70.0,
        "bonus_balance": 20.0,
        "total": 90.0,
        "product": "secondary"
    });
    let original_hash = burn_request_hash(10.0, Some("generation"));
    let user = stored_burn(&original_hash, &original);
    let before = user.clone();

    for changed_hash in [
        burn_request_hash(11.0, Some("generation")),
        burn_request_hash(10.0, Some("changed-reason")),
    ] {
        let error = burn_replay_response(Some(&user), "session-1", &changed_hash)
            .expect_err("changed amount/reason must conflict");
        assert_eq!(error.status_code(), actix_web::http::StatusCode::CONFLICT);
        assert_eq!(
            user, before,
            "conflict path performs no state mutation/debit"
        );
    }

    // Old session-only rows have no trustworthy request hash. They must fail
    // closed rather than accepting a potentially changed amount or reason.
    let legacy = doc! { "burn_sessions": ["session-1"] };
    let error = burn_replay_response(Some(&legacy), "session-1", &original_hash)
        .expect_err("legacy unbound key must not accept a changed request");
    assert_eq!(error.status_code(), actix_web::http::StatusCode::CONFLICT);
}

#[test]
fn deletion_tombstone_clears_google_subject_and_preserves_revocation() {
    let update = account_tombstone_update("deleted+user-1@invalid.local");
    let unset = update.get_document("$unset").unwrap();
    assert!(unset.contains_key("google_sub"));

    let set = update.get_document("$set").unwrap();
    assert_eq!(
        set.get_str("email").unwrap(),
        "deleted+user-1@invalid.local"
    );
    assert!(!set.get_bool("is_active").unwrap());
    assert_eq!(set.get_i32("token_version").unwrap(), 999_999);
    assert_eq!(set.get_i32("active_sessions").unwrap(), 0);
    assert_eq!(set.get_f64("credit_balance").unwrap(), 0.0);
    assert_eq!(set.get_f64("bonus_balance").unwrap(), 0.0);
    assert!(!set.contains_key("google_sub"));
}

#[test]
fn deletion_links_oauth_tickets_to_results_and_grants() {
    let tickets = vec![
        doc! { "_id": "ticket-b", "verifier": "verifier-2" },
        doc! { "_id": "ticket-a", "verifier": "verifier-1" },
        // Duplicate linkage must not produce redundant cleanup values.
        doc! { "_id": "ticket-a", "verifier": "verifier-1" },
    ];
    assert_eq!(
        oauth_cleanup_links(&tickets),
        OAuthCleanupLinks {
            ticket_ids: vec!["ticket-a".into(), "ticket-b".into()],
            state_verifiers: vec!["verifier-1".into(), "verifier-2".into()],
        }
    );
}

#[test]
fn empty_default_model_is_rejected_in_every_allowlist_mode() {
    for allowlist in [None, Some(""), Some("lucy-2.1")] {
        let cfg = test_config(" \t ", allowlist);
        assert!(cfg.resolve_model(None).is_err());
        let error = cfg.validate().expect_err("empty default must fail at boot");
        assert!(error.contains("DECART_DEFAULT_MODEL"), "{error}");
    }
}

#[test]
fn default_model_validation_uses_session_resolution_in_every_mode() {
    for (allowlist, default, resolved) in [
        (None, "lucy-2.1", "lucy-2.1"),
        (Some(""), "lucy-2.6", "lucy-2.6"),
        (Some("lucy-2.6"), "lucy-latest", "lucy-2.6"),
        (Some("lucy-2.1,lucy-2.5"), "lucy-2.5", "lucy-2.5"),
    ] {
        let cfg = test_config(default, allowlist);
        assert_eq!(cfg.resolve_model(None).as_deref(), Ok(resolved));
        assert!(cfg.validate().is_ok(), "{:?}", cfg.validate().err());
    }

    for (allowlist, default) in [
        (None, "unknown-model"),
        (Some(""), "unknown-model"),
        (Some("lucy-2.6"), "lucy-2.1"),
    ] {
        let cfg = test_config(default, allowlist);
        assert!(cfg.resolve_model(None).is_err());
        assert!(cfg.validate().is_err());
    }
}
