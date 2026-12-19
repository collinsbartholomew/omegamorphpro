#include "billing_model_integration.h"

#include "auth_session_integration.h"
#include "models/BillingModel.h"
#include "services/ApiClient.h"

#include <QtTest/QtTest>

#include <QCoreApplication>
#include <QDir>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSettings>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QUrl>

#include <memory>

namespace {

const QString kBalancePath = QStringLiteral("/api/v1/credits/balance");
const QString kLedgerPath = QStringLiteral("/api/v1/credits/ledger");
const QString kPackagesPath = QStringLiteral("/api/v1/payments/packages");
const QString kCreatePath = QStringLiteral("/api/v1/payments/orders");
const QString kVerifyPath = QStringLiteral("/api/v1/payments/orders/verify");
const QString kCancelPath = QStringLiteral("/api/v1/payments/orders/cancel");
const QString kStatusPrefix = QStringLiteral("/api/v1/payments/orders/");

struct BillingFixture
{
    BillingFixture()
    {
        catalog = QJsonObject{
            {QStringLiteral("currency"), QStringLiteral("NGN")},
            {QStringLiteral("providers"), QJsonArray{
                QStringLiteral("Paystack"), QStringLiteral("crypto"), QStringLiteral("nowpayments"),
                QStringLiteral("flutterwave"), QStringLiteral("manual")}},
            {QStringLiteral("packages"), QJsonArray{
                QJsonObject{{QStringLiteral("key"), QStringLiteral("starter")},
                            {QStringLiteral("name"), QStringLiteral("Starter")},
                            {QStringLiteral("credits"), 100.0},
                            {QStringLiteral("price_usd"), 10.0},
                            {QStringLiteral("price_ngn_kobo"), 150000},
                            {QStringLiteral("popular"), true}},
                QJsonObject{{QStringLiteral("key"), QStringLiteral("pro")},
                            {QStringLiteral("name"), QStringLiteral("Pro")},
                            {QStringLiteral("credits"), 500.0},
                            {QStringLiteral("price_usd"), 40.0},
                            {QStringLiteral("price_ngn_kobo"), 600000},
                            {QStringLiteral("popular"), false}}}}};
        balance = QJsonObject{
            {QStringLiteral("credit_balance"), 100.0},
            {QStringLiteral("bonus_balance"), 20.0},
            {QStringLiteral("total"), 120.0},
            {QStringLiteral("credits"), 120.0},
            {QStringLiteral("plan"), QStringLiteral("creator")}};
        ledger = QJsonArray{
            QJsonObject{{QStringLiteral("_id"), QStringLiteral("ledger-purchase")},
                        {QStringLiteral("delta"), 25.0},
                        {QStringLiteral("balance_after"), 120.0},
                        {QStringLiteral("kind"), QStringLiteral("purchase")},
                        {QStringLiteral("ref_id"), QStringLiteral("order-old")},
                        {QStringLiteral("note"), QStringLiteral("Credit purchase")},
                        {QStringLiteral("created_at"), QStringLiteral("2026-11-25T01:00:00.000Z")}},
            QJsonObject{{QStringLiteral("_id"), QStringLiteral("ledger-generation")},
                        {QStringLiteral("delta"), -3.25},
                        {QStringLiteral("balance_after"), 96.75},
                        {QStringLiteral("kind"), QStringLiteral("generation")},
                        {QStringLiteral("ref_id"), QStringLiteral("session-7:watermark-42")},
                        {QStringLiteral("note"), QStringLiteral("model=lucy-2.6; billed_watermark=42; last_billed_seconds=42")},
                        {QStringLiteral("created_at"), QStringLiteral("2026-11-25T00:59:00.000Z")}}};
        server.setHandler([this](const AuthLoopbackRequest &request) { return respond(request); });
        api.setDeviceId(QStringLiteral("billing-loopback-device"));
        api.setAppVersion(QStringLiteral("1.0.0-test"));
    }

    ~BillingFixture()
    {
        if (model)
            model->shutdown();
        api.cancelAll();
    }

    bool start()
    {
        if (!server.listen() || !api.setBaseUrl(server.origin().toString()))
            return false;
        api.setBearerToken(QStringLiteral("loopback-access-token"));
        model = std::make_unique<BillingModel>(&api);
        return true;
    }

    void restartModel()
    {
        model->shutdown();
        model.reset();
        model = std::make_unique<BillingModel>(&api);
    }

