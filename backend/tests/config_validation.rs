use livemorph_backend::config::Config;
use livemorph_backend::models::TokenPackage;
use livemorph_backend::services::billing::{funding_analysis, underfunded_packs};
use livemorph_backend::services::plans::{ACTIVATION_PLANS, CREDIT_PLANS};
use serde_json::json;

fn base_cfg() -> Config {
    serde_json::from_value(json!({
        "mongodb_uri": "mongodb://127.0.0.1:27017",
        "jwt_secret": "config-validation-secret-not-for-production-0123456789",
        "decart_api_key": "not-used",
        "rust_env": "test"
    }))
    .expect("default test config deserializes")
}

fn prod_cfg() -> Config {
    std::env::set_var("OTP_PEPPER", "unit-test-pepper-0123456789");
    let mut cfg = base_cfg();
    cfg.rust_env = "production".into();
    cfg.allow_credits_adjust = false;
    cfg.allow_manual_payments = false;
    cfg.log_otp_codes = false;
    cfg.decart_signaling_url = "wss://api3.decart.ai/v1/stream".into();
    cfg.public_base_url = "https://api.example.com".into();
    cfg.admin_secret = Some("unit-test-admin-secret-0123456789".into());
    cfg.cors_origins = None;
    cfg.smtp_host = None;
    cfg.smtp_username = None;
    cfg.smtp_password = None;
    cfg.ice_servers_json = None;
    cfg.mongodb_uri = "mongodb+srv://user:pass@cluster.mongodb.net/?retryWrites=true".into();
    cfg
}

#[test]
fn mongodb_uri_is_validated_by_the_driver_offline() {
    let mut cfg = prod_cfg();
    assert!(cfg.validate().is_ok(), "{:?}", cfg.validate().err());

    for uri in [
        "mongodb://",
        "mongodb://db.internal:27017/?tls=notabool&tls=true",
        "mongodb://user:bad%zz@db.internal:27017/livemorph",
    ] {
        cfg.mongodb_uri = uri.into();
        assert!(cfg.validate().is_err(), "accepted malformed URI: {uri}");
    }

    cfg.mongodb_uri = "mongodb://db.internal:27017/livemorph?tls=true".into();
    assert!(cfg.validate().is_ok(), "{:?}", cfg.validate().err());
}

#[test]
fn shipped_default_economics_cover_every_catalog_entry() {
    let cfg = base_cfg();
    assert_eq!(cfg.credits_per_second, 6.0);
    assert_eq!(TokenPackage::catalog().len(), 4);
    assert_eq!(ACTIVATION_PLANS.len(), 3);
    assert_eq!(CREDIT_PLANS.len(), 5);
    assert_eq!(
        underfunded_packs(&cfg),
        Vec::new(),
        "shipped packs must fund every second they sell"
    );

    // Stage is the limiting token pack. Its fixed NGN price yields less revenue
    // than the USD list price at the shipped 1600 NGN/USD rate, but still funds
    // more than the 1333.33 seconds its 8000 credits sell at 6 credits/second.
    let stage = TokenPackage::by_key("pro").unwrap();
    let ngn_revenue = stage.price_ngn_kobo as f64 / (cfg.usd_ngn_rate * 100.0);
    let (funded, sold) = funding_analysis(&cfg, ngn_revenue, stage.credits);
    assert!(funded > sold, "Stage must retain headroom: funded={funded}, sold={sold}");
    assert!((sold - 1_333.333_333_333).abs() < 1e-6);
}

#[test]
fn production_rejects_underfunded_economics_before_any_db_work() {
    let mut cfg = prod_cfg();
    cfg.credits_per_second = 2.0;
    let error = cfg.validate().expect_err("unsafe production economics must fail closed");
    assert!(error.contains("unsustainable catalog economics"), "{error}");
    assert!(error.contains("token-pack:pro"), "{error}");
    assert!(error.contains("credit-plan:elite"), "{error}");
    assert!(error.contains("CREDITS_PER_SECOND"), "{error}");
    assert!(error.contains("DECART_USD_PER_SECOND"), "{error}");
    assert!(error.contains("backend/docs/ECONOMICS.md"), "{error}");
}

#[test]
fn documented_production_example_is_valid() {
    let cfg = prod_cfg();
    assert_eq!(cfg.credits_per_second, 6.0);
    assert_eq!(cfg.decart_usd_per_second, 0.02);
    assert_eq!(cfg.platform_margin_ratio, 0.35);
    assert_eq!(cfg.usd_ngn_rate, 1600.0);
    assert!(cfg.validate().is_ok(), "{:?}", cfg.validate().err());
}

#[test]
fn fixed_ngn_revenue_is_part_of_the_production_guard() {
    let mut cfg = prod_cfg();
    // 5.7 is sustainable against Stage's USD list revenue but not its smaller
    // fixed-kobo revenue. Checking only price_usd would miss this shortfall.
    cfg.credits_per_second = 5.7;
    let underfunded = underfunded_packs(&cfg);
    assert_eq!(underfunded.len(), 1, "{underfunded:?}");
    assert_eq!(underfunded[0].0, "token-pack:pro");
    let error = cfg.validate().expect_err("NGN shortfall must fail production boot");
    assert!(error.contains("token-pack:pro"), "{error}");
}

#[test]
fn unsafe_development_values_remain_diagnostic_not_a_production_bypass() {
    let mut cfg = base_cfg();
    cfg.credits_per_second = 2.0;
    assert!(!underfunded_packs(&cfg).is_empty());
    assert!(cfg.validate().is_ok(), "{:?}", cfg.validate().err());
    cfg.rust_env = "production".into();
    assert!(cfg.validate().is_err(), "the same values must fail closed in production");
}

#[test]
fn production_rejects_non_usd_paystack_currency() {
    for currency in ["NGN", "EUR", ""] {
        let mut cfg = prod_cfg();
        cfg.paystack_currency = currency.into();
        let error = cfg
            .validate()
            .expect_err("non-USD charging must fail production validation");
        assert!(
            error.contains("PAYSTACK_CURRENCY must be USD"),
            "{currency:?}: {error}"
        );
    }
}

#[test]
fn flutterwave_amount_matches_uses_tolerance_not_floor() {
    // Float representation makes 1.15 * 100.0 == 114.99999999999999, so a
    // naive floor rejects an exact 115-subunit payment.
    assert!(livemorph_backend::services::flutterwave_v4::charge_amount_matches(
        115, Some(1.15), "USD", Some("USD")
    ));
    // A real underpayment must still be rejected.
    assert!(!livemorph_backend::services::flutterwave_v4::charge_amount_matches(
        1000, Some(9.995), "USD", Some("USD")
    ));
    assert!(!livemorph_backend::services::flutterwave_v4::charge_amount_matches(
        1000, Some(9.99), "USD", Some("USD")
    ));
    // v4 adds case-insensitive currency equality on top of the v3 invariants.
    assert!(livemorph_backend::services::flutterwave_v4::charge_amount_matches(
        1000, Some(10.0), "USD", Some("usd")
    ));
    assert!(!livemorph_backend::services::flutterwave_v4::charge_amount_matches(
        1000, Some(10.0), "USD", Some("NGN")
    ));
    assert!(!livemorph_backend::services::flutterwave_v4::charge_amount_matches(
        1000, Some(10.0), "USD", None
    ));
}
