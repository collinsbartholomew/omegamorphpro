#include "api_client_integration.h"

#include "services/ApiClient.h"

#include <QCoreApplication>
#include <QElapsedTimer>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMutex>
#include <QMutexLocker>
#include <QNetworkProxy>
#include <QScopeGuard>
#include <QTcpServer>
#include <QtTest/QtTest>

#include <array>

namespace {

constexpr qint64 maximumResponseBytes = 4LL * 1024 * 1024;
constexpr int maximumRequestBytes = 256 * 1024;
const QString accessToken = QStringLiteral("unit-access-token");

constexpr std::array<const char *, 50> contractOperations = {
    "auth.login",
    "characters.create",
    "catalog",
    "settings.plans",
    "payments.orders.create",
    "update.check",
    "auth.logout",
    "webrtc.ice",
    "credits.ledger",
    "characters.read",
    "auth.register",
    "auth.refresh",
    "auth.me",
    "auth.password_reset_request",
    "auth.password_reset",
    "auth.logout_all",
    "auth.export",
    "auth.delete",
    "bootstrap",
    "health",
    "settings.platform",
    "settings.payment_gateway",
    "settings.crypto",
    "settings.streaming_availability",
    "settings.engine_readiness",
    "settings.dashboard_notification",
    "settings.activation_plans",
    "characters.list",
    "characters.update",
    "characters.delete",
    "credits.balance",
    "payments.packages",
    "payments.orders.verify",
    "payments.orders.status",
    "payments.orders.cancel",
    "support.tickets.create",
    "downloads.list",
    "keys.status",
    "keys.lookup",
    "keys.validate",
    "streaming.session_start",
    "streaming.session_end",
    "streaming.background_presets",
    "streaming.background_select",
    "referral.my_code",
    "referral.attach",
    "recording.start",
    "recording.stop",
    "recording.finalize",
    "recordings.directory",
};

void configure(ApiClient &client, const LoopbackApi &api)
{
    client.setDeviceId(QStringLiteral("device-test-1"));
    client.setAppVersion(QStringLiteral("9.8.7"));
    client.setBaseUrl(api.baseUrl());
    client.setBearerToken(accessToken);
}

quint64 invokeContractRoute(int route, ApiClient &client)
{
    switch (route) {
    case 0:
        return client.login(QStringLiteral(" User@Example.com "), QStringLiteral("unit-password"));
    case 1:
        return client.createCharacter(QStringLiteral(" Name "), QStringLiteral(" Prompt "),
                                      QStringLiteral("https://example.com/image.png"));
    case 2:
        return client.fetchCatalog();
    case 3:
        return client.fetchPlans();
    case 4:
        return client.createPaymentOrder(QStringLiteral("pack-1"), QStringLiteral("paystack"),
                                         QStringLiteral("USD"), QStringLiteral("usdttrc20"));
    case 5:
        return client.checkUpdate(QStringLiteral("test-platform"));
    case 6:
        return client.logout(QStringLiteral("unit-refresh-token"));
    case 7:
        return client.fetchIceServers();
    case 8:
        return client.fetchCreditLedger();
    case 9:
        return client.fetchCharacter(QStringLiteral("character-1"));
    case 10:
        return client.registerAccount(QStringLiteral(" User@Example.com "), QStringLiteral("unit-password"),
                                      QStringLiteral(" Display Name "), true, QStringLiteral(" ab123 "));
    case 11:
        return client.refreshSession(QStringLiteral("unit-refresh-token"));
    case 12:
        return client.fetchCurrentUser();
    case 13:
        return client.requestPasswordReset(QStringLiteral(" User@Example.com "));
    case 14:
        return client.resetPassword(QStringLiteral("0123456789abcdef"),
                                    QStringLiteral("eight-characters"), QStringLiteral(" User@Example.com "));
    case 15:
        return client.logoutAll();
    case 16:
        return client.exportAccount();
    case 17:
        return client.deleteAccount();
    case 18:
        return client.fetchBootstrap();
    case 19:
        return client.fetchHealth();
    case 20:
        return client.fetchPlatformSettings();
    case 21:
        return client.fetchPaymentGatewaySettings();
    case 22:
        return client.fetchCryptoSettings();
    case 23:
        return client.fetchStreamingAvailability();
    case 24:
        return client.fetchEngineReadiness();
    case 25:
        return client.fetchDashboardNotification();
    case 26:
        return client.fetchActivationPlans();
    case 27:
        return client.fetchCharacters();
    case 28:
        return client.updateCharacter(QStringLiteral("character-1"),
                                      {{QStringLiteral("name"), QStringLiteral(" New Name ")},
                                       {QStringLiteral("prompt"), QStringLiteral(" New prompt ")},
                                       {QStringLiteral("is_favorite"), true},
                                       {QStringLiteral("image_url"), QVariant()}});
    case 29:
        return client.deleteCharacter(QStringLiteral("character-1"));
    case 30:
        return client.fetchCreditsBalance();
    case 31:
        return client.fetchPaymentPackages();
    case 32:
        return client.verifyPaymentOrder(QStringLiteral(" order-1 "), QStringLiteral(" ref-1 "));
    case 33:
        return client.fetchPaymentOrder(QStringLiteral(" order-1 "));
    case 34:
        return client.cancelPaymentOrder(QStringLiteral(" order-1 "));
    case 35:
        return client.createSupportTicket(QStringLiteral(" Subject "), QStringLiteral(" Message "));
    case 36:
        return client.fetchDownloads();
    case 37:
        return client.fetchKeyStatus(QStringLiteral(" ab-cd "));
    case 38:
        return client.lookupKey(QStringLiteral(" ab-cd "));
    case 39:
        return client.validateKey(QStringLiteral(" ab-cd "));
    case 40:
        return client.startStreamingSession(QStringLiteral(" lucy-2.6 "), QStringLiteral(" character-1 "),
                                            QStringLiteral("hd"), QStringLiteral(" session-1 "));
    case 41:
        return client.endStreamingSession(QStringLiteral(" session-1 "), QStringLiteral(" reconnect "));
    case 42:
        return client.fetchBackgroundPresets();
    case 43:
        return client.selectBackground(QStringLiteral(" studio "), QStringLiteral(" Prompt "));
    case 44:
        return client.fetchReferralCode();
    case 45:
        return client.attachReferral(QStringLiteral(" ab123 "));
    case 46:
        return client.startRecording({{QStringLiteral("path"), QStringLiteral("/tmp/out.mp4")},
                                      {QStringLiteral("source"), QStringLiteral("camera")},
                                      {QStringLiteral("output_dir"), QStringLiteral("/tmp")},
                                      {QStringLiteral("extension"), QStringLiteral("mp4")},
                                      {QStringLiteral("character"), QStringLiteral("character-1")}});
    case 47:
        return client.stopRecording(QStringLiteral(" user "), QStringLiteral("/tmp/out.mp4"));
    case 48:
        return client.finalizeRecording();
    case 49:
        return client.fetchRecordingsDirectory();
    default:
        return 0;
    }
}

quint64 invokeParsingRoute(int route, ApiClient &client)
{
    switch (route) {
    case 0:
        return client.fetchBootstrap();
    case 1:
        return client.fetchCatalog();
    case 2:
        return client.fetchCharacters();
    case 3:
        return client.fetchCharacter(QStringLiteral("character-1"));
    default:
        return 0;
    }
}

QJsonObject requestJson(const RecordedApiRequest &request)
{
    QJsonParseError error{};
    const QJsonDocument document = QJsonDocument::fromJson(request.body, &error);
    return error.error == QJsonParseError::NoError ? document.object() : QJsonObject{};
}

QMutex logMutex;
QStringList capturedLogs;

void captureLogMessage(QtMsgType type, const QMessageLogContext &, const QString &message)
{
    Q_UNUSED(type)
    QMutexLocker locker(&logMutex);
    capturedLogs.append(message);
}

QByteArray variantJson(const QVariant &value)
{
    return QJsonDocument::fromVariant(value).toJson(QJsonDocument::Compact);
}

void verifyProductIdentityMatching()
{
    struct ProductIdentityCase {
        const char *requested;
        const char *canonical;
        bool matches;
    };
    static const ProductIdentityCase cases[] = {
        {" secondary ", "SECONDARY", true},
        {"livemorph", "LIVEMORPH", true},
        {"lm", "livemorph", true},
        {"morph", "lm", true},
        {"live-morph", "morph", true},
        {"livemorph", "secondary", false},
        {"lm", "renamed-secondary", false},
        {"secondary", "livemorph", false},
        {"sec", "lm", false},
        {"second", "live-morph", false},
        {"product2", "morph", false},
        {"p2", "livemorph", false},
        {"secondary", "renamed-secondary", true},
        {"sec", "renamed-secondary", true},
        {"second", "renamed-secondary", true},
        {"product2", "renamed-secondary", true},
        {"p2", "renamed-secondary", true},
        {"p2", " Secondary-EU ", true},
        {"second", "product2", true},
        {"renamed-secondary", " RENAMED-SECONDARY ", true},
        {"renamed-secondary", "secondary", false},
        {"renamed-secondary", "other-secondary", false},
        {"custom-slot", "custom-slot", true},
        {"custom-slot", "livemorph", false},
        {"livemorph2", "livemorph", false},
        {"secondary", "livemorph2", true},
        {"secondary", "bad id", false},
        {"bad id", "bad id", false},
        {"", "secondary", false},
        {"secondary", "", false},
        {"livemorph", "bad id", false},
    };
    for (const ProductIdentityCase &test : cases) {
        const QString requested = QString::fromLatin1(test.requested);
        const QString canonical = QString::fromLatin1(test.canonical);
        const bool actual = ApiClient::productIdentityMatches(requested, canonical);
        QVERIFY2(actual == test.matches,
                 qPrintable(QStringLiteral("requested='%1', canonical='%2', expected=%3, actual=%4")
                                .arg(requested, canonical)
                                .arg(test.matches)
                                .arg(actual)));
    }
}

void verifyRecursiveQmlSecretBoundary()
{
    const QString secret = QStringLiteral("synthetic-recursive-secret");
    ApiResult stream;
    stream.operation = QStringLiteral("streaming.session_start");
    stream.path = QStringLiteral("/api/v1/streaming/session-start");
    stream.data = {
        {QStringLiteral("session_id"), QStringLiteral("session-public")},
        {QStringLiteral("api_key"), secret},
        {QStringLiteral("nested"), QVariantMap{
            {QStringLiteral("realtimeBaseUrl"), QStringLiteral("wss://backend.test/api/v1/realtime")},
            {QStringLiteral("history"), QVariantList{
                QVariantMap{{QStringLiteral("refresh_token"), secret},
                            {QStringLiteral("status"), QStringLiteral("visible")}},
                QVariantList{QVariantMap{{QStringLiteral("livekit_room_info"),
                                          QVariantMap{{QStringLiteral("room_token"), secret},
                                                      {QStringLiteral("token"), secret},
                                                      {QStringLiteral("room"), QStringLiteral("room-public")}}}}},
            }},
        }},
    };
    stream.items = {
        QVariantMap{{QStringLiteral("urls"), QStringLiteral("turn:127.0.0.1:3478")},
                    {QStringLiteral("username"), QStringLiteral("turn-user")},
                    {QStringLiteral("credential"), secret},
                    {QStringLiteral("nested"), QVariantList{
                        QVariantMap{{QStringLiteral("livekitToken"), secret},
                                    {QStringLiteral("public"), QStringLiteral("retained")}},
                    }}},
    };
    const QStringList contractFields {
        QStringLiteral("access_token"), QStringLiteral("accessToken"),
        QStringLiteral("refresh_token"), QStringLiteral("refreshToken"),
        QStringLiteral("token"), QStringLiteral("api_key"), QStringLiteral("apiKey"),
        QStringLiteral("accessKey"), QStringLiteral("license_key"), QStringLiteral("licenseKey"),
        QStringLiteral("engine_key"), QStringLiteral("engineKey"),
        QStringLiteral("credential"), QStringLiteral("credentials"),
        QStringLiteral("realtime_base_url"), QStringLiteral("realtimeBaseUrl"),
        QStringLiteral("realtime_url"), QStringLiteral("realtimeUrl"),
        QStringLiteral("livekit_room_info"), QStringLiteral("livekitRoomInfo"),
        QStringLiteral("livekit_url"), QStringLiteral("livekitUrl"),
        QStringLiteral("livekit_token"), QStringLiteral("livekitToken"),
        QStringLiteral("room_url"), QStringLiteral("roomUrl"),
        QStringLiteral("room_token"), QStringLiteral("roomToken"),
        QStringLiteral("password"), QStringLiteral("passwd"),
        QStringLiteral("secret"), QStringLiteral("client_secret"), QStringLiteral("clientSecret"),
        QStringLiteral("authorization"),
        QStringLiteral("code_verifier"), QStringLiteral("codeVerifier"),
        QStringLiteral("verifier"), QStringLiteral("ticket"), QStringLiteral("state"),
        QStringLiteral("reset_token"), QStringLiteral("resetToken"),
        QStringLiteral("otp"), QStringLiteral("otp_code"), QStringLiteral("otpCode"),
    };
    QVariantMap everyContractField;
    for (const QString &field : contractFields)
        everyContractField.insert(field, secret);
    stream.data.insert(QStringLiteral("all_contract_fields"), everyContractField);
    stream.items.append(QVariantMap{{QStringLiteral("deeper"), QVariantList{everyContractField}}});

    const QVariantMap publicData = stream.qmlData();
    const QVariantList publicItems = stream.qmlItems();
    QVERIFY(variantJson(stream.data).contains(secret.toUtf8()));
    QVERIFY(variantJson(stream.items).contains(secret.toUtf8()));
    QVERIFY(!variantJson(publicData).contains(secret.toUtf8()));
    QVERIFY(!variantJson(publicItems).contains(secret.toUtf8()));
    QVERIFY(!variantJson(publicData).contains("backend.test"));
    QVERIFY(publicData.contains(QStringLiteral("all_contract_fields")));
    const QVariantMap filteredContractFields = publicData.value(
        QStringLiteral("all_contract_fields")).toMap();
    QVERIFY(filteredContractFields.isEmpty());
    const QVariantMap filteredItemContractFields = publicItems.at(1).toMap()
        .value(QStringLiteral("deeper")).toList().constFirst().toMap();
    QVERIFY(filteredItemContractFields.isEmpty());
    for (const QString &field : contractFields) {
        QVERIFY(!filteredContractFields.contains(field));
        QVERIFY(!filteredItemContractFields.contains(field));
    }
    QCOMPARE(publicData.value(QStringLiteral("session_id")).toString(), QStringLiteral("session-public"));
    const QVariantMap nested = publicData.value(QStringLiteral("nested")).toMap();
    QVERIFY(!nested.contains(QStringLiteral("realtimeBaseUrl")));
    const QVariantList history = nested.value(QStringLiteral("history")).toList();
    QCOMPARE(history.size(), 2);
    QCOMPARE(history.constFirst().toMap().value(QStringLiteral("status")).toString(),
             QStringLiteral("visible"));
    const QVariantMap room = history.constLast().toList().constFirst().toMap()
                                 .value(QStringLiteral("livekit_room_info")).toMap();
    // The whole room-info contract stays native, including its public room name.
    QVERIFY(!history.constLast().toList().constFirst().toMap().contains(QStringLiteral("livekit_room_info")));
    QVERIFY(room.isEmpty());
    QCOMPARE(publicItems.constFirst().toMap().value(QStringLiteral("username")).toString(),
             QStringLiteral("turn-user"));
    QVERIFY(!publicItems.constFirst().toMap().contains(QStringLiteral("credential")));
    QCOMPARE(publicItems.constFirst().toMap().value(QStringLiteral("nested")).toList()
                 .constFirst().toMap().value(QStringLiteral("public")).toString(),
             QStringLiteral("retained"));

    ApiResult health;
    health.operation = QStringLiteral("health");
    health.path = QStringLiteral("/api/v1/health");
    health.data = {
        {QStringLiteral("status"), QStringLiteral("ok")},
        {QStringLiteral("version"), QStringLiteral("1.0.0")},
        {QStringLiteral("mongo_secondary"), true},
        {QStringLiteral("key"), QStringLiteral("ordinary-key")},
        {QStringLiteral("access_key"), QStringLiteral("ordinary-access")},
    };
    QCOMPARE(health.qmlData(), health.data);

    ApiResult order;
    order.operation = QStringLiteral("payments.orders.status");
    order.path = QStringLiteral("/api/v1/payments/orders/order-1");
    order.data = {
        {QStringLiteral("order_id"), QStringLiteral("order-1")},
        {QStringLiteral("access_key"), secret},
        {QStringLiteral("nested"), QVariantMap{{QStringLiteral("key"), secret},
                                               {QStringLiteral("plan"), QStringLiteral("pro")}}},
    };
    order.items = {QVariantMap{{QStringLiteral("access_key"), secret},
                               {QStringLiteral("status"), QStringLiteral("provisioned")}}};
    QVERIFY(order.data.value(QStringLiteral("access_key")).toString() == secret);
    QVERIFY(!variantJson(order.qmlData()).contains(secret.toUtf8()));
    QVERIFY(!variantJson(order.qmlItems()).contains(secret.toUtf8()));
    QCOMPARE(order.qmlData().value(QStringLiteral("order_id")).toString(), QStringLiteral("order-1"));
    QCOMPARE(order.qmlData().value(QStringLiteral("nested")).toMap()
                 .value(QStringLiteral("plan")).toString(), QStringLiteral("pro"));

    ApiResult license;
    license.operation = QStringLiteral("keys.status");
    license.path = QStringLiteral("/api/v1/keys/status");
    license.data = {
        {QStringLiteral("valid"), true},
        {QStringLiteral("access_key"), secret},
        {QStringLiteral("license_key"), secret},
        {QStringLiteral("nested"), QVariantMap{
            {QStringLiteral("access_key"), secret},
            {QStringLiteral("deeper"), QVariantList{
                QVariantMap{{QStringLiteral("license_key"), secret},
                            {QStringLiteral("plan"), QStringLiteral("pro")}},
            }},
        }},
    };
    license.items = {QVariantMap{
        {QStringLiteral("access_key"), secret},
        {QStringLiteral("nested"), QVariantList{QVariantMap{{QStringLiteral("license_key"), secret}}}},
    }};
    QVERIFY(variantJson(license.data).contains(secret.toUtf8()));
    QVERIFY(variantJson(license.items).contains(secret.toUtf8()));
    QVERIFY(!variantJson(license.qmlData()).contains(secret.toUtf8()));
    QVERIFY(!variantJson(license.qmlItems()).contains(secret.toUtf8()));
    QCOMPARE(license.data.value(QStringLiteral("access_key")).toString(), secret);
    QCOMPARE(license.data.value(QStringLiteral("license_key")).toString(), secret);
    QVERIFY(license.qmlData().value(QStringLiteral("valid")).toBool());
    QCOMPARE(license.qmlData().value(QStringLiteral("nested")).toMap()
                 .value(QStringLiteral("deeper")).toList().constFirst().toMap()
                 .value(QStringLiteral("plan")).toString(), QStringLiteral("pro"));

    ApiResult packages;
    packages.operation = QStringLiteral("payments.packages");
    packages.path = QStringLiteral("/api/v1/payments/packages");
    packages.items = {QVariantMap{{QStringLiteral("key"), QStringLiteral("pack-1")},
                                  {QStringLiteral("name"), QStringLiteral("Starter")}}};
    QCOMPARE(packages.qmlItems(), packages.items);
}

void verifyUnknownErrorCodeUsesGenericMessage()
{
    const QString jwt = QStringLiteral("eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9."
                                       "eyJzdWIiOiJ1c2VyLTEiLCJzZWNyZXQiOiJ4In0."
                                       "fake-signature");
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [&](const RecordedApiRequest &) {
        return LoopbackResponse{418, QStringLiteral(
            "{\"error\":\"mystery_code\",\"message\":\"Bearer %1 session detail\"}")
            .arg(jwt).toUtf8()};
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    QObject::connect(&client, &ApiClient::requestFinished, &client,
                     [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCurrentUser();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    const ApiResult &result = results.constFirst();
    QVERIFY(!result.ok);
    QCOMPARE(result.httpStatus, 418);
    QCOMPARE(result.code, QStringLiteral("mystery_code"));
    QVERIFY(result.serverMessage.contains(jwt));
    QCOMPARE(result.message, QStringLiteral("Request failed (HTTP 418)"));
    QVERIFY(!result.message.contains(QStringLiteral("Bearer")));
    QVERIFY(!result.message.contains(jwt));
    QVERIFY(!result.message.contains(QStringLiteral("session detail")));

    LoopbackApi okFalseApi;
    QVERIFY(okFalseApi.start());
    okFalseApi.responder = [&](const RecordedApiRequest &) {
        return LoopbackResponse{200, QStringLiteral(
            "{\"ok\":false,\"error\":\"mystery_code\",\"message\":\"Bearer %1\"}")
            .arg(jwt).toUtf8()};
    };
    ApiClient okFalseClient;
    configure(okFalseClient, okFalseApi);
    QList<ApiResult> okFalseResults;
    QObject::connect(&okFalseClient, &ApiClient::requestFinished, &okFalseClient,
                     [&okFalseResults](quint64, const ApiResult &entry) { okFalseResults.append(entry); });
    okFalseClient.fetchHealth();
    QTRY_COMPARE_WITH_TIMEOUT(okFalseResults.size(), 1, 5000);
    const ApiResult &okFalse = okFalseResults.constFirst();
    QVERIFY(!okFalse.ok);
    QCOMPARE(okFalse.code, QStringLiteral("mystery_code"));
    QCOMPARE(okFalse.message, QStringLiteral("Request failed (HTTP 200)"));
    QVERIFY(!okFalse.message.contains(jwt));
}

void verifyOriginChangeClearsIceCredentials()
{
    LoopbackApi firstOrigin;
    LoopbackApi secondOrigin;
    QVERIFY(firstOrigin.start());
    QVERIFY(secondOrigin.start());
    firstOrigin.responder = [](const RecordedApiRequest &) {
        return LoopbackResponse{200, QByteArrayLiteral(
            "{\"iceServers\":[{\"urls\":\"turn:127.0.0.1:3478\",\"username\":\"turn-user\",\"credential\":\"turn-secret\"}]}")};
    };
    ApiClient client;
    configure(client, firstOrigin);
    QList<ApiResult> results;
    QObject::connect(&client, &ApiClient::requestFinished, &client,
                     [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchIceServers();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QVERIFY(results.constFirst().ok);
    QCOMPARE(client.iceServers().size(), 1);
    QCOMPARE(client.iceServers().constFirst().credential, QStringLiteral("turn-secret"));

    QSignalSpy iceChanges(&client, &ApiClient::iceServersChanged);
    QVERIFY(client.setBaseUrl(secondOrigin.baseUrl()));
    QVERIFY(client.iceServers().isEmpty());
    QCOMPARE(iceChanges.size(), 1);
    QVERIFY(!client.hasBearerToken());
}

void verifyPendingOperationBackpressure()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        LoopbackResponse response{200, QByteArrayLiteral("{}")};
        response.delayMs = 30000;
        return response;
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    QObject::connect(&client, &ApiClient::requestFinished, &client,
                     [&results](quint64, const ApiResult &result) { results.append(result); });

    constexpr int limit = ApiClient::maximumPendingNonResourceOperations;
    constexpr int overflow = 13;
    for (int index = 0; index < limit + overflow; ++index) {
        const quint64 id = client.createSupportTicket(QStringLiteral("Subject"),
                                                      QStringLiteral("Message"));
        QVERIFY(id != 0);
        QCOMPARE(client.pendingOperationCount(), qMin(index + 1, limit));
        QCOMPARE(results.size(), qMax(0, index + 1 - limit));
    }
    QCOMPARE(client.pendingOperationCount(), limit);
    QCOMPARE(results.size(), overflow);
    QCOMPARE(api.requests().size(), 0);
    for (const ApiResult &result : std::as_const(results)) {
        QVERIFY(!result.ok);
        QVERIFY(!result.cancelled);
        QCOMPARE(result.failure, ApiResult::Failure::Validation);
        QCOMPARE(result.code, QStringLiteral("too_many_pending_requests"));
        QCOMPARE(result.httpStatus, 0);
        QCOMPARE(result.operation, QStringLiteral("support.tickets.create"));
    }

    QTRY_VERIFY_WITH_TIMEOUT(api.requests().size() > 0, 5000);
    QVERIFY(api.requests().size() <= limit);
    const int dispatchedBeforeCancel = api.requests().size();
    QCOMPARE(client.pendingOperationCount(), limit);
    QCOMPARE(results.size(), overflow);
    client.cancelAll();
    QCOMPARE(client.pendingOperationCount(), 0);
    QCOMPARE(results.size(), limit + overflow);
    int cancelled = 0;
    int rejected = 0;
    for (const ApiResult &result : std::as_const(results)) {
        if (result.cancelled) {
            ++cancelled;
            QCOMPARE(result.failure, ApiResult::Failure::Cancelled);
        } else if (result.code == QLatin1String("too_many_pending_requests")) {
            ++rejected;
        }
    }
    QCOMPARE(cancelled, limit);
    QCOMPARE(rejected, overflow);
    client.cancelAll();
    QCOMPARE(results.size(), limit + overflow);

    const quint64 recovered = client.createSupportTicket(QStringLiteral("Subject"),
                                                         QStringLiteral("Message"));
    QVERIFY(recovered != 0);
    QCOMPARE(client.pendingOperationCount(), 1);
    client.cancelOperation(recovered);
    QCOMPARE(client.pendingOperationCount(), 0);
    QCOMPARE(results.size(), limit + overflow + 1);
    QTest::qWait(75);
    QCOMPARE(api.requests().size(), dispatchedBeforeCancel);
    QCOMPARE(results.size(), limit + overflow + 1);
}

void verifyPreSerializationRequestGuard()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) { return LoopbackResponse{}; };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    QObject::connect(&client, &ApiClient::requestFinished, &client,
                     [&results](quint64, const ApiResult &result) { results.append(result); });

    // These calls must reject before dispatch and, critically, before a compact
    // JSON buffer can be allocated. Immediate completion also keeps a burst of
    // oversized non-resource operations out of the pending high-water mark.
    const QString arbitrarilyLarge(maximumRequestBytes * 16, QLatin1Char('x'));
    constexpr int burst = 12;
    for (int index = 0; index < burst; ++index) {
        const quint64 id = client.resetPassword(arbitrarilyLarge,
                                                QStringLiteral("eight-characters"));
        QVERIFY(id != 0);
        QCOMPARE(results.size(), index + 1);
        QCOMPARE(client.pendingOperationCount(), 0);
    }
    QCOMPARE(api.requests().size(), 0);
    for (const ApiResult &result : std::as_const(results)) {
        QVERIFY(!result.ok);
        QCOMPARE(result.failure, ApiResult::Failure::Validation);
        QCOMPARE(result.code, QStringLiteral("request_too_large"));
        QCOMPARE(result.httpStatus, 0);
        QVERIFY(!result.message.contains(arbitrarilyLarge));
    }

    // The preflight is only a lower bound. Escaped input near the boundary is
    // still serialized and checked exactly, preserving accepted requests and
    // the previous post-serialization rejection behavior.
    const QString acceptedEscapes(100000, QLatin1Char('"'));
    const quint64 accepted = client.resetPassword(acceptedEscapes,
                                                  QStringLiteral("eight-characters"));
    QVERIFY(accepted != 0);
    QCOMPARE(results.size(), burst);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), burst + 1, 5000);
    QVERIFY(results.constLast().ok);
    QCOMPARE(results.constLast().operationId, accepted);
    QCOMPARE(client.pendingOperationCount(), 0);
    QCOMPARE(api.requests().size(), 1);
    QCOMPARE(requestJson(api.requests().constFirst()).value(QStringLiteral("token")).toString().size(),
             acceptedEscapes.size());

    const QString rejectedEscapes(132000, QLatin1Char('"'));
    const quint64 rejected = client.resetPassword(rejectedEscapes,
                                                  QStringLiteral("eight-characters"));
    QVERIFY(rejected != 0);
    QCOMPARE(results.size(), burst + 1);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), burst + 2, 5000);
    QCOMPARE(results.constLast().operationId, rejected);
    QVERIFY(!results.constLast().ok);
    QCOMPARE(results.constLast().failure, ApiResult::Failure::Validation);
    QCOMPARE(results.constLast().code, QStringLiteral("request_too_large"));
    QCOMPARE(client.pendingOperationCount(), 0);
    QCOMPARE(api.requests().size(), 1);

    const quint64 invalid = client.registerAccount(QString(), arbitrarilyLarge, QString(), false);
    QVERIFY(invalid != 0);
    QCOMPARE(results.size(), burst + 3);
    QVERIFY(!results.constLast().ok);
    QCOMPARE(results.constLast().operationId, invalid);
    QCOMPARE(results.constLast().failure, ApiResult::Failure::Validation);
    QCOMPARE(results.constLast().code, QStringLiteral("invalid_argument"));
    QCOMPARE(client.pendingOperationCount(), 0);
    QCOMPARE(api.requests().size(), 1);
}

}