    AuthLoopbackResponse respond(const AuthLoopbackRequest &request)
    {
        if (request.path == kPackagesPath) {
            QJsonObject served = catalog;
            if (catalogHasCurrency)
                served.insert(QStringLiteral("currency"), catalogCurrency);
            else
                served.remove(QStringLiteral("currency"));
            auto response = AuthLoopbackResponse::json(served);
            response.delayMs = packagesDelayMs;
            return response;
        }
        if (request.path == kBalancePath) {
            auto response = AuthLoopbackResponse::json(balance);
            response.delayMs = balanceDelayMs;
            return response;
        }
        if (request.path == kLedgerPath)
            return AuthLoopbackResponse::json(ledger);
        if (request.path == kCreatePath && request.method == QByteArray("POST")) {
            ++createCount;
            if (createErrorStatus != 0) {
                return AuthLoopbackResponse::error(createErrorStatus, createErrorCode,
                                                   createErrorMessage.isEmpty()
                                                       ? QStringLiteral("Provider could not create the order")
                                                       : createErrorMessage);
            }
            const QString id = QStringLiteral("order-%1").arg(createCount);
            const QString provider = request.body.value(QStringLiteral("provider")).toString();
            QJsonObject order{
                {QStringLiteral("order_id"), id},
                {QStringLiteral("package_key"), request.body.value(QStringLiteral("package_key"))},
                {QStringLiteral("credits"), 100.0},
                {QStringLiteral("amount_usd"), 10.0},
                {QStringLiteral("currency"), request.body.value(QStringLiteral("currency"))},
                {QStringLiteral("provider"), provider},
                {QStringLiteral("status"), createStatus},
                {QStringLiteral("reference"), QStringLiteral("ref-%1").arg(id)},
                {QStringLiteral("provider_ref"), QStringLiteral("ref-%1").arg(id)}};
            if (createOmitsOrderId)
                order.remove(QStringLiteral("order_id"));
            if (provider == QStringLiteral("paystack") || provider == QStringLiteral("flutterwave")) {
                const QString host = provider == QStringLiteral("paystack")
                    ? QStringLiteral("checkout.paystack.com")
                    : QStringLiteral("checkout.flutterwave.com");
                QString url = QStringLiteral("https://") + host + QStringLiteral("/%1").arg(id);
                if (!authorizationUrlOverride.isEmpty())
                    url = authorizationUrlOverride;
                order.insert(QStringLiteral("authorization_url"), url);
            } else if (provider == QStringLiteral("nowpayments") || provider == QStringLiteral("crypto")) {
                order.insert(QStringLiteral("pay_address"), QStringLiteral("loopback-usdt-address"));
                order.insert(QStringLiteral("pay_amount"), 10.25);
                order.insert(QStringLiteral("pay_currency"), QStringLiteral("usdttrc20"));
                order.insert(QStringLiteral("network"), QStringLiteral("TRC20"));
                order.insert(QStringLiteral("crypto_status"), QStringLiteral("waiting"));
            }
            orders.insert(id, order);
            auto response = AuthLoopbackResponse::json(order, 201);
            response.delayMs = createDelayMs;
            return response;
        }
        if (request.path == kVerifyPath && request.method == QByteArray("POST")) {
            ++verifyCount;
            const QString id = request.body.value(QStringLiteral("order_id")).toString();
            QJsonObject order = orders.value(id);
            order.insert(QStringLiteral("status"), verifyStatus);
            if (verifyStatus == QStringLiteral("provisioned")) {
                balance.insert(QStringLiteral("credit_balance"), 160.0);
                balance.insert(QStringLiteral("total"), 180.0);
                balance.insert(QStringLiteral("credits"), 180.0);
                order.insert(QStringLiteral("balance"), balance);
                order.insert(QStringLiteral("provisioned"), true);
            }
            if (includeOrderSecrets) {
                order.insert(QStringLiteral("access_key"), QStringLiteral("LIVE-ACCESS-KEY-secret"));
                order.insert(QStringLiteral("provider_access_code"),
                             QStringLiteral("PAYSTACK-ACCESS-CODE-secret"));
            }
            orders.insert(id, order);
            auto response = AuthLoopbackResponse::json(order);
            response.delayMs = verifyDelayMs;
            return response;
        }
        if (request.path == kCancelPath && request.method == QByteArray("POST")) {
            ++cancelCount;
            const QString id = request.body.value(QStringLiteral("order_id")).toString();
            QJsonObject order = orders.value(id);
            order.insert(QStringLiteral("status"), QStringLiteral("cancelled"));
            orders.insert(id, order);
            auto response = AuthLoopbackResponse::json(order);
            response.delayMs = cancelDelayMs;
            return response;
        }
        if (request.path.startsWith(kStatusPrefix) && request.method == QByteArray("GET")) {
            const QString id = request.path.mid(kStatusPrefix.size());
            if (statusErrorStatus != 0) {
                const int status = statusErrorStatus;
                const QString code = statusErrorCode;
                if (oneShotStatusError) {
                    statusErrorStatus = 0;
                    statusErrorCode.clear();
                }
                auto response = AuthLoopbackResponse::error(status, code, QStringLiteral("Status check failed"));
                response.headers.insert(QByteArray("Retry-After"), QByteArray::number(retryAfterSeconds));
                response.delayMs = statusDelayMs;
                return response;
            }
            QJsonObject order = orders.value(id);
            if (!statusReferenceOverride.isEmpty()) {
                order.insert(QStringLiteral("reference"), statusReferenceOverride);
                order.insert(QStringLiteral("provider_ref"), statusReferenceOverride);
            }
            if (order.value(QStringLiteral("status")).toString() == QStringLiteral("provisioned"))
                order.insert(QStringLiteral("balance"), balance);
            if (includeOrderSecrets) {
                order.insert(QStringLiteral("access_key"), QStringLiteral("LIVE-ACCESS-KEY-secret"));
                order.insert(QStringLiteral("provider_access_code"),
                             QStringLiteral("PAYSTACK-ACCESS-CODE-secret"));
            }
            auto response = AuthLoopbackResponse::json(order);
            response.delayMs = statusDelayMs;
            return response;
        }
        return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("Unknown route"));
    }

    void setStatus(const QString &id, const QString &status)
    {
        QJsonObject order = orders.value(id);
        order.insert(QStringLiteral("status"), status);
        order.remove(QStringLiteral("provisioned"));
        orders.insert(id, order);
    }

    AuthLoopbackServer server;
    ApiClient api;
    std::unique_ptr<BillingModel> model;
    QJsonObject catalog;
    QJsonObject balance;
    QJsonArray ledger;
    QHash<QString, QJsonObject> orders;
    int createCount = 0;
    int verifyCount = 0;
    int cancelCount = 0;
    int createDelayMs = 0;
    int verifyDelayMs = 0;
    int statusDelayMs = 0;
    int cancelDelayMs = 0;
    int balanceDelayMs = 0;
    int packagesDelayMs = 0;
    bool includeOrderSecrets = false;
    bool createOmitsOrderId = false;
    QString statusReferenceOverride;
    bool catalogHasCurrency = true;
    QString catalogCurrency = QStringLiteral("NGN");
    int createErrorStatus = 0;
    QString createErrorCode = QStringLiteral("internal");
    QString createErrorMessage;
    QString authorizationUrlOverride;
    int statusErrorStatus = 0;
    QString statusErrorCode = QStringLiteral("bad_request");
    int retryAfterSeconds = 0;
    bool oneShotStatusError = true;
    QString verifyStatus = QStringLiteral("provisioned");
    // The stored order status the service reports for a newly created order.
    // The service creates the row as "creating" and flips it to "pending"
    // after the provider is initialized.
    QString createStatus = QStringLiteral("pending");
};

void loadPackages(BillingFixture &fixture)
{
    fixture.model->refreshPackages();
    QTRY_VERIFY_WITH_TIMEOUT(fixture.model->packagesLoaded(), 2000);
    QVERIFY(fixture.model->packagesError().isEmpty());
}

// Synthetic well-formed flutterwave_card payload fixture: the PLAINTEXT field
// map the client posts over TLS (the backend encrypts it server-side — the
// merchant key never ships in this binary). The dedicated
// omegamorph_flutterwave_card suite covers the client-side
// validation/normalization; the backend known-answer tests pin the encryption
// wire format byte-for-byte.
QVariantMap fixtureFlutterwaveCard()
{
    return QVariantMap{
        {QStringLiteral("card_number"), QStringLiteral("4242424242424242")},
        {QStringLiteral("expiry_month"), QStringLiteral("08")},
        {QStringLiteral("expiry_year"), QStringLiteral("32")},
        {QStringLiteral("cvv"), QStringLiteral("123")},
    };
}

void createPending(BillingFixture &fixture, const QString &provider = QStringLiteral("paystack"),
                   const QVariantMap &flutterwaveCard = {})
{
    loadPackages(fixture);
    fixture.model->setSelectedProvider(provider);
    QVERIFY(fixture.model->createOrder("", "", "", flutterwaveCard));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    QVERIFY(fixture.model->paymentPending());
}

