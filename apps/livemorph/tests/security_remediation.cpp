#include <QtTest/QtTest>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSettings>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QUrlQuery>
#include <QWebSocket>
#include <memory>

#include "loopback_api.h"
#include "core/AppController.h"
#include "core/AuthManager.h"
#include "core/ConfigManager.h"
#include "core/SecureStore.h"
#include "services/BackendClient.h"

class SecurityRemediationTest : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase()
    {
        QStandardPaths::setTestModeEnabled(true);
    }

    void init()
    {
        QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph")).clear();
        SecureStore::remove(QStringLiteral("access"));
        SecureStore::remove(QStringLiteral("refresh"));
        SecureStore::remove(QStringLiteral("userId"));
        SecureStore::remove(QStringLiteral("email"));
    }

    void cleanup()
    {
        QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph")).clear();
        SecureStore::remove(QStringLiteral("access"));
        SecureStore::remove(QStringLiteral("refresh"));
        SecureStore::remove(QStringLiteral("userId"));
        SecureStore::remove(QStringLiteral("email"));
    }

    void oauth_authorization_url_policy_data()
    {
        QTest::addColumn<QString>("url");
        QTest::addColumn<bool>("allowed");

        QTest::newRow("public HTTPS") << QStringLiteral("https://accounts.google.com/o/oauth2/auth?client_id=public") << true;
        QTest::newRow("IPv4 loopback HTTP") << QStringLiteral("http://127.0.0.1:8080/oauth") << true;
        QTest::newRow("other 127 loopback HTTP") << QStringLiteral("http://127.0.0.2/oauth") << true;
        QTest::newRow("localhost HTTP") << QStringLiteral("http://localhost:8080/oauth") << true;
        QTest::newRow("IPv6 loopback HTTP") << QStringLiteral("http://[::1]:8080/oauth") << true;
        QTest::newRow("remote plaintext") << QStringLiteral("http://accounts.google.com/o/oauth2/auth") << false;
        QTest::newRow("loopback-looking hostname") << QStringLiteral("http://127.0.0.1.attacker.example/oauth") << false;
        QTest::newRow("userinfo") << QStringLiteral("https://victim@attacker.example/oauth") << false;
        QTest::newRow("file handler") << QStringLiteral("file:///tmp/oauth") << false;
        QTest::newRow("custom handler") << QStringLiteral("omegarevelation://oauth/callback") << false;
        QTest::newRow("relative") << QStringLiteral("/oauth") << false;
        QTest::newRow("missing host") << QStringLiteral("https:///oauth") << false;
    }

    void oauth_authorization_url_policy()
    {
        QFETCH(QString, url);
        QFETCH(bool, allowed);
        QCOMPARE(AuthManager::isAllowedOAuthAuthorizationUrl(QUrl(url, QUrl::StrictMode)), allowed);
    }

    void oauth_remote_plaintext_is_not_launched_or_polled()
    {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            if (request.path == QLatin1String("/api/v1/auth/oauth/google/start")) {
                return MockResponse{200, QStringLiteral("{\"authorization_url\":\"http://accounts.example.com/oauth\",\"state\":\"must-not-survive\",\"code_verifier\":\"must-not-survive\"}").toUtf8(), 0};
            }
            return MockResponse{};
        };

        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        backend.ping();
        QTRY_VERIFY_WITH_TIMEOUT(backend.reachable(), 5000);

        QSignalSpy started(&auth, &AuthManager::googleOAuthStarted);
        auth.signInWithGoogle();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/auth/oauth/google/start")).size(), 1, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(!auth.isLoading(), 5000);
        QCOMPARE(started.count(), 0);
        QVERIFY(auth.errorMessage().contains(QStringLiteral("unsafe OAuth"), Qt::CaseInsensitive));
        QVERIFY(!auth.verifyGoogleState(QStringLiteral("must-not-survive")));
        QTest::qWait(2100); // longer than the normal 2-second OAuth poll cadence
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/oauth/google/poll")).size(), 0);
    }

    void payment_callbacks_require_matching_local_checkout()
    {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/payments/orders")) {
                return MockResponse{200, QStringLiteral("{\"order_id\":\"order-local\",\"reference\":\"ref-local\",\"authorization_url\":\"https://paystack.example/checkout\"}").toUtf8(), 0};
            }
            if (request.path == QLatin1String("/api/v1/auth/me")) {
                return MockResponse{200, R"({"id":"user-1","email":"user@example.com","credit_balance":100,"bonus_balance":0})", 0};
            }
            return MockResponse{};
        };

        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        AppController app(&auth, nullptr, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        auth.applyOAuthTokens(QStringLiteral("access"), QStringLiteral("refresh"), 900,
                              QStringLiteral("user@example.com"));
        backend.createPaymentOrder(QStringLiteral("starter"), QStringLiteral("paystack"));
        QTRY_COMPARE_WITH_TIMEOUT(app.pendingPaymentOrderId(), QStringLiteral("order-local"), 5000);

        QSettings settings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
        QCOMPARE(settings.value(QStringLiteral("pending/paymentOrder")).toString(), QStringLiteral("order-local"));
        QCOMPARE(settings.value(QStringLiteral("pending/paymentRef")).toString(), QStringLiteral("ref-local"));
        api.clearRequests();

        const QString hostedOrigin = QStringLiteral("https://127.0.0.1:%1").arg(api.port());
        const QStringList rejected = {
            QStringLiteral("omegarevelation://payments/callback?order_id=order-attacker&reference=ref-local"),
            QStringLiteral("omegarevelation://payments/callback?order_id=order-local&reference=ref-attacker"),
            QStringLiteral("livemorph://payments/return?order_id=order-local&reference=ref-attacker"),
            QStringLiteral("omegarevelation://payments/not-callback?order_id=order-local&reference=ref-local"),
            QStringLiteral("omegarevelation://attacker/callback?order_id=order-local&reference=ref-local"),
            QStringLiteral("https://attacker.example/payments/callback?order_id=order-local&reference=ref-local"),
            hostedOrigin + QStringLiteral("/not-payments?order_id=order-local&reference=ref-local"),
            hostedOrigin + QStringLiteral("/payments/callback?order_id=order-local&reference=ref-local&order_id=order-attacker"),
            hostedOrigin + QStringLiteral("/payments/callback?order_id=order-local"),
            QStringLiteral("file:///payments/callback?order_id=order-local&reference=ref-local"),
        };
        for (const QString &link : rejected) {
            app.handleDeepLink(link);
            QTest::qWait(20);
        }
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/payments/orders/verify")).size(), 0);
        QCOMPARE(settings.value(QStringLiteral("pending/paymentOrder")).toString(), QStringLiteral("order-local"));
        QCOMPARE(settings.value(QStringLiteral("pending/paymentRef")).toString(), QStringLiteral("ref-local"));

        app.handleDeepLink(hostedOrigin + QStringLiteral("/payments/callback?order_id=order-local&reference=ref-local"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/payments/orders/verify")).size(), 1, 5000);
        // Exact shape emitted by backend/src/routes/payments.rs for LiveMorph.
        app.handleDeepLink(QStringLiteral("livemorph://payments/return?reference=ref-local&order_id=order-local"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/payments/orders/verify")).size(), 2, 5000);
        // The registered branded alias accepts the same backend return path.
        app.handleDeepLink(QStringLiteral("omegarevelation://payments/return?reference=ref-local&order_id=order-local"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/payments/orders/verify")).size(), 3, 5000);
        const auto requests = api.requestsFor(QStringLiteral("/api/v1/payments/orders/verify"));
        for (const auto &request : requests) {
            const auto body = QJsonDocument::fromJson(request.body).object();
            QCOMPARE(body.value(QStringLiteral("order_id")).toString(), QStringLiteral("order-local"));
            QCOMPARE(body.value(QStringLiteral("reference")).toString(), QStringLiteral("ref-local"));
        }
    }

    void validated_payment_return_resumes_once_after_signin()
    {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/payments/orders")) {
                return MockResponse{200, R"({"order_id":"order-resume","reference":"ref-resume"})", 0};
            }
            if (request.path == QLatin1String("/api/v1/auth/me")) {
                return MockResponse{200, R"({"id":"user-1","email":"user@example.com","credit_balance":100,"bonus_balance":0})", 0};
            }
            return MockResponse{};
        };

        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        AppController app(&auth, nullptr, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        auth.applyOAuthTokens(QStringLiteral("access"), QStringLiteral("refresh"), 900,
                              QStringLiteral("user@example.com"));
        backend.createPaymentOrder(QStringLiteral("starter"), QStringLiteral("paystack"));
        QTRY_COMPARE_WITH_TIMEOUT(app.pendingPaymentOrderId(), QStringLiteral("order-resume"), 5000);
        auth.signOut();
        QVERIFY(!auth.isAuthenticated());
        api.clearRequests();

        app.handleDeepLink(QStringLiteral("livemorph://payments/return?reference=ref-resume&order_id=order-resume"));
        QSettings settings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
        QVERIFY(settings.value(QStringLiteral("pending/paymentReturnPending"), false).toBool());
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/payments/orders/verify")).size(), 0);

        auth.applyOAuthTokens(QStringLiteral("access-2"), QStringLiteral("refresh-2"), 900,
                              QStringLiteral("user@example.com"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/payments/orders/verify")).size(), 1, 5000);
        QVERIFY(!settings.value(QStringLiteral("pending/paymentReturnPending"), false).toBool());
        QCOMPARE(settings.value(QStringLiteral("pending/paymentOrder")).toString(), QStringLiteral("order-resume"));
        QCOMPARE(settings.value(QStringLiteral("pending/paymentRef")).toString(), QStringLiteral("ref-resume"));
    }

    void hd_entitlement_exactly_matches_backend_tier_and_plan()
    {
        LoopbackApi api;
        QVERIFY(api.start());
        auto profile = std::make_shared<QJsonObject>(QJsonObject{
            {QStringLiteral("id"), QStringLiteral("user-1")},
            {QStringLiteral("email"), QStringLiteral("user@example.com")},
            {QStringLiteral("credit_balance"), 100.0},
            {QStringLiteral("bonus_balance"), 0.0},
            {QStringLiteral("tier"), QStringLiteral("standard")},
            {QStringLiteral("plan"), QJsonValue::Null},
        });
        api.responder = [profile](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/auth/me"))
                return MockResponse{200, QJsonDocument(*profile).toJson(QJsonDocument::Compact), 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        auth.applyOAuthTokens(QStringLiteral("access"), QStringLiteral("refresh"), 900,
                              QStringLiteral("user@example.com"));
        QTRY_COMPARE_WITH_TIMEOUT(auth.tier(), QStringLiteral("standard"), 5000);

        AppController app(&auth, nullptr, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        QVERIFY(backend.lastBootstrap().isEmpty()); // no multiplier/bootstrap entitlement shortcut
        QVERIFY(!auth.hdEntitled());
        QVERIFY(!app.hdAvailable());

        *profile = QJsonObject{
            {QStringLiteral("id"), QStringLiteral("user-1")},
            {QStringLiteral("email"), QStringLiteral("user@example.com")},
            {QStringLiteral("credit_balance"), 100.0},
            {QStringLiteral("bonus_balance"), 0.0},
            {QStringLiteral("tier"), QStringLiteral("free")},
            {QStringLiteral("plan"), QStringLiteral("pro")},
        };
        auth.refreshProfile();
        QTRY_COMPARE_WITH_TIMEOUT(auth.plan(), QStringLiteral("pro"), 5000);
        QTRY_VERIFY_WITH_TIMEOUT(app.hdAvailable(), 5000);
        QVERIFY(backend.lastBootstrap().isEmpty());

        // An omitted optional plan is a complete profile's "no plan" value and
        // must clear the previous pro fallback instead of leaving HD stuck on.
        *profile = QJsonObject{
            {QStringLiteral("id"), QStringLiteral("user-1")},
            {QStringLiteral("email"), QStringLiteral("user@example.com")},
            {QStringLiteral("credit_balance"), 100.0},
            {QStringLiteral("bonus_balance"), 0.0},
            {QStringLiteral("tier"), QStringLiteral("free")},
        };
        auth.refreshProfile();
        QTRY_VERIFY_WITH_TIMEOUT(auth.plan().isEmpty(), 5000);
        QTRY_VERIFY_WITH_TIMEOUT(!app.hdAvailable(), 5000);

        profile->insert(QStringLiteral("tier"), QStringLiteral("PRO"));
        auth.refreshProfile();
        QTRY_COMPARE_WITH_TIMEOUT(auth.tier(), QStringLiteral("PRO"), 5000);
        QVERIFY(!auth.hdEntitled()); // backend matching is case-sensitive
        QVERIFY(!app.hdAvailable());

        const QStringList eligiblePlans = {
            QStringLiteral("starter"), QStringLiteral("pro"), QStringLiteral("mid"),
            QStringLiteral("creator"), QStringLiteral("premium"), QStringLiteral("elite"),
        };
        for (const QString &plan : eligiblePlans) {
            profile->insert(QStringLiteral("tier"), QStringLiteral("free"));
            profile->insert(QStringLiteral("plan"), plan);
            auth.refreshProfile();
            QTRY_COMPARE_WITH_TIMEOUT(auth.plan(), plan, 5000);
            QTRY_VERIFY_WITH_TIMEOUT(app.hdAvailable(), 5000);
        }
    }

    void mixed_secure_and_legacy_credentials_restore_independently()
    {
        auto verifyMixedRestore = [](bool secureAccess) {
            QSettings settings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
            settings.clear();
            SecureStore::remove(QStringLiteral("access"));
            SecureStore::remove(QStringLiteral("refresh"));
            settings.setValue(QStringLiteral("auth/authenticated"), true);
            settings.setValue(QStringLiteral("auth/access"), QStringLiteral("legacy-access"));
            settings.setValue(QStringLiteral("auth/refresh"), QStringLiteral("legacy-refresh"));
            if (secureAccess)
                QVERIFY(SecureStore::write(QStringLiteral("access"), QStringLiteral("secure-access")));
            else
                QVERIFY(SecureStore::write(QStringLiteral("refresh"), QStringLiteral("secure-refresh")));
            settings.sync();

            LoopbackApi api;
            QVERIFY(api.start());
            api.responder = [](const RecordedRequest &request) {
                if (request.path == QLatin1String("/api/v1/auth/refresh")) {
                    return MockResponse{200, R"({"access_token":"rotated-access","refresh_token":"rotated-refresh","expires_in":900})", 0};
                }
                return MockResponse{};
            };
            ConfigManager config;
            BackendClient backend;
            backend.setBaseUrl(api.baseUrl());
            AuthManager auth(&config, &backend);
            const QString expectedAccess = secureAccess ? QStringLiteral("secure-access") : QStringLiteral("legacy-access");
            const QString expectedRefresh = secureAccess ? QStringLiteral("legacy-refresh") : QStringLiteral("secure-refresh");
            const QString legacyKey = secureAccess ? QStringLiteral("auth/refresh") : QStringLiteral("auth/access");
            const QString secureKey = secureAccess ? QStringLiteral("refresh") : QStringLiteral("access");
            QVERIFY(auth.isAuthenticated());
            QCOMPARE(auth.accessToken(), expectedAccess);
            QCOMPARE(SecureStore::read(secureKey), secureAccess ? QStringLiteral("legacy-refresh") : QStringLiteral("legacy-access"));
            QVERIFY(!settings.contains(legacyKey));

            auth.refreshTokens();
            QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/auth/refresh")).size(), 1, 5000);
            const auto body = QJsonDocument::fromJson(
                api.requestsFor(QStringLiteral("/api/v1/auth/refresh")).first().body).object();
            QCOMPARE(body.value(QStringLiteral("refresh_token")).toString(), expectedRefresh);
            auth.disconnectBalanceSocket();
        };

        verifyMixedRestore(true);  // secure access + legacy refresh
        verifyMixedRestore(false); // legacy access + secure refresh
    }

    void zero_balance_does_not_clear_credit_suppression_before_bootstrap()
    {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/bootstrap")) {
                return MockResponse{200, R"({"endpoints":{},"credits":{"min_credits_to_start":0}})", 0};
            }
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        auth.applyOAuthTokens(QStringLiteral("access"), QStringLiteral("refresh"), 900);
        QWebSocket *socket = auth.findChild<QWebSocket *>();
        QVERIFY(socket);
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::ConnectedState, 5000);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 1);

        api.sendJson(QStringLiteral("/api/v1/ws"), {
            {QStringLiteral("type"), QStringLiteral("force_disconnect")},
            {QStringLiteral("reason"), QStringLiteral("credits_depleted")},
        });
        QTRY_COMPARE_WITH_TIMEOUT(auth.lastForceDisconnectCode(), QStringLiteral("credits_depleted"), 5000);
        api.closeWebSockets(QStringLiteral("/api/v1/ws"));
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::UnconnectedState, 5000);
        auth.applyBalance(0.0, 0.0);
        QTest::qWait(2500); // covers the first automatic reconnect interval
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 1);

        // An explicit configured zero is distinct and is allowed to reconnect.
        backend.fetchBootstrap();
        QTRY_VERIFY_WITH_TIMEOUT(backend.lastBootstrap().contains(QStringLiteral("credits")), 5000);
        auth.applyBalance(0.0, 0.0);
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 2, 5000);
        auth.disconnectBalanceSocket();
    }

    void capacity_dismissal_rearms_once_but_security_dismissal_does_not()
    {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) { return MockResponse{}; };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        AppController app(&auth, nullptr, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        auth.applyOAuthTokens(QStringLiteral("access"), QStringLiteral("refresh"), 900);
        QWebSocket *socket = auth.findChild<QWebSocket *>();
        QVERIFY(socket);
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::ConnectedState, 5000);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 1);

        api.sendJson(QStringLiteral("/api/v1/ws"), {
            {QStringLiteral("type"), QStringLiteral("force_disconnect")},
            {QStringLiteral("reason"), QStringLiteral("platform_budget_exhausted")},
        });
        QTRY_COMPARE_WITH_TIMEOUT(app.lockReason(), AppController::LockReason::Capacity, 5000);
        api.closeWebSockets(QStringLiteral("/api/v1/ws"));
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::UnconnectedState, 5000);
        app.dismissLockScreen();
        QVERIFY(!app.showLockScreen());
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 2, 5000);
        QWebSocket *reconnected = auth.findChild<QWebSocket *>();
        QVERIFY(reconnected);
        QTRY_COMPARE_WITH_TIMEOUT(reconnected->state(), QAbstractSocket::ConnectedState, 5000);

        // A repeated dismissal/direct request cannot create a third socket for
        // the same capacity event.
        app.dismissLockScreen();
        auth.reconnectBalanceSocketAfterCapacity();
        QTest::qWait(200);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 2);

        api.sendJson(QStringLiteral("/api/v1/ws"), {
            {QStringLiteral("type"), QStringLiteral("force_disconnect")},
            {QStringLiteral("reason"), QStringLiteral("admin")},
        });
        QTRY_COMPARE_WITH_TIMEOUT(app.lockReason(), AppController::LockReason::Security, 5000);
        api.closeWebSockets(QStringLiteral("/api/v1/ws"));
        QTRY_COMPARE_WITH_TIMEOUT(reconnected->state(), QAbstractSocket::UnconnectedState, 5000);
        app.dismissLockScreen();
        QTest::qWait(200);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 2);
        auth.disconnectBalanceSocket();
    }
};

QTEST_MAIN(SecurityRemediationTest)
#include "security_remediation.moc"
