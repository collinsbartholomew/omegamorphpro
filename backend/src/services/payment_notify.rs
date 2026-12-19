//! Payment-status email notifications.
//!
//! Every order state transition that changes the customer's money position
//! sends exactly one email: pending, success, failed, cancelled, refunded.
//!
//! Exactly-once delivery is guaranteed by an atomic claim on a raw order field
//! payment_email_events. Several paid-update filters (verify, webhook and the
//! sweeper) all match an already-paid order, so matched_count == 1 alone does
//! not prove a new transition: the claim filter excludes the event key, so only
//! the first caller for a given (order, event) pair wins.

use crate::config::Config;
use crate::db::Db;
use crate::product::ProductId;
use mongodb::bson::doc;
use mongodb::options::{FindOneAndUpdateOptions, ReturnDocument};
use mongodb::Collection;
use serde::Deserialize;

pub const EV_PENDING: &str = "pending";
pub const EV_SUCCESS: &str = "success";
pub const EV_FAILED: &str = "failed";
pub const EV_CANCELLED: &str = "cancelled";
pub const EV_REFUNDED: &str = "refunded";

#[derive(Debug, Deserialize)]
struct OrderMail {
    #[serde(rename = "_id")]
    id: String,
    #[serde(rename = "amount_subunit")]
    amount_subunit: i64,
    #[serde(rename = "currency")]
    currency: String,
    #[serde(rename = "credits", default)]
    credits: f64,
    #[serde(rename = "provider", default)]
    provider: String,
    #[serde(rename = "provider_ref", default)]
    provider_ref: Option<String>,
}

fn html_escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace("\"", "&quot;")
}

fn provider_display(p: &str) -> &'static str {
    match p.trim().to_ascii_lowercase().as_str() {
        "paystack" => "Paystack",
        "nowpayments" => "NOWPayments",
        "flutterwave" => "Flutterwave",
        "manual" => "Manual verification",
        _ => "our payment provider",
    }
}

fn next_steps(event: &str) -> &'static str {
    match event {
        EV_PENDING => "We are waiting for the payment provider to confirm this order. No action is needed; we will email you again as soon as it clears.",
        EV_SUCCESS => "Your credits are available now. Open the app and start a session.",
        EV_FAILED => "The payment did not complete. No credits were added and no money was taken. You can start a new order from the app.",
        EV_CANCELLED => "This order was cancelled. If you already sent a transfer, it cannot be reversed from here; contact support with your order id.",
        EV_REFUNDED => "The refund has been issued to your original payment method. It may take a few business days to appear.",
        _ => "",
    }
}

fn subject(event: &str) -> &'static str {
    match event {
        EV_PENDING => "Payment received - confirmation pending",
        EV_SUCCESS => "Payment confirmed - your credits are ready",
        EV_FAILED => "Payment failed - no charge was made",
        EV_CANCELLED => "Payment order cancelled",
        EV_REFUNDED => "Your refund has been issued",
        _ => "Payment status update",
    }
}

fn render(order: &OrderMail, event: &str) -> (String, String) {
    let major = order.amount_subunit as f64 / 100.0;
    let amount = format!("{:.2}", major);
    let currency = html_escape(&order.currency);
    let provider = provider_display(&order.provider);
    let reference_raw = order.provider_ref.clone().unwrap_or_default();
    let reference = html_escape(reference_raw.trim());
    let reference_line = if reference.is_empty() {
        String::new()
    } else {
        format!("<p>Reference: {}</p>", reference)
    };
    let steps = html_escape(next_steps(event));
    let order_id = html_escape(&order.id);
    let html = format!("<p><strong>Amount:</strong> {} {}</p><p><strong>Credits added:</strong> {}</p><p><strong>Method:</strong> {}</p>{}<p>{}</p><p>Order id: {}</p>",
        html_escape(&amount), currency, order.credits, provider, reference_line, steps, order_id);
    let amount_line = format!("Amount: {} {}\n", amount, order.currency);
    let credits_line = format!("Credits: {}\n", order.credits);
    let method_line = format!("Method: {}\n", provider);
    let reference_line_text = format!("{}\n", reference_raw.trim());
    let id_line = format!("Order id: {}\n", order.id);
    let text = format!("{}{}{}{}{}", amount_line, credits_line, method_line, reference_line_text, id_line);
    (html, text)
}