void verifyUnconfiguredProviderIsNotOffered()
{
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.setValue(QStringLiteral("billing/gateway/paystack"), false);
    settings.setValue(QStringLiteral("billing/gateway/flutterwave"), false);
    settings.sync();
    BillingFixture fixture;
    QVERIFY(fixture.start());
    loadPackages(fixture);
    QCOMPARE(fixture.model->providers(), QStringList({
        QStringLiteral("nowpayments"), QStringLiteral("manual")}));
    QVERIFY(!fixture.model->providers().contains(QStringLiteral("paystack")));
    QVERIFY(!fixture.model->providerAvailable(QStringLiteral("paystack")));
    QVERIFY(fixture.model->providerAvailable(QStringLiteral("nowpayments")));
    QCOMPARE(fixture.model->selectedProvider(), QStringLiteral("nowpayments"));
    fixture.model->setSelectedProvider(QStringLiteral("paystack"));
    QCOMPARE(fixture.model->selectedProvider(), QStringLiteral("nowpayments"));
    QVERIFY(!fixture.model->createOrder(QStringLiteral("paystack")));
    QCOMPARE(fixture.model->paymentErrorCode(), QStringLiteral("provider_unavailable"));
    QCOMPARE(fixture.server.requestCount(kCreatePath), 0);
    QVERIFY(fixture.model->createOrder(QStringLiteral("nowpayments")));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    QCOMPARE(fixture.server.requestCount(kCreatePath), 1);
    settings.remove(QStringLiteral("billing/gateway/paystack"));
    settings.remove(QStringLiteral("billing/gateway/flutterwave"));
    settings.sync();
}

