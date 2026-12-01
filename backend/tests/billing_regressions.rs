//! Execution-based billing regressions against isolated MongoDB databases.
//!
//! These tests never initialize or contact a payment provider. They are ignored
//! by default so a normal unit-test run does not require MongoDB. Run them with
//! `LIVEMORPH_TEST_MONGODB_URI` pointing at a disposable/local MongoDB and
//! `cargo test --test billing_regressions -- --ignored --test-threads=1`.

use chrono::Utc;
use livemorph_backend::config::Config;
use livemorph_backend::db::Db;
use livemorph_backend::models::{CreditLedgerEntry, PaymentOrder, User};
use livemorph_backend::product::ProductId;
use livemorph_backend::services::billing;
use mongodb::bson::{doc, Document};
use uuid::Uuid;

struct Fixture {
    db: Db,
    cfg: Config,
}

impl Fixture {
    async fn new(label: &str) -> Self {
        let suffix = Uuid::new_v4().simple().to_string();
        let mut cfg: Config = serde_json::from_value(serde_json::json!({
            "mongodb_uri": "mongodb://127.0.0.1:27017",
            "jwt_secret": "billing-regression-dummy-value-not-a-real-secret",
            "decart_api_key": "not-used",
            "rust_env": "test"
        }))
        .expect("minimal provider-free test configuration deserializes");
        cfg.mongodb_uri = std::env::var("LIVEMORPH_TEST_MONGODB_URI")
            .expect("set LIVEMORPH_TEST_MONGODB_URI to a disposable/local MongoDB");
        cfg.mongodb_db = format!("billing_{label}_{suffix}");
        cfg.mongodb_db_secondary = format!("billing_{label}_secondary_{suffix}");
        cfg.rust_env = "test".into();
        cfg.seed_starter_catalog = false;
        cfg.usd_ngn_rate = 1_000.0;
        cfg.platform_margin_ratio = 0.25;
        cfg.decart_usd_per_second = 0.02;
        let db = Db::connect(&cfg)
            .await
            .expect("isolated MongoDB must connect");
        Self { db, cfg }
    }

    async fn cleanup(&self) {
        self.db.db.drop().await.expect("drop primary test DB");
        self.db
            .db_secondary
            .drop()
            .await
            .expect("drop secondary test DB");
    }

    async fn insert_user(&self, product: ProductId, credit: f64, bonus: f64) -> User {
        let mut user = User::new(
            format!("{}@billing.test", Uuid::new_v4().simple()),
            Some("Billing Regression".into()),
            bonus,
        );
        user.product = product.as_str().into();
        user.credit_balance = credit;
        users(&self.db, product)
            .insert_one(&user)
            .await
            .expect("insert test user");
        user
    }

    async fn insert_order(&self, order: &PaymentOrder, product: ProductId) {
        orders(&self.db, product)
            .insert_one(order)
            .await
            .expect("insert test order");
    }
}

fn users(db: &Db, product: ProductId) -> mongodb::Collection<User> {
    match product {
        ProductId::LiveMorph => db.users(),
        ProductId::Secondary => db.users_secondary(),
    }
}

fn orders(db: &Db, product: ProductId) -> mongodb::Collection<PaymentOrder> {
    match product {
        ProductId::LiveMorph => db.db.collection("payment_orders"),
        ProductId::Secondary => db.payment_orders_secondary_typed(),
    }
}

fn raw_orders(db: &Db, product: ProductId) -> mongodb::Collection<Document> {
    match product {
        ProductId::LiveMorph => db.db.collection("payment_orders"),
        ProductId::Secondary => db.payment_orders_secondary(),
    }
}

fn raw_ledger(db: &Db, product: ProductId) -> mongodb::Collection<Document> {
    match product {
        ProductId::LiveMorph => db.db.collection("credit_ledger"),
        ProductId::Secondary => db.db_secondary.collection("credit_ledger"),
    }
}

fn wallet(db: &Db) -> mongodb::Collection<Document> {
    db.db.collection("platform_wallet")
}