void ApiClientIntegrationTest::restContracts_data()
{
    QTest::addColumn<int>("route");
    QTest::addColumn<QString>("method");
    QTest::addColumn<QString>("path");
    QTest::addColumn<bool>("sendAuthorization");
    QTest::addColumn<bool>("hasBody");
    QTest::addColumn<QJsonObject>("body");
    QTest::addColumn<QByteArray>("response");
    QTest::addColumn<int>("shape");
    QTest::addColumn<int>("itemCount");
    QTest::addColumn<int>("httpStatus");

    const auto add = [&](const char *name, int route, const char *method, const char *path,
                         bool authorization, const QJsonObject &body = {},
                         const QByteArray &response = QByteArrayLiteral("{\"ok\":true}"),
                         int shape = static_cast<int>(ApiResult::PayloadShape::Object),
                         int itemCount = 0, int httpStatus = 200) {
        QTest::newRow(name)
            << route << QString::fromLatin1(method) << QString::fromLatin1(path) << authorization
            << !body.isEmpty() << body << response << shape << itemCount << httpStatus;
    };
    const int array = static_cast<int>(ApiResult::PayloadShape::Array);
    add("login", 0, "POST", "/api/v1/auth/login", false,
        {{QStringLiteral("email"), QStringLiteral("user@example.com")},
         {QStringLiteral("password"), QStringLiteral("unit-password")},
         {QStringLiteral("device_id"), QStringLiteral("device-test-1")}},
        QByteArrayLiteral("{\"access_token\":\"unit-access-token\",\"refresh_token\":\"unit-refresh-token\",\"user\":{\"id\":\"user-1\"}}"));
    add("create character", 1, "POST", "/api/v1/characters/mine", true,
        {{QStringLiteral("name"), QStringLiteral("Name")},
         {QStringLiteral("prompt"), QStringLiteral("Prompt")},
         {QStringLiteral("image_url"), QStringLiteral("https://example.com/image.png")}},
        QByteArrayLiteral("{\"character\":{\"id\":\"character-1\"}}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 0, 201);
    add("catalog array", 2, "GET", "/api/v1/catalog", false, {},
        QByteArrayLiteral("[{\"id\":\"entry-1\"}]"), array, 1);
    add("plans array field", 3, "GET", "/api/v1/settings/plans", false, {},
        QByteArrayLiteral("{\"plans\":[{\"id\":\"plan-1\"}]}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 1);
    add("create order", 4, "POST", "/api/v1/payments/orders", true,
        {{QStringLiteral("package_key"), QStringLiteral("pack-1")},
         {QStringLiteral("provider"), QStringLiteral("paystack")},
         {QStringLiteral("device_id"), QStringLiteral("device-test-1")},
         {QStringLiteral("currency"), QStringLiteral("USD")},
         {QStringLiteral("pay_currency"), QStringLiteral("usdttrc20")}},
        QByteArrayLiteral("{\"ok\":true}"), static_cast<int>(ApiResult::PayloadShape::Object), 0, 201);
    add("public update", 5, "POST", "/api/v1/update/check", false,
        {{QStringLiteral("version"), QStringLiteral("9.8.7")},
         {QStringLiteral("platform"), QStringLiteral("test-platform")}});
    add("logout omits bearer", 6, "POST", "/api/v1/auth/logout", false,
        {{QStringLiteral("refresh_token"), QStringLiteral("unit-refresh-token")}});
    add("ICE array field", 7, "GET", "/api/v1/webrtc/ice-servers", true, {},
        QByteArrayLiteral("{\"iceServers\":[{\"urls\":\"stun:127.0.0.1:3478\"}]}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 1);
    add("ledger array", 8, "GET", "/api/v1/credits/ledger", true, {},
        QByteArrayLiteral("[{\"delta\":1}]"), array, 1);
    add("character object field", 9, "GET", "/api/v1/characters/mine/character-1", true, {},
        QByteArrayLiteral("{\"character\":{\"id\":\"character-1\"}}"));
    add("register", 10, "POST", "/api/v1/auth/register", false,
        {{QStringLiteral("email"), QStringLiteral("user@example.com")},
         {QStringLiteral("password"), QStringLiteral("unit-password")},
         {QStringLiteral("display_name"), QStringLiteral("Display Name")},
         {QStringLiteral("accepted_terms"), true},
         {QStringLiteral("device_id"), QStringLiteral("device-test-1")},
         {QStringLiteral("referral_code"), QStringLiteral("AB123")}},
        QByteArrayLiteral("{\"access_token\":\"unit-access-token\",\"refresh_token\":\"unit-refresh-token\",\"user\":{\"id\":\"user-1\"}}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 0, 201);
    add("refresh", 11, "POST", "/api/v1/auth/refresh", false,
        {{QStringLiteral("refresh_token"), QStringLiteral("unit-refresh-token")}},
        QByteArrayLiteral("{\"access_token\":\"fresh-access-token\",\"refresh_token\":\"next-refresh-token\"}"));
    add("current user", 12, "GET", "/api/v1/auth/me", true);
    add("password reset request", 13, "POST", "/api/v1/auth/password-reset-request", false,
        {{QStringLiteral("email"), QStringLiteral("user@example.com")}});
    add("password reset", 14, "POST", "/api/v1/auth/password-reset", false,
        {{QStringLiteral("token"), QStringLiteral("0123456789abcdef")},
         {QStringLiteral("password"), QStringLiteral("eight-characters")},
         {QStringLiteral("email"), QStringLiteral("user@example.com")}});
    add("logout all", 15, "POST", "/api/v1/auth/logout_all", true);
    add("export account", 16, "POST", "/api/v1/auth/export", true);
    add("delete account", 17, "POST", "/api/v1/auth/delete_account", true);
    add("bootstrap", 18, "GET", "/api/v1/bootstrap", false);
    add("public health metadata", 19, "GET", "/api/v1/health", false, {},
        QByteArrayLiteral("{\"status\":\"ok\",\"version\":\"1.0.0\",\"mongo_secondary\":true}"));
    add("platform settings", 20, "GET", "/api/v1/settings/platform-settings", false);
    add("payment gateway settings", 21, "GET", "/api/v1/settings/payment-gateway", false);
    add("crypto settings", 22, "GET", "/api/v1/settings/crypto", false, {},
        QByteArrayLiteral("{\"coins\":[{\"id\":\"btc\"}]}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 1);
    add("streaming availability", 23, "GET", "/api/v1/settings/streaming-availability", false);
    add("engine readiness", 24, "GET", "/api/v1/settings/engine-key", true, {},
        QByteArrayLiteral("{\"configured\":true,\"mode\":\"proxy\"}"));
    add("dashboard notification", 25, "GET", "/api/v1/settings/dashboard-notification", false, {},
        QByteArrayLiteral("{\"notification\":null}"));
    add("activation plans", 26, "GET", "/api/v1/settings/activation-plans", false, {},
        QByteArrayLiteral("{\"plans\":[{\"id\":\"pro\"}]}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 1);
    add("characters array field", 27, "GET", "/api/v1/characters/mine", true, {},
        QByteArrayLiteral("{\"characters\":[{\"id\":\"character-1\"}]}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 1);
    add("update character", 28, "PUT", "/api/v1/characters/mine/character-1", true,
        {{QStringLiteral("name"), QStringLiteral("New Name")},
         {QStringLiteral("prompt"), QStringLiteral("New prompt")},
         {QStringLiteral("is_favorite"), true},
         {QStringLiteral("image_url"), QJsonValue::Null}},
        QByteArrayLiteral("{\"character\":{\"id\":\"character-1\",\"name\":\"New Name\"}}"));
    add("delete character", 29, "DELETE", "/api/v1/characters/mine/character-1", true);
    add("credit balance", 30, "GET", "/api/v1/credits/balance", true, {},
        QByteArrayLiteral("{\"credit_balance\":7,\"bonus_balance\":2,\"total\":9,\"credits\":9,\"plan\":\"pro\"}"));
    add("payment packages", 31, "GET", "/api/v1/payments/packages", false, {},
        QByteArrayLiteral("{\"packages\":[{\"key\":\"pack-1\"}]}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 1);
    add("verify order", 32, "POST", "/api/v1/payments/orders/verify", true,
        {{QStringLiteral("order_id"), QStringLiteral("order-1")},
         {QStringLiteral("reference"), QStringLiteral("ref-1")}},
        QByteArrayLiteral("{\"order_id\":\"order-1\",\"status\":\"provisioned\",\"access_key\":\"UNIT-LICENSE-KEY\"}"));
    add("poll order", 33, "GET", "/api/v1/payments/orders/order-1", true, {},
        QByteArrayLiteral("{\"order_id\":\"order-1\",\"status\":\"pending\"}"));
    add("cancel order", 34, "POST", "/api/v1/payments/orders/cancel", true,
        {{QStringLiteral("order_id"), QStringLiteral("order-1")}},
        QByteArrayLiteral("{\"order_id\":\"order-1\",\"status\":\"cancelled\"}"));
    add("support ticket", 35, "POST", "/api/v1/support/tickets", true,
        {{QStringLiteral("subject"), QStringLiteral("Subject")},
         {QStringLiteral("message"), QStringLiteral("Message")}});
    add("downloads", 36, "GET", "/api/v1/downloads/list", true, {},
        QByteArrayLiteral("{\"downloads\":[{\"id\":\"download-1\"}]}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 1);
    const QJsonObject licenseBody {{QStringLiteral("key"), QStringLiteral("AB-CD")},
                                   {QStringLiteral("device_id"), QStringLiteral("device-test-1")}};
    const QByteArray licenseResponse = QByteArrayLiteral(
        "{\"valid\":true,\"nested\":{\"access_key\":\"UNIT-LICENSE-KEY\","
        "\"history\":[{\"key\":\"UNIT-LICENSE-KEY\",\"plan\":\"pro\"}]}}");
    add("key status", 37, "POST", "/api/v1/keys/status", true, licenseBody, licenseResponse);
    add("key lookup", 38, "POST", "/api/v1/keys/lookup", true, licenseBody, licenseResponse);
    add("key validate", 39, "POST", "/api/v1/keys/validate", true, licenseBody, licenseResponse);
    add("stream credential rotation", 40, "POST", "/api/v1/streaming/session-start", true,
        {{QStringLiteral("model"), QStringLiteral("lucy-2.6")},
         {QStringLiteral("character_id"), QStringLiteral("character-1")},
         {QStringLiteral("tier"), QStringLiteral("hd")},
         {QStringLiteral("session_id"), QStringLiteral("session-1")}},
        QByteArrayLiteral("{\"session_id\":\"session-1\",\"realtime_base_url\":\"wss://backend.test/api/v1/realtime\",\"api_key\":\"single-use-control-credential\",\"credits_per_second\":2}"));
    add("end stream", 41, "POST", "/api/v1/streaming/end", true,
        {{QStringLiteral("session_id"), QStringLiteral("session-1")},
         {QStringLiteral("reason"), QStringLiteral("reconnect")}});
    add("background presets", 42, "GET", "/api/v1/streaming/background-presets", false, {},
        QByteArrayLiteral("{\"presets\":[{\"id\":\"studio\"}]}"),
        static_cast<int>(ApiResult::PayloadShape::Object), 1);
    add("select background", 43, "POST", "/api/v1/streaming/background-select", true,
        {{QStringLiteral("preset_id"), QStringLiteral("studio")},
         {QStringLiteral("prompt"), QStringLiteral("Prompt")}});
    add("referral code", 44, "GET", "/api/v1/referral/my-code", true);
    add("attach referral", 45, "POST", "/api/v1/referral/attach", true,
        {{QStringLiteral("referral_code"), QStringLiteral("AB123")},
         {QStringLiteral("device_id"), QStringLiteral("device-test-1")}});
    add("start recording", 46, "POST", "/api/v1/recording/start", true,
        {{QStringLiteral("path"), QStringLiteral("/tmp/out.mp4")},
         {QStringLiteral("source"), QStringLiteral("camera")},
         {QStringLiteral("output_dir"), QStringLiteral("/tmp")},
         {QStringLiteral("extension"), QStringLiteral("mp4")},
         {QStringLiteral("character"), QStringLiteral("character-1")}});
    add("stop recording", 47, "POST", "/api/v1/recording/stop", true,
        {{QStringLiteral("reason"), QStringLiteral("user")},
         {QStringLiteral("path"), QStringLiteral("/tmp/out.mp4")}});
    add("finalize recording", 48, "POST", "/api/v1/recording/finalize", true);
    add("recordings directory", 49, "GET", "/api/v1/recordings/directory", true, {},
        QByteArrayLiteral("{\"directory\":\"Videos/secondary\"}"));
}

void ApiClientIntegrationTest::restContracts()
{
    QFETCH(int, route);
    QFETCH(QString, method);
    QFETCH(QString, path);
    QFETCH(bool, sendAuthorization);
    QFETCH(bool, hasBody);
    QFETCH(QJsonObject, body);
    QFETCH(QByteArray, response);
    QFETCH(int, shape);
    QFETCH(int, itemCount);
    QFETCH(int, httpStatus);

    QVERIFY(route >= 0);
    QVERIFY(route < static_cast<int>(contractOperations.size()));
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [response, httpStatus](const RecordedApiRequest &) {
        return LoopbackResponse{httpStatus, response};
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    const quint64 id = invokeContractRoute(route, client);
    QVERIFY(id != 0);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QCOMPARE(api.requests().size(), 1);
    const RecordedApiRequest &request = api.requests().constFirst();
    QCOMPARE(request.method, method);
    QCOMPARE(request.path, path);
    QVERIFY(!request.target.contains(QLatin1Char('?')));
    QCOMPARE(request.headers.value(QStringLiteral("x-frontend-id")), QByteArray("secondary"));
    QCOMPARE(request.headers.value(QStringLiteral("x-client-product")), QByteArray("secondary"));
    QCOMPARE(request.headers.value(QStringLiteral("x-device-id")), QByteArray("device-test-1"));
    QCOMPARE(request.headers.value(QStringLiteral("x-app-version")), QByteArray("9.8.7"));
    QCOMPARE(request.headers.value(QStringLiteral("accept")), QByteArray("application/json"));
    QCOMPARE(request.headers.value(QStringLiteral("cache-control")), QByteArray("no-store"));
    QCOMPARE(request.headers.contains(QStringLiteral("authorization")), sendAuthorization);
    if (sendAuthorization)
        QCOMPARE(request.headers.value(QStringLiteral("authorization")),
                 QByteArray("Bearer ") + accessToken.toUtf8());
    if (hasBody) {
        QCOMPARE(request.headers.value(QStringLiteral("content-type")), QByteArray("application/json"));
        QCOMPARE(requestJson(request), body);
    } else {
        QVERIFY(request.body.isEmpty());
    }
    const ApiResult &result = results.constFirst();
    QVERIFY(result.ok);
    QCOMPARE(result.failure, ApiResult::Failure::None);
    QVERIFY(!result.cancelled);
    QVERIFY(!result.stale);
    QCOMPARE(result.networkError, 0);
    QVERIFY(result.code.isEmpty());
    QCOMPARE(result.operationId, id);
    QCOMPARE(result.operation,
             QString::fromLatin1(contractOperations.at(static_cast<std::size_t>(route))));
    QCOMPARE(result.path, path);
    QCOMPARE(static_cast<int>(result.payloadShape), shape);
    QCOMPARE(result.items.size(), itemCount);
    QCOMPARE(result.httpStatus, httpStatus);
    if (route == 0 || route == 10 || route == 11) {
        QVERIFY(!result.data.value(QStringLiteral("access_token")).toString().isEmpty());
        QVERIFY(!result.data.value(QStringLiteral("refresh_token")).toString().isEmpty());
        QVERIFY(!result.qmlData().contains(QStringLiteral("access_token")));
        QVERIFY(!result.qmlData().contains(QStringLiteral("refresh_token")));
    } else if (route == 19) {
        QCOMPARE(result.qmlData(), result.data);
        QCOMPARE(result.qmlData().value(QStringLiteral("status")).toString(), QStringLiteral("ok"));
        QCOMPARE(result.qmlData().value(QStringLiteral("version")).toString(), QStringLiteral("1.0.0"));
        QCOMPARE(result.qmlData().value(QStringLiteral("mongo_secondary")).toBool(), true);
    } else if (route == 32) {
        QCOMPARE(result.data.value(QStringLiteral("access_key")).toString(),
                 QStringLiteral("UNIT-LICENSE-KEY"));
        QVERIFY(!result.qmlData().contains(QStringLiteral("access_key")));
        QCOMPARE(result.qmlData().value(QStringLiteral("order_id")).toString(), QStringLiteral("order-1"));
    } else if (route >= 37 && route <= 39) {
        const QVariantMap nativeNested = result.data.value(QStringLiteral("nested")).toMap();
        QCOMPARE(nativeNested.value(QStringLiteral("access_key")).toString(),
                 QStringLiteral("UNIT-LICENSE-KEY"));
        const QVariantMap publicNested = result.qmlData().value(QStringLiteral("nested")).toMap();
        QVERIFY(!publicNested.contains(QStringLiteral("access_key")));
        const QVariantList history = publicNested.value(QStringLiteral("history")).toList();
        QCOMPARE(history.size(), 1);
        QVERIFY(!history.constFirst().toMap().contains(QStringLiteral("key")));
        QCOMPARE(history.constFirst().toMap().value(QStringLiteral("plan")).toString(),
                 QStringLiteral("pro"));
        QVERIFY(!variantJson(result.qmlData()).contains("UNIT-LICENSE-KEY"));
    } else if (route == 40) {
        QCOMPARE(result.data.value(QStringLiteral("api_key")).toString(),
                 QStringLiteral("single-use-control-credential"));
        QVERIFY(result.data.contains(QStringLiteral("realtime_base_url")));
        QVERIFY(!result.qmlData().contains(QStringLiteral("api_key")));
        QVERIFY(!result.qmlData().contains(QStringLiteral("realtime_base_url")));
        QCOMPARE(result.qmlData().value(QStringLiteral("session_id")).toString(), QStringLiteral("session-1"));
    }
}

void ApiClientIntegrationTest::configurationAndValidation()
{
    verifyProductIdentityMatching();

    ApiClient client;
    QVERIFY(!client.setBaseUrl(QStringLiteral("http://example.com")));
    QVERIFY(!client.setBaseUrl(QStringLiteral("https://user:pass@example.com")));
    QVERIFY(!client.setBaseUrl(QStringLiteral("https://example.com/api")));
    QVERIFY(!client.setProductId(QStringLiteral("livemorph")));
    QVERIFY(!client.setDeviceId(QStringLiteral("bad\r\nheader")));
    QVERIFY(!client.setDeviceId(QStringLiteral("non-ascii-\u00e9")));
    QVERIFY(!client.setAppVersion(QStringLiteral("bad\nversion")));

    LoopbackApi api;
    QVERIFY(api.start());
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    const QString oversized(300000, QLatin1Char('x'));
    client.resetPassword(oversized, QStringLiteral("eight-characters"));
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QCOMPARE(results.constFirst().failure, ApiResult::Failure::Validation);
    QCOMPARE(results.constFirst().code, QStringLiteral("request_too_large"));
    QVERIFY(!results.constFirst().message.contains(oversized));
    QCOMPARE(api.requests().size(), 0);
    verifyOriginChangeClearsIceCredentials();
    verifyPendingOperationBackpressure();
}

void ApiClientIntegrationTest::authenticationIsRequiredOnlyForProtectedRoutes()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) { return LoopbackResponse{}; };
    ApiClient client;
    client.setBaseUrl(api.baseUrl());
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCurrentUser();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QCOMPARE(results.constFirst().failure, ApiResult::Failure::Authentication);
    QCOMPARE(results.constFirst().httpStatus, 401);
    QCOMPARE(api.requests().size(), 0);

    client.setBearerToken(accessToken);
    client.fetchBootstrap();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 2, 5000);
    QVERIFY(results.constLast().ok);
    QCOMPARE(api.requests().size(), 1);
    QVERIFY(!api.requests().constFirst().headers.contains(QStringLiteral("authorization")));
}

void ApiClientIntegrationTest::responseParsing_data()
{
    QTest::addColumn<int>("route");
    QTest::addColumn<QByteArray>("raw");
    QTest::addColumn<QByteArray>("contentType");
    QTest::addColumn<QString>("code");
    const auto add = [](const char *name, int route, const QByteArray &raw, const char *code,
                        const QByteArray &type = QByteArrayLiteral("application/json")) {
        QTest::newRow(name) << route << raw << type << QString::fromLatin1(code);
    };
    add("malformed JSON", 0, "{]", "malformed_response");
    add("wrong content type", 0, "{}", "invalid_content_type", "text/plain");
    add("array on object route", 0, "[]", "unexpected_response_shape");
    add("populated array on object route", 0, "[{\"ok\":true}]", "unexpected_response_shape");
    add("scalar boolean on object route", 0, "true", "malformed_response");
    add("scalar null on array route", 1, "null", "malformed_response");
    add("scalar number on array route", 1, "42", "malformed_response");
    add("scalar string on object-field route", 3, "\"character-1\"", "malformed_response");
    add("array on object-field route", 3, "[]", "unexpected_response_shape");
    add("object on array route", 1, "{}", "unexpected_response_shape");
    add("missing array field", 2, "{}", "unexpected_response_shape");
    add("wrong array field", 2, "{\"characters\":{}}", "unexpected_response_shape");
    add("missing object field", 3, "{}", "unexpected_response_shape");
    add("empty HTTP 200", 0, "", "malformed_response");
    QByteArray deep(65, '[');
    deep += '0';
    deep += QByteArray(65, ']');
    add("depth limit", 1, deep, "json_depth_exceeded");
}

void ApiClientIntegrationTest::responseParsing()
{
    QFETCH(int, route);
    QFETCH(QByteArray, raw);
    QFETCH(QByteArray, contentType);
    QFETCH(QString, code);
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [&](const RecordedApiRequest &) {
        LoopbackResponse response;
        response.body = raw;
        response.contentType = contentType;
        return response;
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    const quint64 id = invokeParsingRoute(route, client);
    QVERIFY(id != 0);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    const ApiResult &result = results.constFirst();
    QCOMPARE(result.operationId, id);
    QVERIFY(!result.ok);
    QVERIFY(!result.cancelled);
    QVERIFY(!result.stale);
    QCOMPARE(result.failure, ApiResult::Failure::InvalidResponse);
    QCOMPARE(result.code, code);
    QCOMPARE(result.httpStatus, 200);
    QCOMPARE(result.payloadShape, ApiResult::PayloadShape::Empty);
    QVERIFY(result.data.isEmpty());
    QVERIFY(result.items.isEmpty());
    QCOMPARE(api.requests().size(), 1);
}

void ApiClientIntegrationTest::noContentIsTheOnlyEmptySuccess()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        LoopbackResponse response;
        response.status = 204;
        response.body.clear();
        return response;
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.deleteCharacter(QStringLiteral("character-1"));
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QVERIFY(results.constFirst().ok);
    QCOMPARE(results.constFirst().httpStatus, 204);
    QCOMPARE(results.constFirst().payloadShape, ApiResult::PayloadShape::Empty);
}

void ApiClientIntegrationTest::responseSizeLimits()
{
    for (int mode = 0; mode < 2; ++mode) {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [mode](const RecordedApiRequest &) {
            LoopbackResponse response;
            if (mode == 0) {
                response.body.clear();
                response.declaredContentLength = maximumResponseBytes + 1;
            } else {
                response.body = QByteArray(maximumResponseBytes + 32, 'x');
                response.omitContentLength = true;
            }
            return response;
        };
        ApiClient client;
        configure(client, api);
        QList<ApiResult> results;
        connect(&client, &ApiClient::requestFinished, this,
                [&results](quint64, const ApiResult &result) { results.append(result); });
        client.fetchBootstrap();
        QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
        QVERIFY(!results.constFirst().ok);
        QCOMPARE(results.constFirst().failure, ApiResult::Failure::InvalidResponse);
        QCOMPARE(results.constFirst().code, QStringLiteral("response_too_large"));
    }
    verifyPreSerializationRequestGuard();
}

void ApiClientIntegrationTest::domainFailureIsNotReportedAsSuccess()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        return LoopbackResponse{200, "{\"ok\":false,\"error\":\"bad_request\",\"message\":\"bad\ninput\"}"};
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchBootstrap();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    const ApiResult &result = results.constFirst();
    QVERIFY(!result.ok);
    QCOMPARE(result.failure, ApiResult::Failure::Http);
    QCOMPARE(result.code, QStringLiteral("bad_request"));
    QCOMPARE(result.serverMessage, QStringLiteral("bad input"));
    QCOMPARE(result.message, QStringLiteral("Invalid request"));
}

void ApiClientIntegrationTest::httpErrorMetadataAndRetryAfter_data()
{
    QTest::addColumn<QByteArray>("retryAfter");
    QTest::addColumn<int>("expectedSeconds");
    QTest::newRow("delta seconds") << QByteArray("12") << 12;
    QTest::newRow("overflow clamped") << QByteArray("999999999999999999999") << 86400;
    QTest::newRow("negative rejected") << QByteArray("-4") << 0;
    QTest::newRow("garbage rejected") << QByteArray("soon") << 0;
}

void ApiClientIntegrationTest::httpErrorMetadataAndRetryAfter()
{
    QFETCH(QByteArray, retryAfter);
    QFETCH(int, expectedSeconds);
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [&](const RecordedApiRequest &) {
        LoopbackResponse response;
        response.status = 429;
        response.body = "{\"error\":\"rate_limited\",\"message\":\"too\nmany\tattempts\"}";
        response.extraHeaders = {{QByteArray("Retry-After"), retryAfter}};
        return response;
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchPlans();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    const ApiResult &result = results.constFirst();
    QVERIFY(!result.ok);
    QCOMPARE(result.httpStatus, 429);
    QCOMPARE(result.code, QStringLiteral("rate_limited"));
    QCOMPARE(result.retryAfterSeconds, expectedSeconds);
    QCOMPARE(result.serverMessage, QStringLiteral("too many attempts"));
    QVERIFY(!result.message.contains(QStringLiteral("too many attempts"), Qt::CaseInsensitive)
            || result.message == QStringLiteral("Too many attempts — please wait"));
}

void ApiClientIntegrationTest::internalErrorsUseSafeLocalMessage()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        return LoopbackResponse{500, "{\"error\":\"internal\",\"message\":\"private database detail\"}"};
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCurrentUser();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    const ApiResult &result = results.constFirst();
    QCOMPARE(result.code, QStringLiteral("internal"));
    QCOMPARE(result.serverMessage, QStringLiteral("private database detail"));
    QCOMPARE(result.message, QStringLiteral("Server error — please try again later"));
    QVERIFY(!result.message.contains(QStringLiteral("database"), Qt::CaseInsensitive));

    verifyUnknownErrorCodeUsesGenericMessage();
}

void ApiClientIntegrationTest::redirectsAreRejected()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [&](const RecordedApiRequest &) {
        LoopbackResponse response;
        response.status = 302;
        response.extraHeaders = {{QByteArray("Location"), QByteArray("/api/v1/auth/me")}};
        return response;
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCurrentUser();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QCOMPARE(results.constFirst().code, QStringLiteral("redirect_rejected"));
    QCOMPARE(results.constFirst().httpStatus, 302);
    QCOMPARE(api.requests().size(), 1);
}

void ApiClientIntegrationTest::transportFailureIsSafe()
{
    QTcpServer reservation;
    QVERIFY(reservation.listen(QHostAddress::LocalHost, 0));
    const quint16 port = reservation.serverPort();
    reservation.close();
    ApiClient client;
    client.setBaseUrl(QStringLiteral("http://127.0.0.1:%1").arg(port));
    client.setBearerToken(accessToken);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCurrentUser();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QCOMPARE(results.constFirst().failure, ApiResult::Failure::Transport);
    QCOMPARE(results.constFirst().code, QStringLiteral("transport_error"));
    QVERIFY(!results.constFirst().message.contains(accessToken));
    QVERIFY(results.constFirst().serverMessage.isEmpty());
}

void ApiClientIntegrationTest::requestContextIsCapturedAtEnqueue()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) { return LoopbackResponse{}; };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.createPaymentOrder(QStringLiteral("pack-1"), QStringLiteral("paystack"));
    QVERIFY(client.setDeviceId(QStringLiteral("device-test-2")));
    QVERIFY(client.setAppVersion(QStringLiteral("10.0.0")));
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QCOMPARE(api.requests().size(), 1);
    const RecordedApiRequest &request = api.requests().constFirst();
    QCOMPARE(request.headers.value(QStringLiteral("x-device-id")), QByteArray("device-test-1"));
    QCOMPARE(request.headers.value(QStringLiteral("x-app-version")), QByteArray("9.8.7"));
    QCOMPARE(requestJson(request).value(QStringLiteral("device_id")).toString(),
             QStringLiteral("device-test-1"));
}

void ApiClientIntegrationTest::refreshIsSingleFlightAndRetriesWithNewToken()
{
    LoopbackApi api;
    QVERIFY(api.start());
    const QString freshToken = QStringLiteral("fresh-access-token");
    api.responder = [&](const RecordedApiRequest &request) {
        if (request.path == QLatin1String("/api/v1/auth/refresh"))
            return LoopbackResponse{200, "{\"access_token\":\"fresh-access-token\",\"refresh_token\":\"next-refresh\"}"};
        const bool authorized = request.headers.value(QStringLiteral("authorization"))
                                == QByteArray("Bearer ") + freshToken.toUtf8();
        if (!authorized)
            return LoopbackResponse{401, "{\"error\":\"unauthorized\",\"message\":\"expired\"}"};
        return LoopbackResponse{200, request.path == QLatin1String("/api/v1/credits/balance")
                                         ? QByteArray("{\"credit_balance\":7}")
                                         : QByteArray("{\"id\":\"user-1\"}")};
    };
    ApiClient client;
    configure(client, api);
    int refreshSignals = 0;
    int refreshOperations = 0;
    QList<ApiResult> originals;
    connect(&client, &ApiClient::refreshRequired, this, [&](quint64) {
        ++refreshSignals;
        client.refreshSession(QStringLiteral("unit-refresh-token"));
    });
    connect(&client, &ApiClient::requestFinished, this,
            [&](quint64, const ApiResult &result) {
                if (result.operation == QLatin1String("auth.refresh")) {
                    ++refreshOperations;
                    client.setBearerToken(result.data.value(QStringLiteral("access_token")).toString());
                } else {
                    originals.append(result);
                }
            });
    client.fetchCurrentUser();
    client.fetchCreditsBalance();
    QTRY_COMPARE_WITH_TIMEOUT(originals.size(), 2, 5000);
    for (const ApiResult &result : std::as_const(originals))
        QVERIFY(result.ok);
    QCOMPARE(refreshSignals, 1);
    QCOMPARE(refreshOperations, 1);
    QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/refresh")).size(), 1);
    QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/me")).size(), 2);
    QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/credits/balance")).size(), 2);
    const RecordedApiRequest refresh = api.requestsFor(QStringLiteral("/api/v1/auth/refresh")).constFirst();
    QVERIFY(!refresh.headers.contains(QStringLiteral("authorization")));
    QCOMPARE(requestJson(refresh).value(QStringLiteral("refresh_token")).toString(),
             QStringLiteral("unit-refresh-token"));
    QVERIFY(!client.refreshPending());
}

void ApiClientIntegrationTest::refreshFailureReleasesAllWaiters()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        return LoopbackResponse{401, "{\"error\":\"unauthorized\",\"message\":\"expired\"}"};
    };
    ApiClient client;
    configure(client, api);
    int refreshSignals = 0;
    QList<ApiResult> results;
    connect(&client, &ApiClient::refreshRequired, this, [&](quint64) { ++refreshSignals; });
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCurrentUser();
    QTRY_VERIFY_WITH_TIMEOUT(client.refreshPending(), 5000);
    client.fetchCreditsBalance();
    QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/credits/balance")).size(), 1, 5000);
    QTest::qWait(75);
    client.failRefresh();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 2, 5000);
    for (const ApiResult &result : std::as_const(results)) {
        QCOMPARE(result.failure, ApiResult::Failure::Authentication);
        QCOMPARE(result.httpStatus, 401);
        QCOMPARE(result.message, QStringLiteral("Authentication expired — sign in again"));
    }
    QCOMPARE(refreshSignals, 1);
    QVERIFY(!client.refreshPending());
}

void ApiClientIntegrationTest::repeatedUnauthorizedDoesNotLoop()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        return LoopbackResponse{401, "{\"error\":\"unauthorized\",\"message\":\"expired\"}"};
    };
    ApiClient client;
    configure(client, api);
    int refreshSignals = 0;
    QList<ApiResult> results;
    connect(&client, &ApiClient::refreshRequired, this, [&](quint64) {
        ++refreshSignals;
        client.setBearerToken(QStringLiteral("fresh-access-token"));
    });
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCurrentUser();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/me")).size(), 2);
    QCOMPARE(refreshSignals, 1);
    QCOMPARE(results.constFirst().failure, ApiResult::Failure::Authentication);
    QCOMPARE(results.constFirst().httpStatus, 401);
}

void ApiClientIntegrationTest::sameTokenDoesNotResolveRefresh()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &request) {
        const bool fresh = request.headers.value(QStringLiteral("authorization"))
                           == QByteArray("Bearer fresh-access-token");
        return fresh ? LoopbackResponse{200, "{\"id\":\"user-1\"}"}
                     : LoopbackResponse{401, "{\"error\":\"unauthorized\"}"};
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCurrentUser();
    QTRY_VERIFY_WITH_TIMEOUT(client.refreshPending(), 5000);
    const quint64 epoch = client.tokenEpoch();
    client.setBearerToken(accessToken);
    QCOMPARE(client.tokenEpoch(), epoch);
    QVERIFY(client.refreshPending());
    QTest::qWait(50);
    QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/me")).size(), 1);
    client.setBearerToken(QStringLiteral("fresh-access-token"));
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QVERIFY(results.constFirst().ok);
    QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/me")).size(), 2);
}

void ApiClientIntegrationTest::tokenChangeBeforeUnauthorizedRetriesWithoutRefresh()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &request) {
        const bool fresh = request.headers.value(QStringLiteral("authorization"))
                           == QByteArray("Bearer fresh-access-token");
        LoopbackResponse response = fresh ? LoopbackResponse{200, "{\"credit_balance\":9}"}
                                          : LoopbackResponse{401, "{\"error\":\"unauthorized\"}"};
        response.delayMs = fresh ? 0 : 100;
        return response;
    };
    ApiClient client;
    configure(client, api);
    int refreshSignals = 0;
    QList<ApiResult> results;
    connect(&client, &ApiClient::refreshRequired, this, [&](quint64) { ++refreshSignals; });
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCreditsBalance();
    QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/credits/balance")).size(), 1, 5000);
    client.setBearerToken(QStringLiteral("fresh-access-token"));
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QVERIFY(results.constFirst().ok);
    QCOMPARE(refreshSignals, 0);
    QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/credits/balance")).size(), 2);
}

void ApiClientIntegrationTest::cancellationFencesLateResponse()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        LoopbackResponse response{200, "{\"credit_balance\":1}"};
        response.delayMs = 200;
        return response;
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    const quint64 id = client.fetchCreditsBalance();
    QTRY_COMPARE_WITH_TIMEOUT(api.requests().size(), 1, 5000);
    client.cancelOperation(id);
    QCOMPARE(results.size(), 1);
    QVERIFY(results.constFirst().cancelled);
    QCOMPARE(results.constFirst().failure, ApiResult::Failure::Cancelled);
    QCOMPARE(results.constFirst().operationId, id);
    QTest::qWait(300);
    QCOMPARE(results.size(), 1);
}

void ApiClientIntegrationTest::cancelAllClearsRefreshWaiters()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        return LoopbackResponse{401, "{\"error\":\"unauthorized\"}"};
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCurrentUser();
    QTRY_VERIFY_WITH_TIMEOUT(client.refreshPending(), 5000);
    client.cancelAll();
    QCOMPARE(results.size(), 1);
    QVERIFY(results.constFirst().cancelled);
    QVERIFY(!client.refreshPending());
    client.setBearerToken(QStringLiteral("fresh-access-token"));
    QTest::qWait(75);
    QCOMPARE(results.size(), 1);
    QCOMPARE(api.requests().size(), 1);

    const quint64 singleWaiter = client.fetchCurrentUser();
    QTRY_VERIFY_WITH_TIMEOUT(client.refreshPending(), 5000);
    client.cancelOperation(singleWaiter);
    QCOMPARE(results.size(), 2);
    QVERIFY(results.constLast().cancelled);
    QCOMPARE(results.constLast().operationId, singleWaiter);
    QVERIFY(!client.refreshPending());
    client.setBearerToken(QStringLiteral("another-access-token"));
    QTest::qWait(75);
    QCOMPARE(results.size(), 2);
    QCOMPARE(api.requests().size(), 2);
}

void ApiClientIntegrationTest::staleCharacterResponseCannotBeatMutation()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &request) {
        if (request.method == QLatin1String("GET")) {
            LoopbackResponse response{200, "{\"character\":{\"id\":\"character-1\",\"name\":\"old\"}}"};
            response.delayMs = 200;
            return response;
        }
        return LoopbackResponse{200, "{\"character\":{\"id\":\"character-1\",\"name\":\"new\"}}"};
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchCharacter(QStringLiteral(" character-1 "));
    QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/characters/mine/character-1")).size(), 1,
                              5000);
    client.updateCharacter(QStringLiteral("character-1"), {{QStringLiteral("name"), QStringLiteral("new")}});
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 2, 5000);
    QVERIFY(results.at(0).stale);
    QCOMPARE(results.at(0).failure, ApiResult::Failure::Stale);
    QVERIFY(results.at(1).ok);
    QCOMPARE(results.at(1).data.value(QStringLiteral("character")).toMap()
                 .value(QStringLiteral("name")).toString(), QStringLiteral("new"));
    QVERIFY(results.at(0).generation < results.at(1).generation);
    QCOMPARE(client.currentGeneration(QStringLiteral("characters.item.character-1")),
             results.at(1).generation);
}