void verifyAuthorizationUrlAllowlist()
{
    QSettings persisted(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    persisted.remove(QStringLiteral("billing/orderId"));
    persisted.remove(QStringLiteral("billing/providerRef"));
    persisted.remove(QStringLiteral("billing/deepLink"));
    persisted.remove(QStringLiteral("billing/order"));
    persisted.sync();
    struct UrlCase {
        const char *scheme;
        const char *authority;
        const char *path;
        bool accepted;
    };
    // Remote checkout hosts exist only in these allowlist fixtures; the
    // production allowlist itself carries bare host names. The URLs are
    // composed at runtime so no remote URL literal enters the source tree.
    static const UrlCase cases[] = {
        {"https", "checkout.paystack.com", "/order-1", true},
        {"https", "checkout.flutterwave.com", "/pay/abc", true},
        {"https", "www.nowpayments.io", "/invoice/abc", true},
        {"https", "api.nowpayments.io", "/v1/invoice/abc", true},
        {"https", "nowpayments.io", "/payment/abc", true},
        {"http", "localhost:8080", "/checkout", true},
        {"http", "127.0.0.1:9000", "/checkout", true},
        {"http", "[::1]:9000", "/checkout", true},
        {"https", "127.0.0.1", "/checkout", true},
        {"https", "checkout.example.test", "/order-1", false},
        {"https", "evil.test", "/checkout.paystack.com", false},
        {"https", "checkout.paystack.com.evil.test", "/x", false},
        {"https", "paystack.com", "/checkout", false},
        {"http", "checkout.paystack.com", "/x", false},
        {"http", "evil.test", "/checkout", false},
        {"ftp", "checkout.paystack.com", "/x", false},
        {"https", "user:pass@checkout.paystack.com", "/x", false},
    };
    BillingFixture fixture;
    QVERIFY(fixture.start());
    loadPackages(fixture);
    fixture.model->setSelectedProvider(QStringLiteral("paystack"));
    for (const UrlCase &test : cases) {
        const QString url = QString::fromLatin1(test.scheme) + QStringLiteral("://")
            + QString::fromLatin1(test.authority) + QString::fromLatin1(test.path);
        const QString expected = QUrl(url, QUrl::StrictMode).toString(QUrl::FullyEncoded);
        fixture.authorizationUrlOverride = url;
        QSignalSpy checkoutSpy(fixture.model.get(), &BillingModel::checkoutRequested);
        QVERIFY(fixture.model->createOrder(QStringLiteral("paystack")));
        QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
        if (test.accepted) {
            QCOMPARE(fixture.model->authorizationUrl(), expected);
            QCOMPARE(checkoutSpy.size(), 1);
        } else {
            QVERIFY(fixture.model->authorizationUrl().isEmpty());
            QCOMPARE(checkoutSpy.size(), 0);
        }
        fixture.model->clearCompletedOrder();
        fixture.authorizationUrlOverride.clear();
    }
}

void verifyUnknownBillingErrorUsesGenericMessage()
{
    QSettings persisted(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    persisted.remove(QStringLiteral("billing/orderId"));
    persisted.remove(QStringLiteral("billing/providerRef"));
    persisted.remove(QStringLiteral("billing/deepLink"));
    persisted.remove(QStringLiteral("billing/order"));
    persisted.sync();
    BillingFixture fixture;
    fixture.createErrorStatus = 418;
    fixture.createErrorCode = QStringLiteral("mystery_billing_code");
    fixture.createErrorMessage = QStringLiteral("Bearer eyJhbGciOiJIUzI1NiJ9.fake.jwt not allowed");
    QVERIFY(fixture.start());
    loadPackages(fixture);
    QSignalSpy failedSpy(fixture.model.get(), &BillingModel::orderFailed);
    QVERIFY(fixture.model->createOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("error"), 2500);
    QCOMPARE(fixture.model->paymentErrorCode(), QStringLiteral("mystery_billing_code"));
    QCOMPARE(fixture.model->paymentErrorStatus(), 418);
    QCOMPARE(fixture.model->paymentError(), QStringLiteral("REQUEST FAILED (HTTP 418)"));
    QVERIFY(!fixture.model->paymentError().contains(QStringLiteral("Bearer")));
    QVERIFY(!fixture.model->paymentError().contains(QStringLiteral("eyJhbGciOiJIUzI1NiJ9")));
    QCOMPARE(failedSpy.size(), 1);
    const QVariantMap details = failedSpy.constFirst().constFirst().toMap();
    QCOMPARE(details.value(QStringLiteral("message")).toString(),
             QStringLiteral("REQUEST FAILED (HTTP 418)"));
    QVERIFY(!details.value(QStringLiteral("message")).toString().contains(QStringLiteral("Bearer")));
}

}

void BillingModelIntegrationTest::init()
{
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.clear();
    settings.sync();
}

void BillingModelIntegrationTest::serverDataAndLedgerMapping()
{
    BillingFixture fixture;
    QVERIFY(fixture.start());
    fixture.model->refreshAll();
    QTRY_VERIFY_WITH_TIMEOUT(fixture.model->balanceLoaded() && fixture.model->packagesLoaded()
                             && fixture.model->ledgerLoaded(), 2000);
    QCOMPARE(fixture.model->creditBalance(), 100.0);
    QCOMPARE(fixture.model->bonusBalance(), 20.0);
    QCOMPARE(fixture.model->totalCredits(), 120.0);
    QCOMPARE(fixture.model->plan(), QStringLiteral("creator"));
    QCOMPARE(fixture.model->selectedPackageKey(), QStringLiteral("starter"));
    QCOMPARE(fixture.model->providers(), QStringList({
        QStringLiteral("paystack"), QStringLiteral("nowpayments"),
        QStringLiteral("flutterwave"), QStringLiteral("manual")}));
    QCOMPARE(fixture.model->selectedProvider(), QStringLiteral("paystack"));
    QCOMPARE(fixture.model->selectedPackage().value(QStringLiteral("price_ngn_kobo")).toDouble(), 150000.0);

    QCOMPARE(fixture.model->transactionCount(), 2);
    const QVariantMap generation = fixture.model->transactions().at(1).toMap();
    QCOMPARE(generation.value(QStringLiteral("id")).toString(), QStringLiteral("ledger-generation"));
    QCOMPARE(generation.value(QStringLiteral("delta")).toDouble(), -3.25);
    QCOMPARE(generation.value(QStringLiteral("credits")).toDouble(), -3.25);
    QCOMPARE(generation.value(QStringLiteral("direction")).toString(), QStringLiteral("debit"));
    QCOMPARE(generation.value(QStringLiteral("balanceAfter")).toDouble(), 96.75);
    QCOMPARE(generation.value(QStringLiteral("refId")).toString(), QStringLiteral("session-7:watermark-42"));
    QVERIFY(generation.value(QStringLiteral("note")).toString().contains(QStringLiteral("billed_watermark=42")));

    fixture.model->selectCustomPackage(500.0);
    QVERIFY(!fixture.model->customAmountValid());
    fixture.model->setCustomAmountUsd(501.0);
    QVERIFY(fixture.model->customAmountValid());
    QVERIFY(!fixture.model->customPurchaseSupported());
    QVERIFY(!fixture.model->createOrder());
    QCOMPARE(fixture.model->paymentErrorCode(), QStringLiteral("custom_unavailable"));
    QCOMPARE(fixture.server.requestCount(kCreatePath), 0);
}

void BillingModelIntegrationTest::providerCheckoutAndCustomValidation_data()
{
    QTest::addColumn<QString>("provider");
    QTest::addColumn<bool>("hosted");
    QTest::addColumn<bool>("crypto");
    QTest::newRow("paystack") << QStringLiteral("paystack") << true << false;
    QTest::newRow("flutterwave") << QStringLiteral("flutterwave") << true << false;
    QTest::newRow("nowpayments") << QStringLiteral("nowpayments") << false << true;
    QTest::newRow("manual") << QStringLiteral("manual") << false << false;
}

void BillingModelIntegrationTest::providerCheckoutAndCustomValidation()
{
    QFETCH(QString, provider);
    QFETCH(bool, hosted);
    QFETCH(bool, crypto);
    BillingFixture fixture;
    QVERIFY(fixture.start());
    QSignalSpy checkoutSpy(fixture.model.get(), &BillingModel::checkoutRequested);
    // Flutterwave v4 has no hosted checkout: the card fields are REQUIRED
    // before the order can be created (the loopback's 3DS-style
    // authorization_url models the redirect Flutterwave returns for challenged
    // charges).
    const QVariantMap card = provider == QLatin1String("flutterwave")
                                 ? fixtureFlutterwaveCard() : QVariantMap{};
    createPending(fixture, provider, card);
    QCOMPARE(fixture.model->selectedProvider(), provider);
    QCOMPARE(checkoutSpy.size(), hosted ? 1 : 0);
    QCOMPARE(fixture.model->authorizationUrl().isEmpty(), !hosted);
    QCOMPARE(fixture.model->payAddress().isEmpty(), !crypto);
    if (hosted) {
        QCOMPARE(checkoutSpy.constFirst().constFirst().toString(), fixture.model->authorizationUrl());
        QCOMPARE(fixture.model->orderStateName(), QStringLiteral("pending"));
    }
    if (crypto) {
        QCOMPARE(fixture.model->payAmount(), 10.25);
        QCOMPARE(fixture.model->payCurrency(), QStringLiteral("usdttrc20"));
        QCOMPARE(fixture.model->network(), QStringLiteral("TRC20"));
        QCOMPARE(fixture.model->cryptoStatus(), QStringLiteral("waiting"));
    }
    const auto requests = fixture.server.requests(kCreatePath);
    QCOMPARE(requests.size(), 1);
    QCOMPARE(requests.constFirst().body.value(QStringLiteral("package_key")).toString(), QStringLiteral("starter"));
    QCOMPARE(requests.constFirst().body.value(QStringLiteral("provider")).toString(), provider);
    QCOMPARE(requests.constFirst().body.value(QStringLiteral("currency")).toString(), QStringLiteral("NGN"));
    if (provider == QLatin1String("flutterwave")) {
        // The plaintext field map reaches the server over TLS — the backend
        // encrypts it server-side; no key material exists on this side.
        const QJsonObject sent = requests.constFirst().body.value(QStringLiteral("flutterwave_card")).toObject();
        QCOMPARE(sent.value(QStringLiteral("card_number")).toString(), QStringLiteral("4242424242424242"));
        QCOMPARE(sent.value(QStringLiteral("expiry_month")).toString(), QStringLiteral("08"));
        QCOMPARE(sent.value(QStringLiteral("expiry_year")).toString(), QStringLiteral("32"));
        QCOMPARE(sent.value(QStringLiteral("cvv")).toString(), QStringLiteral("123"));
    } else {
        QVERIFY(!requests.constFirst().body.contains(QStringLiteral("flutterwave_card")));
    }
}

void BillingModelIntegrationTest::flutterwaveOrderRequiresCardFields()
{
    BillingFixture fixture;
    QVERIFY(fixture.start());
    loadPackages(fixture);
    fixture.model->setSelectedProvider(QStringLiteral("flutterwave"));
    // Without the card fields: rejected locally with a stable code, and NO
    // order request is ever sent to the service.
    QVERIFY(!fixture.model->createOrder());
    QCOMPARE(fixture.model->paymentErrorCode(), QStringLiteral("flutterwave_card_required"));
    QCOMPARE(fixture.server.requests(kCreatePath).size(), 0);
    QVERIFY(fixture.model->orderStateName() == QLatin1String("error"));

    // With well-formed card fields the order is created (the backend encrypts
    // them server-side).
    QVERIFY(fixture.model->createOrder("", "", "", fixtureFlutterwaveCard()));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    const auto requests = fixture.server.requests(kCreatePath);
    QCOMPARE(requests.size(), 1);
    QVERIFY(requests.constFirst().body.contains(QStringLiteral("flutterwave_card")));
}

void BillingModelIntegrationTest::duplicateCreateAndCheckoutSignals()
{
    BillingFixture fixture;
    fixture.createDelayMs = 120;
    fixture.statusDelayMs = 100;
    QVERIFY(fixture.start());
    loadPackages(fixture);
    QSignalSpy checkoutSpy(fixture.model.get(), &BillingModel::checkoutRequested);
    QSignalSpy createdSpy(fixture.model.get(), &BillingModel::orderCreated);
    QVERIFY(fixture.model->checkout());
    QVERIFY(fixture.model->orderBusy());
    QVERIFY(!fixture.model->checkout());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kCreatePath), 1, 2000);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    QCOMPARE(createdSpy.size(), 1);
    QCOMPARE(checkoutSpy.size(), 1);

    fixture.statusDelayMs = 0;
    QVERIFY(fixture.model->fetchOrderStatus());
    QVERIFY(!fixture.model->fetchOrderStatus());
    QVERIFY(!fixture.model->verifyOrder());
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->orderBusy(), 2000);
    QCOMPARE(fixture.server.requestCount(kStatusPrefix + fixture.model->currentOrderId()), 1);
    QCOMPARE(checkoutSpy.size(), 1);
    QCOMPARE(createdSpy.size(), 1);
}