fn order(id: &str, user_id: &str, product: ProductId, kind: Option<&str>) -> PaymentOrder {
    let now = bson::DateTime::from_chrono(Utc::now());
    PaymentOrder {
        id: id.into(),
        user_id: user_id.into(),
        product: product.as_str().into(),
        package_key: if kind == Some("starter_pack") {
            "starter".into()
        } else {
            "basic".into()
        },
        credits: if kind == Some("starter_pack") {
            500.0
        } else {
            25.0
        },
        amount_usd: 10.0,
        // 10,000 NGN in kobo. At the fixture's 1,000 NGN/USD this is $10.
        amount_subunit: 1_000_000,
        currency: "NGN".into(),
        provider: "manual".into(),
        status: "paid".into(),
        provider_ref: Some(format!("ref-{id}")),
        provider_access_code: None,
        authorization_url: None,
        pay_address: None,
        pay_amount: None,
        pay_currency: None,
        network: None,
        crypto_status: None,
        kind: kind.map(str::to_string),
        plan: kind.map(|_| "starter".to_string()),
        source_plan: None,
        access_key_hash: None,
        access_key_plain: None,
        device_id: None,
        created_at: now,
        paid_at: Some(now),
        claimed_at: None,
        provisioned_at: None,
        credit_applied: None,
        dev_mode: None,
    }
}

async fn wallet_doc(db: &Db) -> Document {
    wallet(db)
        .find_one(doc! { "_id": "platform" })
        .await
        .expect("read wallet")
        .expect("wallet must exist")
}