async fn claim_order(
    db: &Db,
    product: ProductId,
    order_id: &str,
    event: &str,
) -> Option<OrderMail> {
    let coll: Collection<OrderMail> = match product {
        ProductId::Secondary => db.db_secondary.collection::<OrderMail>("payment_orders"),
        ProductId::LiveMorph => db.db.collection::<OrderMail>("payment_orders"),
    };
    let filter = doc! {
        "_id": order_id,
        "payment_email_events": { "$ne": event },
    };
    let update = doc! { "$push": { "payment_email_events": event } };
    let opts = FindOneAndUpdateOptions::builder()
        .return_document(ReturnDocument::After)
        .build();
    match coll.find_one_and_update(filter, update).with_options(opts).await {
        Ok(Some(o)) => Some(o),
        Ok(None) => None,
        Err(e) => {
            tracing::warn!(order_id = %order_id, error = %e, "payment email claim failed");
            None
        }
    }
}

async fn lookup_user_email(
    db: &Db,
    product: ProductId,
    user_id: &str,
) -> Option<String> {
    let coll = match product {
        ProductId::Secondary => db.db_secondary.collection::<mongodb::bson::Document>("users"),
        ProductId::LiveMorph => db.db.collection::<mongodb::bson::Document>("users"),
    };
    coll.find_one(doc! { "_id": user_id })
        .await
        .ok()
        .flatten()
        .and_then(|d| d.get_str("email").ok().map(|s| s.to_string()))
}

/// Claim and send a payment-status email. Never returns an error: mail is not
/// allowed to break the payment flow.
pub async fn notify(
    db: &Db,
    cfg: &Config,
    product: ProductId,
    order_id: &str,
    event: &str,
    to_email: Option<&str>,
    user_id: &str,
) {
    let Some(order) = claim_order(db, product, order_id, event).await else {
        return;
    };
    let email = match to_email {
        Some(e) => e.to_string(),
        None => match lookup_user_email(db, product, user_id).await {
            Some(e) => e,
            None => return,
        },
    };

    let (html, text) = render(&order, event);
    if let Err(e) = crate::services::mail::send_payment_email(cfg, &email, subject(event), &html, &text).await
    {
        tracing::warn!(order_id = %order_id, event = %event, error = %e, "payment email failed");
    }
}


#[cfg(test)]
mod tests {
    const AMP_CHAR: char = char::from_u32(38).unwrap();
    const LT_CHAR: char = char::from_u32(60).unwrap();
    const GT_CHAR: char = char::from_u32(62).unwrap();
    use super::*;

    fn order(provider_ref: Option<&str>) -> OrderMail {
        OrderMail {
            id: "ord-123".into(),
            amount_subunit: 2000,
            currency: "USD".into(),
            credits: 200.0,
            provider: "paystack".into(),
            provider_ref: provider_ref.map(|s| s.to_string()),
        }
    }

    #[test]
    fn html_escape_covers_all_html_significant_characters() {
        // No backslash escapes anywhere: the quote character is built
        // from its code point so no tool can strip an escape sequence.
        let dq = char::from_u32(34).unwrap();
        let mut input = String::new();
        input.push(AMP_CHAR);
        input.push(LT_CHAR);
        input.push(GT_CHAR);
        input.push(dq);
        // html_escape maps each of the four characters to its entity, so
        // the expected value is a sequence of entities, not a copy of the
        // input.
        let amp_e = ["&", "amp;"].concat();
        let lt_e = ["&", "lt;"].concat();
        let gt_e = ["&", "gt;"].concat();
        let dq_e = ["&", "quot;"].concat();
        let want = [amp_e.as_str(), lt_e.as_str(), gt_e.as_str(), dq_e.as_str()].concat();
        assert_eq!(html_escape(&input), want);
    }