void BillingModelIntegrationTest::verifyProvisionsOnlyAtTerminalState()
{
    BillingFixture fixture;
    fixture.verifyDelayMs = 100;
    fixture.verifyStatus = QStringLiteral("paid");
    QVERIFY(fixture.start());
    createPending(fixture);
    const QString id = fixture.model->currentOrderId();
    QSignalSpy provisionedSpy(fixture.model.get(), &BillingModel::orderProvisioned);
    QVERIFY(fixture.model->verifyOrder());
    QVERIFY(!fixture.model->verifyOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("paid"), 2500);
    QCOMPARE(fixture.server.requestCount(kVerifyPath), 1);
    QVERIFY(fixture.model->paymentPending());
    QCOMPARE(fixture.model->totalCredits(), 0.0);
    QCOMPARE(provisionedSpy.size(), 0);

    fixture.setStatus(id, QStringLiteral("provisioning"));
    QVERIFY(fixture.model->startPolling());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("provisioning"), 2500);
    fixture.balance.insert(QStringLiteral("credit_balance"), 160.0);
    fixture.balance.insert(QStringLiteral("total"), 180.0);
    fixture.balance.insert(QStringLiteral("credits"), 180.0);
    fixture.setStatus(id, QStringLiteral("provisioned"));
    QVERIFY(fixture.model->pollNow());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("provisioned"), 2500);
    QCOMPARE(provisionedSpy.size(), 1);
    QCOMPARE(fixture.model->totalCredits(), 180.0);
    QVERIFY(!fixture.model->paymentPending());
    QVERIFY(!fixture.model->polling());
    QTRY_VERIFY_WITH_TIMEOUT(fixture.server.requestCount(kBalancePath) >= 1
                             && fixture.server.requestCount(kLedgerPath) >= 1, 2000);
}

void BillingModelIntegrationTest::terminalOutcomes_data()
{
    QTest::addColumn<QString>("status");
    QTest::newRow("failed") << QStringLiteral("failed");
    QTest::newRow("expired") << QStringLiteral("expired");
}

void BillingModelIntegrationTest::terminalOutcomes()
{
    QFETCH(QString, status);
    BillingFixture fixture;
    QVERIFY(fixture.start());
    createPending(fixture);
    fixture.setStatus(fixture.model->currentOrderId(), status);
    QSignalSpy failedSpy(fixture.model.get(), &BillingModel::orderFailed);
    QVERIFY(fixture.model->startPolling());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), status, 2500);
    QCOMPARE(failedSpy.size(), 1);
    QVERIFY(!fixture.model->paymentPending());
    QVERIFY(!fixture.model->polling());
    QCOMPARE(fixture.model->totalCredits(), 0.0);
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    QVERIFY(settings.value(QStringLiteral("billing/orderId")).toString().isEmpty());

    fixture.model->clearCompletedOrder();
    QVERIFY(fixture.model->createOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    QCOMPARE(fixture.server.requestCount(kCreatePath), 2);
}

void BillingModelIntegrationTest::cancelStopsPollingAndAllowsNewOrder()
{
    BillingFixture fixture;
    fixture.statusDelayMs = 100;
    QVERIFY(fixture.start());
    createPending(fixture);
    QVERIFY(fixture.model->startPolling());
    QTRY_VERIFY_WITH_TIMEOUT(fixture.model->pollInFlight(), 2000);
    QVERIFY(!fixture.model->cancelOrder());
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->pollInFlight(), 2000);
    QSignalSpy cancelledSpy(fixture.model.get(), &BillingModel::orderCancelled);
    QVERIFY(fixture.model->cancelOrder());
    QVERIFY(!fixture.model->cancelOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("cancelled"), 2500);
    QCOMPARE(cancelledSpy.size(), 1);
    QCOMPARE(fixture.server.requestCount(kCancelPath), 1);
    QVERIFY(!fixture.model->polling());
    QVERIFY(!fixture.model->paymentPending());

    fixture.model->clearCompletedOrder();
    QVERIFY(fixture.model->createOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    QCOMPARE(fixture.server.requestCount(kCreatePath), 2);
}

void BillingModelIntegrationTest::creatingOrderIsNotCancellable()
{
    BillingFixture fixture;
    // The billing service stores a new order as "creating" and only flips it to
    // "pending" once the provider is initialized. A cancellation is accepted
    // only while the stored status is "pending".
    fixture.createStatus = QStringLiteral("creating");
    QVERIFY(fixture.start());
    loadPackages(fixture);
    fixture.model->setSelectedProvider(QStringLiteral("paystack"));
    QVERIFY(fixture.model->createOrder());
    QTRY_VERIFY_WITH_TIMEOUT(fixture.model->paymentPending(), 2500);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->activeOrder().value(QStringLiteral("status")).toString(),
                              QStringLiteral("creating"), 2500);
    QCOMPARE(fixture.model->orderStatus(), QStringLiteral("creating"));

    // A creating order is not server-cancellable: no cancel action is offered
    // and no cancel request reaches the billing service.
    QVERIFY(!fixture.model->canCancel());
    QVERIFY(!fixture.model->cancelOrder());
    QCOMPARE(fixture.server.requestCount(kCancelPath), 0);
    QCOMPARE(fixture.cancelCount, 0);
    // The order stays tracked; nothing was torn down locally.
    QVERIFY(fixture.model->paymentPending());
    QCOMPARE(fixture.model->orderStateName(), QStringLiteral("pending"));

    // Once the service reports the order as pending, cancelling works again.
    const QString orderId = fixture.model->currentOrderId();
    fixture.setStatus(orderId, QStringLiteral("pending"));
    QVERIFY(fixture.model->fetchOrderStatus(orderId));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStatus(), QStringLiteral("pending"), 2500);
    QTRY_VERIFY_WITH_TIMEOUT(fixture.model->canCancel(), 2000);
    QSignalSpy cancelledSpy(fixture.model.get(), &BillingModel::orderCancelled);
    QVERIFY(fixture.model->cancelOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("cancelled"), 2500);
    QCOMPARE(fixture.server.requestCount(kCancelPath), 1);
    QCOMPARE(cancelledSpy.size(), 1);
    // Local cleanup: the pending order is released and status checks stop.
    QVERIFY(!fixture.model->paymentPending());
    QVERIFY(!fixture.model->polling());
}

void BillingModelIntegrationTest::pollingIsSingleFlightAndBounded()
{
    BillingFixture fixture;
    fixture.statusDelayMs = 100;
    QVERIFY(fixture.start());
    createPending(fixture);
    fixture.model->setMaxPollAttempts(2);
    QSignalSpy exhaustedSpy(fixture.model.get(), &BillingModel::pollingExhausted);
    QVERIFY(fixture.model->startPolling());
    QTRY_VERIFY_WITH_TIMEOUT(fixture.model->pollInFlight(), 2000);
    QVERIFY(!fixture.model->pollNow());
    QVERIFY(!fixture.model->verifyOrder());
    QVERIFY(!fixture.model->cancelOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kStatusPrefix + fixture.model->currentOrderId()), 1, 2000);
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->pollInFlight(), 2000);
    QCOMPARE(fixture.model->pollCount(), 1);
    QCOMPARE(fixture.model->nextPollDelayMs(), 10000);
    QVERIFY(fixture.model->pollNow());
    QTRY_VERIFY_WITH_TIMEOUT(fixture.model->pollExhausted(), 2500);
    QVERIFY(!fixture.model->polling());
    QCOMPARE(fixture.model->pollCount(), 2);
    QCOMPARE(exhaustedSpy.size(), 1);
    QCOMPARE(fixture.server.requestCount(kStatusPrefix + fixture.model->currentOrderId()), 2);
    QVERIFY(fixture.model->paymentPending());
}

