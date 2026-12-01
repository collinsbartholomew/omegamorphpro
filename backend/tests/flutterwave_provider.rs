//! Offline Flutterwave verification-selection regressions.

use livemorph_backend::error::AppError;
use livemorph_backend::services::flutterwave::{
    select_successful_transaction, FlutterwaveVerifyData,
};

fn transaction(id: i64, tx_ref: &str, status: &str) -> FlutterwaveVerifyData {
    FlutterwaveVerifyData {
        id: Some(id),
        tx_ref: Some(tx_ref.to_string()),
        amount: Some(20.0),
        currency: Some("USD".to_string()),
        status: Some(status.to_string()),
    }
}

#[test]
fn failed_and_pending_attempts_never_hide_a_success() {
    let orderings = [
        ["failed", "pending", "successful"],
        ["failed", "successful", "pending"],
        ["pending", "failed", "successful"],
        ["pending", "successful", "failed"],
        ["successful", "failed", "pending"],
        ["successful", "pending", "failed"],
    ];

    for statuses in orderings {
        let expected_id = statuses
            .iter()
            .position(|status| *status == "successful")
            .unwrap() as i64
            + 1;
        let mut items = vec![transaction(99, "another-reference", "successful")];
        items.extend(
            statuses
                .iter()
                .enumerate()
                .map(|(index, status)| transaction(index as i64 + 1, "order-reference", status)),
        );

        let selected = select_successful_transaction(items, "order-reference")
            .unwrap_or_else(|error| panic!("failed ordering {statuses:?}: {error}"));
        assert_eq!(selected.id, Some(expected_id), "ordering: {statuses:?}");
        assert_eq!(selected.tx_ref.as_deref(), Some("order-reference"));
    }
}

#[test]
fn successful_status_matching_is_case_insensitive() {
    let items = vec![
        transaction(1, "order-reference", "pending"),
        transaction(2, "order-reference", "SUCCESSFUL"),
    ];
    let selected = select_successful_transaction(items, "order-reference").unwrap();
    assert_eq!(selected.id, Some(2));
}

#[test]
fn duplicate_successes_are_rejected_regardless_of_order() {
    let duplicate_sets = [
        vec![
            transaction(1, "order-reference", "successful"),
            transaction(2, "order-reference", "successful"),
        ],
        vec![
            transaction(2, "order-reference", "successful"),
            transaction(1, "order-reference", "failed"),
            transaction(1, "order-reference", "successful"),
        ],
        vec![
            transaction(1, "order-reference", "successful"),
            transaction(1, "order-reference", "successful"),
        ],
    ];

    for items in duplicate_sets {
        let error = select_successful_transaction(items, "order-reference")
            .expect_err("multiple successful records must be ambiguous");
        assert!(
            matches!(
                &error,
                AppError::BadRequest(message) if message == "ambiguous successful transactions"
            ),
            "unexpected error: {error}"
        );
    }
}

#[test]
fn matching_reference_without_success_is_not_verified() {
    let error = select_successful_transaction(
        vec![
            transaction(1, "order-reference", "failed"),
            transaction(2, "order-reference", "pending"),
            transaction(3, "another-reference", "successful"),
        ],
        "order-reference",
    )
    .expect_err("failed and pending records cannot verify a payment");
    assert!(matches!(
        error,
        AppError::BadRequest(ref message) if message == "payment was not successful"
    ));

    let error = select_successful_transaction(
        vec![transaction(1, "another-reference", "successful")],
        "order-reference",
    )
    .expect_err("another reference cannot verify a payment");
    assert!(matches!(
        error,
        AppError::BadRequest(ref message) if message == "transaction not found"
    ));
}
