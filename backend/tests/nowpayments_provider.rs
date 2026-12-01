//! Offline NOWPayments response-contract regressions.

use livemorph_backend::services::nowpayments::CryptoInvoice;
use serde_json::{json, Value};

fn parse_invoice(body: Value) -> CryptoInvoice {
    serde_json::from_value(body).expect("NOWPayments invoice should deserialize")
}

#[test]
fn create_response_accepts_numeric_and_string_payment_ids() {
    let numeric = parse_invoice(json!({
        "payment_id": 6244155407_u64,
        "payment_status": "waiting",
        "pay_address": "TTestAddress",
        "pay_amount": 20.0,
        "pay_currency": "usdttrc20",
        "order_id": "order-create"
    }));
    let string = parse_invoice(json!({
        "payment_id": "6244155407",
        "payment_status": "waiting",
        "pay_address": "TTestAddress",
        "pay_amount": 20.0,
        "pay_currency": "usdttrc20",
        "order_id": "order-create"
    }));

    assert_eq!(numeric.payment_id, "6244155407");
    assert_eq!(string.payment_id, numeric.payment_id);
    assert_eq!(
        serde_json::to_value(numeric).unwrap()["payment_id"],
        json!("6244155407")
    );
}

#[test]
fn status_response_uses_the_same_canonical_decimal_payment_id() {
    let numeric = parse_invoice(json!({
        "payment_id": 6244155407_u64,
        "payment_status": "finished",
        "actually_paid": 20.0,
        "pay_amount": 20.0,
        "pay_currency": "usdttrc20",
        "order_id": "order-status"
    }));
    let string = parse_invoice(json!({
        "payment_id": "0006244155407",
        "payment_status": "finished",
        "actually_paid": 20.0,
        "pay_amount": 20.0,
        "pay_currency": "usdttrc20",
        "order_id": "order-status"
    }));

    assert_eq!(numeric.payment_id, "6244155407");
    assert_eq!(string.payment_id, numeric.payment_id);
}

#[test]
fn integer_payment_ids_do_not_lose_precision() {
    let invoice = parse_invoice(json!({
        "payment_id": u64::MAX,
        "payment_status": "waiting"
    }));
    assert_eq!(invoice.payment_id, u64::MAX.to_string());

    let larger_than_json_integer = parse_invoice(json!({
        "payment_id": "000184467440737095516160",
        "payment_status": "waiting"
    }));
    assert_eq!(larger_than_json_integer.payment_id, "184467440737095516160");
}

#[test]
fn fractional_negative_and_non_decimal_payment_ids_are_rejected() {
    for payment_id in [json!(1.5), json!(-1), json!("12x"), json!(""), Value::Null] {
        let result = serde_json::from_value::<CryptoInvoice>(json!({
            "payment_id": payment_id,
            "payment_status": "waiting"
        }));
        assert!(result.is_err(), "accepted invalid payment_id: {payment_id}");
    }
}