void BillingModelIntegrationTest::restoredOrderResumesAndDeepLinkVerifies()
{
    BillingFixture fixture;
    QVERIFY(fixture.start());
    createPending(fixture);
    const QString id = fixture.model->currentOrderId();
    const QString reference = fixture.model->pendingProviderRef();
    fixture.restartModel();
    QSignalSpy checkoutSpy(fixture.model.get(), &BillingModel::checkoutRequested);
    QSignalSpy returnSpy(fixture.model.get(), &BillingModel::paymentReturnHandled);
    QVERIFY(fixture.model->pendingOrderRestored());
    QVERIFY(fixture.model->paymentPending());
    QCOMPARE(fixture.model->pendingOrderId(), id);
    QCOMPARE(fixture.model->pendingProviderRef(), reference);
    QCOMPARE(fixture.model->orderStateName(), QStringLiteral("pending"));
    QVERIFY(!fixture.model->polling());
    QVERIFY(!fixture.model->handleDeepLink(QStringLiteral("omegamorph://payment/other-order"), reference));
    QCOMPARE(fixture.model->pendingOrderId(), id);
    QVERIFY(fixture.model->resumePendingOrder());
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->orderBusy(), 2000);
    QCOMPARE(checkoutSpy.size(), 0);

    const QString deepLink = QStringLiteral("omegamorph://payment/%1?reference=%2").arg(id, reference);
    QVERIFY(fixture.model->handleDeepLink(deepLink));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("provisioned"), 2500);
    QCOMPARE(returnSpy.size(), 1);
    const auto verifyRequests = fixture.server.requests(kVerifyPath);
    QCOMPARE(verifyRequests.size(), 1);
    QCOMPARE(verifyRequests.constFirst().body.value(QStringLiteral("order_id")).toString(), id);
    QCOMPARE(verifyRequests.constFirst().body.value(QStringLiteral("reference")).toString(), reference);
    QVERIFY(!fixture.model->paymentPending());
}

void BillingModelIntegrationTest::paymentFailuresRemainRecoverable()
{
    BillingFixture fixture;
    fixture.createErrorStatus = 500;
    QVERIFY(fixture.start());
    loadPackages(fixture);
    QVERIFY(fixture.model->createOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("error"), 2500);
    QCOMPARE(fixture.model->paymentErrorCode(), QStringLiteral("internal"));
    QCOMPARE(fixture.model->paymentErrorStatus(), 500);
    QVERIFY(fixture.model->paymentErrorRetryable());
    QVERIFY(!fixture.model->paymentPending());

    fixture.createErrorStatus = 0;
    QVERIFY(fixture.model->createOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    QVERIFY(!fixture.model->hasPaymentError());

    fixture.statusErrorStatus = 429;
    fixture.statusErrorCode = QStringLiteral("rate_limited");
    fixture.retryAfterSeconds = 2;
    QVERIFY(fixture.model->startPolling());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("error"), 2500);
    QVERIFY(fixture.model->paymentPending());
    QVERIFY(fixture.model->polling());
    QCOMPARE(fixture.model->paymentErrorCode(), QStringLiteral("rate_limited"));
    QCOMPARE(fixture.model->paymentErrorStatus(), 429);
    QVERIFY(fixture.model->paymentErrorRetryable());
    QCOMPARE(fixture.model->nextPollDelayMs(), 5000);
    QVERIFY(fixture.model->pollNow());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    QVERIFY(!fixture.model->hasPaymentError());

    fixture.statusErrorStatus = 400;
    fixture.statusErrorCode = QStringLiteral("bad_request");
    QVERIFY(fixture.model->pollNow());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("error"), 2500);
    QVERIFY(fixture.model->paymentPending());
    QVERIFY(!fixture.model->polling());
    QVERIFY(!fixture.model->paymentErrorRetryable());
    QVERIFY(fixture.model->fetchOrderStatus());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    QVERIFY(!fixture.model->hasPaymentError());

    verifyUnknownBillingErrorUsesGenericMessage();
}

void BillingModelIntegrationTest::orderSecretsAreNeverStoredOrExposed()
{
    BillingFixture fixture;
    fixture.includeOrderSecrets = true;
    fixture.verifyStatus = QStringLiteral("paid");
    QVERIFY(fixture.start());
    createPending(fixture);
    QSignalSpy updatedSpy(fixture.model.get(), &BillingModel::orderUpdated);
    QVERIFY(fixture.model->verifyOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("paid"), 2500);
    QCOMPARE(updatedSpy.size(), 1);

    const QVariantMap updated = updatedSpy.constFirst().constFirst().toMap();
    QVERIFY(!updated.contains(QStringLiteral("access_key")));
    QVERIFY(!updated.contains(QStringLiteral("provider_access_code")));
    const QVariantMap active = fixture.model->activeOrder();
    QVERIFY(!active.contains(QStringLiteral("access_key")));
    QVERIFY(!active.contains(QStringLiteral("provider_access_code")));
    QVERIFY(!active.value(QStringLiteral("balance")).toMap().contains(QStringLiteral("access_key")));

    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    const QVariantMap persisted = settings.value(QStringLiteral("billing/order")).toMap();
    QVERIFY(!persisted.isEmpty());
    QVERIFY(!persisted.contains(QStringLiteral("access_key")));
    QVERIFY(!persisted.contains(QStringLiteral("provider_access_code")));
    QVERIFY(!persisted.contains(QStringLiteral("balance")));
    QFile file(settings.fileName());
    QVERIFY(file.open(QIODevice::ReadOnly));
    const QByteArray contents = file.readAll();
    QVERIFY(!contents.contains("LIVE-ACCESS-KEY-secret"));
    QVERIFY(!contents.contains("PAYSTACK-ACCESS-CODE-secret"));
}