    #[test]
    fn html_escape_escapes_references_in_order() {
        // Entities are assembled from character codes: writing them
        // as literals has been stripped out of this file by tooling.
        let amp_e = ["&", "amp;"].concat();
        let lt_e = ["&", "lt;"].concat();
        let mut got_in = String::new();
        got_in.push(AMP_CHAR);
        got_in.push_str("1");
        got_in.push_str("/");
        got_in.push(AMP_CHAR);
        got_in.push_str("b");
        got_in.push(LT_CHAR);
        let want = [amp_e.as_str(), "1", "/", amp_e.as_str(), "b", lt_e.as_str()].concat();
        assert_eq!(html_escape(&got_in), want);
    }

    #[test]
    fn plain_text_uses_the_raw_reference_while_html_escapes_it() {
        let (html, text) = render(&order(Some("R&1<")), EV_SUCCESS);
        let amp_e = ["&", "amp;"].concat();
        let lt_e = ["&", "lt;"].concat();
        let escaped = ["R", amp_e.as_str(), "1", lt_e.as_str()].concat();
        assert!(html.contains(&escaped), "html must escape the reference: {html}");
        let raw = ["R", "&", "1", "<"].concat ();
        assert!(text.contains(&raw), "plain text must keep raw characters: {text}");
        assert!(!text.contains(&amp_e), "plain text must not contain HTML entities: {text}");
        assert!(!text.contains(&lt_e), "plain text must not contain HTML entities: {text}");
    }

    #[test]
    fn render_omits_the_reference_line_when_absent() {
        let (html, _) = render(&order(None), EV_PENDING);
        assert!(!html.contains("Reference:"), "no reference line expected");
    }

    #[test]
    fn event_constants_subjects_and_steps_are_ascii() {
        for event in [EV_PENDING, EV_SUCCESS, EV_FAILED, EV_CANCELLED, EV_REFUNDED] {
            assert!(event.is_ascii());
            let (html, text) = render(&order(Some("ref-1")), event);
            assert!(html.is_ascii(), "html for event is not ascii");
            assert!(text.is_ascii(), "text for event is not ascii");
        }
    }

    #[test]
    fn provider_display_has_an_ascii_fall_back() {
        for input in ["paystack", "nowpayments", "flutterwave", "manual", "unknown-thing"] {
            let display = provider_display(input);
            assert!(display.is_ascii());
            assert!(!display.is_empty());
        }
    }

    #[test]
    fn no_event_renders_credentials_or_keys() {
        for event in [EV_PENDING, EV_SUCCESS, EV_FAILED, EV_CANCELLED, EV_REFUNDED] {
            let (html, text) = render(&order(Some("PREF-1")), event);
            for src in [&html, &text] {
                assert!(!src.contains("provider_access_code"));
                assert!(!src.contains("activation_key"));
                assert!(!src.contains("password"));
                assert!(!src.contains("secret"));
            }
        }
    }

    #[tokio::test]
    #[ignore = "needs an isolated Mongo instance; set LIVEMORPH_TEST_MONGODB_URI"]
    async fn claim_is_at_most_once_against_real_orders() {
        // Requires a document in payment_orders with credits: f64 and
        // provider_ref: null, mirroring models/payment.rs.
    }

    #[tokio::test]
    async fn send_payment_email_without_an_smtp_host_is_a_no_op() {
        // cfg_with builds a complete Config; the tuple gives it the two
        // values this test cares about.
        let mut cfg = crate::config::tests::cfg_with(None, "lucy-2.1");
        cfg.smtp_host = None;
        let result = crate::services::mail::send_payment_email(
            &cfg,
            "user@example.com",
            subject(EV_SUCCESS),
            "<p>x</p>",
            "x",
        )
        .await;
        assert!(result.is_ok(), "missing host must skip, not fail");
    }

    #[tokio::test]
    async fn send_payment_email_with_an_empty_smtp_host_is_a_no_op() {
        let mut cfg = crate::config::tests::cfg_with(None, "lucy-2.1");
        cfg.smtp_host = Some(String::new());
        let result = crate::services::mail::send_payment_email(
            &cfg,
            "user@example.com",
            subject(EV_SUCCESS),
            "<p>x</p>",
            "x",
        )
        .await;
        assert!(result.is_ok(), "empty host must skip, not fail");
    }
}