fn assert_close(actual: f64, expected: f64) {
    assert!(
        (actual - expected).abs() < 1e-9,
        "expected {expected}, got {actual}"
    );
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB databases"]
async fn starter_pack_crash_retry_resumes_same_order_without_refund_or_double_credit() {
    let mut fixture = Fixture::new("retry").await;
    let product = ProductId::Secondary;
    let user = fixture.insert_user(product, 0.0, 0.0).await;
    let mut order = order("starter-retry", &user.id, product, Some("starter_pack"));

    // Persist the exact crash boundary: the order was claimed and its economics
    // snapshotted, then the order-bound user marker landed, but neither wallet
    // funding nor user credit occurred. Current FX/margin differ on the retry.
    order.status = "provisioning".into();
    order.claimed_at = Some(bson::DateTime::from_chrono(
        Utc::now() - chrono::Duration::minutes(10),
    ));
    fixture.insert_order(&order, product).await;
    raw_orders(&fixture.db, product)
        .update_one(
            doc! { "_id": &order.id },
            doc! { "$set": { "revenue_usd": 12.0, "decart_budget_usd": 9.0 } },
        )
        .await
        .expect("persist original settlement snapshot");
    users(&fixture.db, product)
        .update_one(
            doc! { "_id": &user.id },
            doc! { "$set": { "starter_pack": true, "starter_pack_order_id": &order.id } },
        )
        .await
        .expect("persist order-bound starter marker");
    fixture.cfg.usd_ngn_rate = 2_000.0;
    fixture.cfg.platform_margin_ratio = 0.8;

    billing::settle_and_provision_in(&fixture.db, &fixture.cfg, &mut order, product)
        .await
        .expect("same-order stale retry must resume, not require a refund");
    billing::settle_and_provision_in(&fixture.db, &fixture.cfg, &mut order, product)
        .await
        .expect("provisioned retry must be idempotent");

    let persisted = raw_orders(&fixture.db, product)
        .find_one(doc! { "_id": &order.id })
        .await
        .expect("read order")
        .expect("order exists");
    assert_eq!(persisted.get_str("status").unwrap(), "provisioned");
    assert_close(persisted.get_f64("revenue_usd").unwrap(), 12.0);
    assert_close(persisted.get_f64("decart_budget_usd").unwrap(), 9.0);
    let user = users(&fixture.db, product)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_close(user.credit_balance, 500.0);
    let wallet = wallet_doc(&fixture.db).await;
    assert_close(wallet.get_f64("revenue_usd").unwrap(), 12.0);
    assert_close(wallet.get_f64("decart_budget_usd").unwrap(), 9.0);
    assert_eq!(wallet.get_array("funded_orders").unwrap().len(), 1);
    assert_eq!(
        raw_ledger(&fixture.db, product)
            .count_documents(doc! { "kind": "purchase", "ref_id": &order.id })
            .await
            .unwrap(),
        1
    );
    fixture.cleanup().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB databases"]
async fn concurrent_different_starter_orders_have_one_winner_and_one_refund() {
    let fixture = Fixture::new("race").await;
    let product = ProductId::Secondary;
    let user = fixture.insert_user(product, 0.0, 0.0).await;
    let mut first = order("starter-a", &user.id, product, Some("starter_pack"));
    let mut second = order("starter-b", &user.id, product, Some("starter_pack"));
    fixture.insert_order(&first, product).await;
    fixture.insert_order(&second, product).await;

    let (first_result, second_result) = tokio::join!(
        billing::settle_and_provision_in(&fixture.db, &fixture.cfg, &mut first, product),
        billing::settle_and_provision_in(&fixture.db, &fixture.cfg, &mut second, product),
    );
    assert_eq!(
        (first_result.is_ok() as usize) + (second_result.is_ok() as usize),
        1,
        "exactly one different order may win the starter marker"
    );

    let first_doc = raw_orders(&fixture.db, product)
        .find_one(doc! { "_id": &first.id })
        .await
        .unwrap()
        .unwrap();
    let second_doc = raw_orders(&fixture.db, product)
        .find_one(doc! { "_id": &second.id })
        .await
        .unwrap()
        .unwrap();
    let statuses = [
        first_doc.get_str("status").unwrap(),
        second_doc.get_str("status").unwrap(),
    ];
    assert_eq!(statuses.iter().filter(|s| **s == "provisioned").count(), 1);
    assert_eq!(
        statuses.iter().filter(|s| **s == "refund_required").count(),
        1
    );
    let winner = if first_doc.get_str("status").unwrap() == "provisioned" {
        &first.id
    } else {
        &second.id
    };
    let raw_user = fixture
        .db
        .db_secondary
        .collection::<Document>("users")
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        raw_user.get_str("starter_pack_order_id").unwrap(),
        winner.as_str()
    );
    assert_close(raw_user.get_f64("credit_balance").unwrap(), 500.0);
    let wallet = wallet_doc(&fixture.db).await;
    assert_close(wallet.get_f64("revenue_usd").unwrap(), 10.0);
    assert_close(wallet.get_f64("decart_budget_usd").unwrap(), 7.5);
    assert_eq!(wallet.get_array("funded_orders").unwrap().len(), 1);
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB databases"]
async fn refund_uses_settlement_snapshot_across_fx_margin_changes_and_repeated_reversal() {
    let mut fixture = Fixture::new("refund").await;
    let product = ProductId::LiveMorph;
    let user = fixture.insert_user(product, 0.0, 0.0).await;
    let mut order = order("snapshot-refund", &user.id, product, None);
    fixture.insert_order(&order, product).await;
    billing::settle_and_provision_in(&fixture.db, &fixture.cfg, &mut order, product)
        .await
        .expect("settle order with original economics");

    let snapshot = raw_orders(&fixture.db, product)
        .find_one(doc! { "_id": &order.id })
        .await
        .unwrap()
        .unwrap();
    assert_close(snapshot.get_f64("revenue_usd").unwrap(), 10.0);
    assert_close(snapshot.get_f64("decart_budget_usd").unwrap(), 7.5);
    wallet(&fixture.db)
        .update_one(
            doc! { "_id": "platform" },
            doc! { "$inc": { "revenue_usd": 90.0, "decart_budget_usd": 42.5 } },
        )
        .await
        .expect("add unrelated wallet economics");

    fixture.cfg.usd_ngn_rate = 2_000.0;
    fixture.cfg.platform_margin_ratio = 0.8;
    order.status = "refunded".into();
    billing::reverse_wallet_for_refund(&fixture.db, &fixture.cfg, &order)
        .await
        .expect("first reversal uses the stored $10/$7.50 snapshot");
    let after_first = wallet_doc(&fixture.db).await;
    assert_close(after_first.get_f64("revenue_usd").unwrap(), 90.0);
    assert_close(after_first.get_f64("decart_budget_usd").unwrap(), 42.5);
    assert_eq!(after_first.get_array("refunded_orders").unwrap().len(), 1);

    billing::reverse_wallet_for_refund(&fixture.db, &fixture.cfg, &order)
        .await
        .expect("repeated reversal is an idempotent no-op");
    let after_second = wallet_doc(&fixture.db).await;
    assert_close(after_second.get_f64("revenue_usd").unwrap(), 90.0);
    assert_close(after_second.get_f64("decart_budget_usd").unwrap(), 42.5);
    assert_eq!(after_second.get_array("refunded_orders").unwrap().len(), 1);
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB databases"]
async fn legacy_refund_without_snapshot_uses_explicit_current_config_fallback() {
    let fixture = Fixture::new("legacy").await;
    let product = ProductId::LiveMorph;
    let user = fixture.insert_user(product, 0.0, 0.0).await;
    let mut order = order("legacy-refund", &user.id, product, None);
    order.status = "refunded".into();
    fixture.insert_order(&order, product).await;
    billing::get_or_create_wallet(&fixture.db).await.unwrap();
    wallet(&fixture.db)
        .update_one(
            doc! { "_id": "platform" },
            doc! { "$inc": { "revenue_usd": 30.0, "decart_budget_usd": 20.0 } },
        )
        .await
        .unwrap();

    billing::reverse_wallet_for_refund(&fixture.db, &fixture.cfg, &order)
        .await
        .expect("pre-snapshot rows retain the legacy recomputation fallback");
    let wallet = wallet_doc(&fixture.db).await;
    assert_close(wallet.get_f64("revenue_usd").unwrap(), 20.0);
    assert_close(wallet.get_f64("decart_budget_usd").unwrap(), 12.5);
    fixture.cleanup().await;
}

#[tokio::test]
#[ignore = "requires LIVEMORPH_TEST_MONGODB_URI and isolated MongoDB databases"]
async fn reconciliation_records_labeled_current_balance_and_never_recredits() {
    let fixture = Fixture::new("reconcile").await;
    let product = ProductId::LiveMorph;
    let user = fixture.insert_user(product, 83.25, 4.5).await;
    let mut order = order("orphan-ledger", &user.id, product, None);
    order.status = "provisioned".into();
    order.provisioned_at = Some(bson::DateTime::from_chrono(Utc::now()));
    order.credit_applied = Some(true);
    fixture.insert_order(&order, product).await;

    assert_eq!(
        billing::reconcile_orphaned_provisions(&fixture.db, &fixture.cfg)
            .await
            .expect("reconcile missing audit row"),
        1
    );
    assert_eq!(
        billing::reconcile_orphaned_provisions(&fixture.db, &fixture.cfg)
            .await
            .expect("second reconciliation is idempotent"),
        0
    );
    let entry = raw_ledger(&fixture.db, product)
        .find_one(doc! { "kind": "purchase", "ref_id": &order.id })
        .await
        .unwrap()
        .expect("reconciled ledger row exists");
    assert_close(entry.get_f64("balance_after").unwrap(), 87.75);
    assert_eq!(
        entry.get_str("balance_after_basis").unwrap(),
        "current_at_reconciliation"
    );
    assert!(entry
        .get_str("note")
        .unwrap()
        .contains("not the historical"));

    // The existing typed ledger/API model still decodes the reconciled row.
    let typed: Option<CreditLedgerEntry> = fixture
        .db
        .ledger()
        .find_one(doc! { "kind": "purchase", "ref_id": &order.id })
        .await
        .expect("typed ledger decode remains API-compatible");
    assert_close(typed.unwrap().balance_after, 87.75);
    let unchanged = users(&fixture.db, product)
        .find_one(doc! { "_id": &user.id })
        .await
        .unwrap()
        .unwrap();
    assert_close(unchanged.total_credits(), 87.75);
    fixture.cleanup().await;
}