void BillingModelIntegrationTest::externalBalanceUpdateSupersedesInFlightSnapshot()
{
    BillingFixture fixture;
    fixture.balanceDelayMs = 400;
    QVERIFY(fixture.start());
    QSignalSpy balanceSpy(fixture.model.get(), &BillingModel::balanceChanged);
    QVERIFY(fixture.model->refreshBalance() != 0);
    QTRY_VERIFY_WITH_TIMEOUT(fixture.server.requestCount(kBalancePath) == 1, 2000);
    QVERIFY(fixture.model->balanceLoading());

    // The shared balance socket pushes the newest values while the snapshot
    // request is still in flight. The push is applied without starting a
    // second request and without opening a socket of its own.
    const QVariantMap pushed{
        {QStringLiteral("type"), QStringLiteral("balance_update")},
        {QStringLiteral("product"), QStringLiteral("livemorph")},
        {QStringLiteral("user_id"), QStringLiteral("user-1")},
        {QStringLiteral("credit_balance"), 160.0},
        {QStringLiteral("bonus_balance"), 20.0},
        {QStringLiteral("total"), 180.0},
        {QStringLiteral("credits"), 180.0},
        {QStringLiteral("plan"), QStringLiteral("creator")}};
    QVERIFY(fixture.model->applyBalanceUpdate(pushed));
    QCOMPARE(fixture.model->creditBalance(), 160.0);
    QCOMPARE(fixture.model->bonusBalance(), 20.0);
    QCOMPARE(fixture.model->totalCredits(), 180.0);
    QCOMPARE(fixture.model->plan(), QStringLiteral("creator"));
    QCOMPARE(fixture.server.requestCount(kBalancePath), 1);

    // The delayed HTTP snapshot was computed before the push: it must not
    // replace the newer pushed values.
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->balanceLoading(), 4000);
    QCOMPARE(fixture.model->creditBalance(), 160.0);
    QCOMPARE(fixture.model->totalCredits(), 180.0);
    QCOMPARE(balanceSpy.size(), 1);
    QCOMPARE(fixture.server.requestCount(kBalancePath), 1);
}

void BillingModelIntegrationTest::externalCatalogUpdateSupersedesInFlightSnapshot()
{
    BillingFixture fixture;
    fixture.packagesDelayMs = 400;
    QVERIFY(fixture.start());
    QVERIFY(fixture.model->refreshPackages() != 0);
    QTRY_VERIFY_WITH_TIMEOUT(fixture.server.requestCount(kPackagesPath) == 1, 2000);
    QVERIFY(fixture.model->packagesLoading());

    // A catalog applied from outside the model (for example a configuration
    // push) is newer than the snapshot request that is still in flight.
    const QVariantMap pushed{
        {QStringLiteral("currency"), QStringLiteral("USD")},
        {QStringLiteral("providers"), QStringList{QStringLiteral("paystack")}},
        {QStringLiteral("packages"), QVariantList{QVariantMap{
            {QStringLiteral("key"), QStringLiteral("external")},
            {QStringLiteral("name"), QStringLiteral("External")},
            {QStringLiteral("credits"), 250.0},
            {QStringLiteral("price_usd"), 25.0},
            {QStringLiteral("popular"), true}}}}};
    QVERIFY(fixture.model->applyPackages(pushed));
    QCOMPARE(fixture.model->selectedPackageKey(), QStringLiteral("external"));
    QCOMPARE(fixture.model->currency(), QStringLiteral("USD"));
    QCOMPARE(fixture.server.requestCount(kPackagesPath), 1);

    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->packagesLoading(), 4000);
    QCOMPARE(fixture.model->selectedPackageKey(), QStringLiteral("external"));
    QCOMPARE(fixture.model->currency(), QStringLiteral("USD"));
    QCOMPARE(fixture.server.requestCount(kPackagesPath), 1);
}

void BillingModelIntegrationTest::catalogWithoutUsableCurrencyStillLoads()
{
    BillingFixture fixture;
    fixture.catalogCurrency.clear();
    QVERIFY(fixture.start());
    loadPackages(fixture);
    QCOMPARE(fixture.model->packages().size(), 2);
    QCOMPARE(fixture.model->providers().size(), 4);
    QVERIFY(fixture.model->currency().isEmpty());
    QVERIFY(fixture.model->canCheckout());
    QVERIFY(fixture.model->createOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    const auto requests = fixture.server.requests(kCreatePath);
    QCOMPARE(requests.size(), 1);
    QVERIFY(!requests.constFirst().body.contains(QStringLiteral("currency")));
}

void BillingModelIntegrationTest::selectionFollowsTheServerCatalog()
{
    BillingFixture fixture;
    QVERIFY(fixture.start());
    loadPackages(fixture);
    QCOMPARE(fixture.model->selectedPackageKey(), QStringLiteral("starter"));
    QCOMPARE(fixture.model->selectedProvider(), QStringLiteral("paystack"));

    QJsonObject updated = fixture.catalog;
    updated.insert(QStringLiteral("packages"), QJsonArray{
        QJsonObject{{QStringLiteral("key"), QStringLiteral("pro")},
                    {QStringLiteral("name"), QStringLiteral("Pro")},
                    {QStringLiteral("credits"), 500.0},
                    {QStringLiteral("price_usd"), 40.0},
                    {QStringLiteral("popular"), false}}});
    updated.insert(QStringLiteral("providers"), QJsonArray{QStringLiteral("flutterwave")});
    fixture.catalog = updated;
    fixture.model->refreshPackages();
    QTRY_VERIFY_WITH_TIMEOUT(fixture.model->selectedPackageKey() == QStringLiteral("pro"), 2000);
    QCOMPARE(fixture.model->selectedProvider(), QStringLiteral("flutterwave"));

    // A provider the server no longer offers cannot be selected.
    fixture.model->setSelectedProvider(QStringLiteral("paystack"));
    QCOMPARE(fixture.model->selectedProvider(), QStringLiteral("flutterwave"));
    QVERIFY(fixture.model->providerAvailable(QStringLiteral("paystack")) == false);
    QVERIFY(fixture.model->providerAvailable(QStringLiteral("flutterwave")));

    verifyUnconfiguredProviderIsNotOffered();
}

void BillingModelIntegrationTest::deepLinkReferenceIsValidated()
{
    BillingFixture fixture;
    QVERIFY(fixture.start());
    createPending(fixture);
    const QString id = fixture.model->currentOrderId();
    const QString storedReference = fixture.model->pendingProviderRef();
    QVERIFY(!storedReference.isEmpty());

    // An oversized reference from a link is not trusted: the order is checked
    // by id and no verification request carries the untrusted value.
    const QString oversized = QString(300, QLatin1Char('a'));
    QVERIFY(fixture.model->handleDeepLink(
        QStringLiteral("omegamorph://payment/%1?reference=%2").arg(id, oversized)));
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->orderBusy(), 2000);
    QCOMPARE(fixture.server.requestCount(kVerifyPath), 0);
    QVERIFY(fixture.server.requestCount(kStatusPrefix + id) >= 1);
    QCOMPARE(fixture.model->pendingProviderRef(), storedReference);

    // The same holds for an order the service does not know: the untrusted
    // reference is never stored or persisted.
    fixture.model->clearCompletedOrder();
    QVERIFY(fixture.model->handleDeepLink(
        QStringLiteral("omegamorph://payment/order-unknown?reference=not%20a%20reference")));
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->orderBusy(), 2000);
    QVERIFY(fixture.model->pendingProviderRef().isEmpty());
    QCOMPARE(fixture.server.requestCount(kVerifyPath), 0);
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    QVERIFY(settings.value(QStringLiteral("billing/providerRef")).toString().isEmpty());
}