void ApiClientIntegrationTest::staleOrderResponseCannotBeatCancellation()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &request) {
        if (request.method == QLatin1String("GET")) {
            LoopbackResponse response{200, "{\"order_id\":\"order-1\",\"status\":\"pending\"}"};
            response.delayMs = 200;
            return response;
        }
        return LoopbackResponse{200, "{\"order_id\":\"order-1\",\"status\":\"cancelled\"}"};
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    client.fetchPaymentOrder(QStringLiteral(" order-1 "));
    QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/payments/orders/order-1")).size(), 1,
                              5000);
    client.cancelPaymentOrder(QStringLiteral("order-1"));
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 2, 5000);
    QVERIFY(results.at(0).stale);
    QVERIFY(results.at(1).ok);
    QCOMPARE(results.at(1).data.value(QStringLiteral("status")).toString(), QStringLiteral("cancelled"));
    QCOMPARE(client.currentGeneration(QStringLiteral("payments.order.order-1")),
             results.at(1).generation);
}

void ApiClientIntegrationTest::secretsAreNotLogged()
{
    verifyRecursiveQmlSecretBoundary();

    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        return LoopbackResponse{500, "{\"error\":\"internal\",\"message\":\"unit-access-token unit-password\"}"};
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    {
        QMutexLocker locker(&logMutex);
        capturedLogs.clear();
    }
    qInstallMessageHandler(captureLogMessage);
    const auto restoreHandler = qScopeGuard([] { qInstallMessageHandler(nullptr); });
    client.fetchCurrentUser();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QVERIFY(!results.constFirst().message.contains(accessToken));
    QMutexLocker locker(&logMutex);
    for (const QString &message : std::as_const(capturedLogs)) {
        QVERIFY(!message.contains(QStringLiteral("unit-access-token")));
        QVERIFY(!message.contains(QStringLiteral("unit-password")));
        QVERIFY(!message.contains(QStringLiteral("unit-refresh-token")));
    }
}

void ApiClientIntegrationTest::timeoutAfterResponseHeadersIsTyped()
{
    LoopbackApi api;
    QVERIFY(api.start());
    api.responder = [](const RecordedApiRequest &) {
        LoopbackResponse response;
        response.body = "{";
        response.declaredContentLength = 2;
        response.keepOpen = true;
        return response;
    };
    ApiClient client;
    configure(client, api);
    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    QElapsedTimer elapsed;
    elapsed.start();
    client.fetchHealth();
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 17000);
    QVERIFY(elapsed.elapsed() >= 14000);
    QCOMPARE(results.constFirst().failure, ApiResult::Failure::Timeout);
    QCOMPARE(results.constFirst().code, QStringLiteral("timeout"));
    QCOMPARE(results.constFirst().httpStatus, 200);
}

int main(int argc, char **argv)
{
    QCoreApplication application(argc, argv);
    QCoreApplication::setApplicationName(QStringLiteral("OmegaMorphApiClientIntegration"));
    QNetworkProxy::setApplicationProxy(QNetworkProxy(QNetworkProxy::NoProxy));
    qRegisterMetaType<ApiResult>("ApiResult");
    ApiClientIntegrationTest test;
    return QTest::qExec(&test, argc, argv);
}