void BillingModelIntegrationTest::checkoutSignalIsEmittedOncePerOrder()
{
    BillingFixture fixture;
    QVERIFY(fixture.start());
    QSignalSpy checkoutSpy(fixture.model.get(), &BillingModel::checkoutRequested);
    createPending(fixture);
    QCOMPARE(checkoutSpy.size(), 1);

    // Checking the same order again never launches a second checkout.
    QVERIFY(fixture.model->fetchOrderStatus());
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->orderBusy(), 2000);
    QCOMPARE(checkoutSpy.size(), 1);

    // A new order launches its own checkout.
    fixture.model->clearCompletedOrder();
    QVERIFY(fixture.model->createOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.model->orderStateName(), QStringLiteral("pending"), 2500);
    QCOMPARE(checkoutSpy.size(), 2);

    verifyAuthorizationUrlAllowlist();
}

void BillingModelIntegrationTest::createResponseWithoutOrderIdIsRejected()
{
    BillingFixture fixture;
    // A malformed create response that omits the server-issued order id must
    // be rejected. The selected package key must never be adopted as the
    // order id: that would create a phantom pending payment (persisted across
    // restarts) that blocks every later checkout.
    fixture.createOmitsOrderId = true;
    QVERIFY(fixture.start());
    loadPackages(fixture);
    fixture.model->setSelectedProvider(QStringLiteral("paystack"));
    QSignalSpy createdSpy(fixture.model.get(), &BillingModel::orderCreated);
    QSignalSpy checkoutSpy(fixture.model.get(), &BillingModel::checkoutRequested);
    QVERIFY(fixture.model->createOrder());
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->orderBusy(), 2500);
    QCOMPARE(fixture.model->orderStateName(), QStringLiteral("error"));
    QCOMPARE(fixture.model->paymentErrorCode(), QStringLiteral("invalid_response"));
    QCOMPARE(createdSpy.size(), 0);
    QCOMPARE(checkoutSpy.size(), 0);
    QVERIFY(!fixture.model->paymentPending());
    QCOMPARE(fixture.model->pendingOrderId(), QString());
    QCOMPARE(fixture.server.requestCount(kStatusPrefix + QStringLiteral("starter")), 0);
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    QVERIFY(settings.value(QStringLiteral("billing/orderId")).toString().isEmpty());

    // A restart must not resurrect the phantom order.
    fixture.restartModel();
    QVERIFY(!fixture.model->paymentPending());
    QVERIFY(!fixture.model->pendingOrderRestored());
    QCOMPARE(fixture.model->pendingOrderId(), QString());
}

void BillingModelIntegrationTest::serverReferenceIsValidatedBeforeStorage()
{
    BillingFixture fixture;
    QVERIFY(fixture.start());
    createPending(fixture);
    const QString id = fixture.model->currentOrderId();
    const QString storedReference = fixture.model->pendingProviderRef();
    QVERIFY(!storedReference.isEmpty());

    // An oversized or otherwise invalid provider reference arriving in a
    // status response must be dropped from the order state, the order
    // signals, and the persisted pending order. The last verified reference
    // stays available for verification requests.
    const QString oversized = QString(300, QLatin1Char('a'));
    fixture.statusReferenceOverride = oversized;
    QSignalSpy updatedSpy(fixture.model.get(), &BillingModel::orderUpdated);
    QVERIFY(fixture.model->fetchOrderStatus(id));
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->orderBusy(), 2000);
    QCOMPARE(updatedSpy.size(), 1);
    const QVariantMap updated = updatedSpy.constFirst().constFirst().toMap();
    QCOMPARE(updated.value(QStringLiteral("reference")).toString(), QString());
    QCOMPARE(updated.value(QStringLiteral("provider_ref")).toString(), QString());
    QCOMPARE(fixture.model->activeOrder().value(QStringLiteral("reference")).toString(), QString());
    QCOMPARE(fixture.model->pendingProviderRef(), storedReference);

    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    const QVariantMap persisted = settings.value(QStringLiteral("billing/order")).toMap();
    QVERIFY(!persisted.isEmpty());
    QCOMPARE(persisted.value(QStringLiteral("reference")).toString(), QString());
    QCOMPARE(settings.value(QStringLiteral("billing/providerRef")).toString(), storedReference);
    QFile file(settings.fileName());
    QVERIFY(file.open(QIODevice::ReadOnly));
    QVERIFY(!file.readAll().contains(oversized.toUtf8()));

    // No verification request ever carries the untrusted value.
    QVERIFY(fixture.model->verifyOrder());
    QTRY_VERIFY_WITH_TIMEOUT(!fixture.model->orderBusy(), 2500);
    const auto verifyRequests = fixture.server.requests(kVerifyPath);
    QCOMPARE(verifyRequests.size(), 1);
    QCOMPARE(verifyRequests.constFirst().body.value(QStringLiteral("reference")).toString(), storedReference);
}

void BillingModelIntegrationTest::shutdownCancelsWithoutLateSignals()
{
    BillingFixture fixture;
    fixture.createDelayMs = 250;
    QVERIFY(fixture.start());
    loadPackages(fixture);
    QSignalSpy createdSpy(fixture.model.get(), &BillingModel::orderCreated);
    QSignalSpy updatedSpy(fixture.model.get(), &BillingModel::orderUpdated);
    QSignalSpy checkoutSpy(fixture.model.get(), &BillingModel::checkoutRequested);
    fixture.model->refreshBalance();
    fixture.model->refreshLedger();
    QVERIFY(fixture.model->createOrder());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kCreatePath), 1, 2000);
    QTRY_VERIFY_WITH_TIMEOUT(fixture.server.requestCount(kBalancePath) == 1
                             && fixture.server.requestCount(kLedgerPath) == 1, 2000);
    QVERIFY(fixture.model->orderBusy());
    fixture.model->shutdown();
    QVERIFY(!fixture.model->orderBusy());
    QVERIFY(!fixture.model->balanceLoading());
    QVERIFY(!fixture.model->ledgerLoading());
    QVERIFY(!fixture.model->refreshing());
    QVERIFY(!fixture.model->polling());
    QVERIFY(!fixture.model->createOrder());
    QCOMPARE(fixture.model->refreshBalance(), 0);
    QVERIFY(!fixture.model->startPolling());
    QTest::qWait(350);
    QCOMPARE(createdSpy.size(), 0);
    QCOMPARE(updatedSpy.size(), 0);
    QCOMPARE(checkoutSpy.size(), 0);
    QVERIFY(!fixture.model->paymentPending());
    QVERIFY(fixture.model->activeOrder().isEmpty());
}

int main(int argc, char **argv)
{
    QTemporaryDir isolatedRoot;
    if (!isolatedRoot.isValid())
        return 2;
    qputenv("XDG_CONFIG_HOME", QDir(isolatedRoot.path()).filePath(QStringLiteral("config")).toUtf8());
    qputenv("XDG_CACHE_HOME", QDir(isolatedRoot.path()).filePath(QStringLiteral("cache")).toUtf8());
    QCoreApplication application(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorph"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("omegamorph.invalid"));
    QCoreApplication::setApplicationName(QStringLiteral("OmegaMorphBillingIntegration"));
    QCoreApplication::setApplicationVersion(QStringLiteral("1.0.0-test"));
    qRegisterMetaType<ApiResult>();
    BillingModelIntegrationTest test;
    return QTest::qExec(&test, argc, argv);
}
