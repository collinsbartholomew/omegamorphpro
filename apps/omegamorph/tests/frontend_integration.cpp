#include "core/AccountServices.h"
#include "core/AppController.h"
#include "core/LicenseController.h"
#include "core/MediaController.h"
#include "core/PresetSyncController.h"
#include "core/SessionController.h"
#include "models/BillingModel.h"
#include "models/ModelRegistry.h"
#include "models/PresetModel.h"
#include "models/UsageModel.h"
#include "services/ApiClient.h"
#include "services/DecartLiveKitSession.h"
#include "services/RealtimeSignaling.h"

#include "loopback_api.h"

#include <QtTest/QtTest>

#include <QClipboard>
#include <QCoreApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkProxy>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QQmlApplicationEngine>
#include <QQmlComponent>
#include <QQmlContext>
#include <QUuid>
#include <QVariantMap>

#include <memory>
#include <mutex>

namespace {

class FakeDecartDriver final : public DecartDriver
{
public:
    void connect(const DecartConnectConfig &config, const DecartDriverCallbacks &callbacks) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_configs.append(config);
            m_callbacks = callbacks;
            ++m_connectCount;
        }
        if (callbacks.onSessionId)
            callbacks.onSessionId(QStringLiteral("livekit-runtime-session"));
        if (callbacks.onState)
            callbacks.onState(QStringLiteral("connected"));
    }

    void disconnect() override
    {
        std::lock_guard lock(m_mutex);
        ++m_disconnectCount;
    }

    void setPrompt(const QString &prompt, bool) override
    {
        std::lock_guard lock(m_mutex);
        m_prompts.append(prompt);
    }

    void setImage(const QString &, const QString &, bool) override {}
    void clearImage() override {}
    void captureFrame(const QImage &) override {}

    QList<DecartConnectConfig> configs() const
    {
        std::lock_guard lock(m_mutex);
        return m_configs;
    }

    QStringList prompts() const
    {
        std::lock_guard lock(m_mutex);
        return m_prompts;
    }

    int connectCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_connectCount;
    }

    int disconnectCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_disconnectCount;
    }

private:
    mutable std::mutex m_mutex;
    QList<DecartConnectConfig> m_configs;
    DecartDriverCallbacks m_callbacks;
    QStringList m_prompts;
    int m_connectCount = 0;
    int m_disconnectCount = 0;
};

QVariantMap sessionStartData(const QString &sessionId, const QString &credential,
                             const QString &realtimeUrl)
{
    return {
        {QStringLiteral("session_id"), sessionId},
        {QStringLiteral("realtime_base_url"), realtimeUrl},
        {QStringLiteral("api_key"), credential},
        {QStringLiteral("model"), QStringLiteral("lucy-2.6")},
        {QStringLiteral("credits_per_second"), 2.0},
        {QStringLiteral("credits"), QVariantMap{{QStringLiteral("total"), 42.0}}}
    };
}

QJsonObject requestJson(const RecordedApiRequest &request)
{
    return QJsonDocument::fromJson(request.body).object();
}

std::optional<ApiResult> completedResult(const QList<ApiResult> &results, quint64 operationId)
{
    for (const ApiResult &result : results) {
        if (result.operationId == operationId)
            return result;
    }
    return std::nullopt;
}

void verifyRequest(const RecordedApiRequest &request, const QString &method,
                   const QString &target, const QByteArray &authorization,
                   const std::optional<QJsonObject> &expectedBody = std::nullopt)
{
    QCOMPARE(request.method, method);
    QCOMPARE(request.target, target);
    QCOMPARE(request.path, target);
    QCOMPARE(request.header(QByteArrayLiteral("accept")), QByteArrayLiteral("application/json"));
    QCOMPARE(request.header(QByteArrayLiteral("x-frontend-id")), QByteArrayLiteral("secondary"));
    QCOMPARE(request.header(QByteArrayLiteral("x-client-product")), QByteArrayLiteral("secondary"));
    QCOMPARE(request.header(QByteArrayLiteral("x-device-id")), QByteArrayLiteral("device-1"));
    QCOMPARE(request.header(QByteArrayLiteral("x-app-version")), QByteArrayLiteral("1.0.0-test"));
    QCOMPARE(request.header(QByteArrayLiteral("user-agent")), QByteArrayLiteral("OmegaMorph/1.0.0-test"));
    QCOMPARE(request.header(QByteArrayLiteral("cache-control")), QByteArrayLiteral("no-store"));
    QCOMPARE(request.header(QByteArrayLiteral("authorization")), authorization);
    if (!expectedBody) {
        QVERIFY(request.body.isEmpty());
        QVERIFY(request.header(QByteArrayLiteral("content-type")).isEmpty());
        return;
    }
    QCOMPARE(request.header(QByteArrayLiteral("content-type")), QByteArrayLiteral("application/json"));
    QJsonParseError error{};
    const QJsonDocument document = QJsonDocument::fromJson(request.body, &error);
    QCOMPARE(error.error, QJsonParseError::NoError);
    QVERIFY(document.isObject());
    QCOMPARE(document.object(), *expectedBody);
}

bool configureClient(ApiClient &client, const LoopbackApi &server)
{
    return client.setBaseUrl(server.baseUrl())
        && client.setDeviceId(QStringLiteral("device-1"))
        && client.setAppVersion(QStringLiteral("1.0.0-test"));
}

LoopbackResponse jsonResponse(int status, const QByteArray &body)
{
    LoopbackResponse response;
    response.status = status;
    response.body = body;
    return response;
}

bool startLoopback(LoopbackApi &api)
{
    if (!api.start() || api.port() == 0)
        return false;
    const QUrl origin(api.baseUrl());
    return origin.isValid() && origin.scheme() == QLatin1String("http")
        && origin.host() == QLatin1String("127.0.0.1") && origin.port() == api.port()
        && origin.path().isEmpty() && !origin.hasQuery() && !origin.hasFragment();
}

QString sameOriginRealtimeUrl(const LoopbackApi &server)
{
    return QStringLiteral("ws://127.0.0.1:%1/api/v1/realtime").arg(server.port());
}

QByteArray sessionStartJson(const QString &sessionId, const QString &credential,
                            const LoopbackApi &server)
{
    return QJsonDocument::fromVariant(sessionStartData(sessionId, credential,
                                                       sameOriginRealtimeUrl(server)))
        .toJson(QJsonDocument::Compact);
}

void isolateApplication()
{
    QStandardPaths::setTestModeEnabled(true);
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorphTest"));
    QCoreApplication::setApplicationName(QUuid::createUuid().toString(QUuid::WithoutBraces));
}

}

class FrontendIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void init();
    void authLoginRefreshAndLogout();
    void bootstrapIdentityAndAllowedModels();
    void liveKitCredentialCreationAndRotation();
    void licenseActivationAndOneTimeSecret();
    void licensePlaintextStaysOutOfQmlBroadcast();
    void billingPackagesOrdersProvisioningBalance();
    void presetServerSyncAndLocalPersistence();
    void ledgerDownloadAndUsageAggregation();
    void supportProfileExportDeleteAndReset();
    void malformedDelayedCancellationAndIdempotentShutdown();
};

void FrontendIntegrationTest::init()
{
    qRegisterMetaType<ApiResult>();
    QNetworkProxy::setApplicationProxy(QNetworkProxy(QNetworkProxy::NoProxy));
    isolateApplication();
}

void FrontendIntegrationTest::authLoginRefreshAndLogout()
{
    LoopbackApi api;
    QVERIFY(startLoopback(api));
    ApiClient client(QStringLiteral("secondary"));
    QVERIFY(configureClient(client, api));
    client.setBearerToken(QStringLiteral("stale-access"));

    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    api.responder = [](const RecordedApiRequest &request) {
        if (request.path == QStringLiteral("/api/v1/auth/login"))
            return jsonResponse(200, QByteArrayLiteral("{\"access_token\":\"acc-1\",\"refresh_token\":\"ref-1\",\"expires_in\":900}"));
        if (request.path == QStringLiteral("/api/v1/auth/refresh"))
            return jsonResponse(200, QByteArrayLiteral("{\"access_token\":\"acc-2\",\"refresh_token\":\"ref-2\",\"expires_in\":900}"));
        if (request.path == QStringLiteral("/api/v1/auth/logout"))
            return jsonResponse(200, QByteArrayLiteral("{}"));
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    const quint64 loginId = client.login(QStringLiteral(" User@Example.com "), QStringLiteral("password"));
    QVERIFY(loginId > 0);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    QVERIFY(results.constLast().ok);
    QCOMPARE(results.constLast().operationId, loginId);
    QCOMPARE(results.constLast().data.value(QStringLiteral("access_token")).toString(), QStringLiteral("acc-1"));
    QCOMPARE(results.constLast().data.value(QStringLiteral("refresh_token")).toString(), QStringLiteral("ref-1"));
    QCOMPARE(api.count(QStringLiteral("/api/v1/auth/login")), 1);
    const RecordedApiRequest loginRequest = api.requestsFor(QStringLiteral("/api/v1/auth/login")).constFirst();
    verifyRequest(loginRequest, QStringLiteral("POST"), QStringLiteral("/api/v1/auth/login"), {},
                  QJsonObject{{QStringLiteral("email"), QStringLiteral("user@example.com")},
                              {QStringLiteral("password"), QStringLiteral("password")},
                              {QStringLiteral("device_id"), QStringLiteral("device-1")}});

    const quint64 refreshId = client.refreshSession(QStringLiteral("ref-1"));
    QVERIFY(refreshId > 0);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 2, 5000);
    QVERIFY(results.constLast().ok);
    QCOMPARE(results.constLast().operationId, refreshId);
    QCOMPARE(results.constLast().data.value(QStringLiteral("access_token")).toString(), QStringLiteral("acc-2"));
    QCOMPARE(results.constLast().data.value(QStringLiteral("refresh_token")).toString(), QStringLiteral("ref-2"));
    const RecordedApiRequest refreshRequest = api.requestsFor(QStringLiteral("/api/v1/auth/refresh")).constFirst();
    verifyRequest(refreshRequest, QStringLiteral("POST"), QStringLiteral("/api/v1/auth/refresh"), {},
                  QJsonObject{{QStringLiteral("refresh_token"), QStringLiteral("ref-1")}});

    client.setBearerToken(QStringLiteral("acc-2"));
    const quint64 logoutId = client.logout(QStringLiteral("ref-2"));
    QVERIFY(logoutId > 0);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 3, 5000);
    QVERIFY(results.constLast().ok);
    QCOMPARE(results.constLast().operationId, logoutId);
    const RecordedApiRequest logoutRequest = api.requestsFor(QStringLiteral("/api/v1/auth/logout")).constFirst();
    verifyRequest(logoutRequest, QStringLiteral("POST"), QStringLiteral("/api/v1/auth/logout"), {},
                  QJsonObject{{QStringLiteral("refresh_token"), QStringLiteral("ref-2")}});
    QCOMPARE(api.requests().size(), 3);
    client.cancelAll();
}

void FrontendIntegrationTest::bootstrapIdentityAndAllowedModels()
{
    const QString bootstrapPath = QStringLiteral("/api/v1/bootstrap");
    LoopbackApi server;
    QVERIFY(startLoopback(server));
    ApiClient client(QStringLiteral("secondary"));
    QVERIFY(configureClient(client, server));
    client.setBearerToken(QStringLiteral("must-not-be-sent"));

    int bootstrapCalls = 0;
    server.responder = [&bootstrapCalls](const RecordedApiRequest &) {
        ++bootstrapCalls;
        const QJsonObject body{
            {QStringLiteral("ok"), true},
            {QStringLiteral("product"), bootstrapCalls == 1 ? QStringLiteral(" Secondary ")
                                                              : QStringLiteral("livemorph")},
            {QStringLiteral("decart"), QJsonObject{
                {QStringLiteral("default_model"), QStringLiteral("lucy-2.1")},
                {QStringLiteral("allowed_models"), QJsonArray{
                    QStringLiteral("lucy-2.1"), QStringLiteral("lucy-2.6"),
                    QStringLiteral("not-registered"), QStringLiteral("lucy-2.1")}},
            }},
        };
        return jsonResponse(200, QJsonDocument(body).toJson(QJsonDocument::Compact));
    };

    QList<ApiResult> results;
    connect(&client, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    AppController controller(nullptr);
    const QStringList expectedModels{QStringLiteral("lucy-2.1"), QStringLiteral("lucy-2.6")};
    const quint64 accepted = client.fetchBootstrap();
    QVERIFY(accepted > 0);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
    const auto acceptedResult = completedResult(results, accepted);
    QVERIFY(acceptedResult.has_value());
    QVERIFY(acceptedResult->ok);
    QVERIFY(AppController::bootstrapTenantMatches(client.productId(), acceptedResult->data));
    QCOMPARE(AppController::canonicalProductId(acceptedResult->data), QStringLiteral("secondary"));
    controller.setTenantValidated(true);
    controller.applyAllowedModels(acceptedResult->data);
    QVERIFY(controller.isTenantValidated());
    QCOMPARE(controller.allowedModelIds(), expectedModels);
    QVERIFY(controller.isModelAllowed(QStringLiteral(" lucy-2.1 ")));
    QVERIFY(!controller.isModelAllowed(QStringLiteral("lucy-restyle-2")));
    QVERIFY(ModelRegistry::validateBootstrap(acceptedResult->data).isValid());
    QCOMPARE(ModelRegistry::validateSelection(QStringLiteral("lucy-restyle-2"), ModelSurface::Realtime,
                                               acceptedResult->data).error,
             ModelValidationError::ModelNotAllowed);

    const quint64 rejected = client.fetchBootstrap();
    QVERIFY(rejected > 0);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 2, 5000);
    const auto rejectedResult = completedResult(results, rejected);
    QVERIFY(rejectedResult.has_value());
    QVERIFY(rejectedResult->ok);
    QVERIFY(!AppController::bootstrapTenantMatches(client.productId(), rejectedResult->data));
    controller.setTenantValidated(AppController::bootstrapTenantMatches(client.productId(), rejectedResult->data));
    QVERIFY(!controller.isTenantValidated());
    QCOMPARE(controller.allowedModelIds(), expectedModels);

    const QList<RecordedApiRequest> requests = server.requestsFor(bootstrapPath);
    QCOMPARE(requests.size(), 2);
    for (const RecordedApiRequest &request : requests)
        verifyRequest(request, QStringLiteral("GET"), bootstrapPath, {});
    QCOMPARE(server.requests().size(), 2);
    client.cancelAll();
}

void FrontendIntegrationTest::liveKitCredentialCreationAndRotation()
{
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    const QString endPath = QStringLiteral("/api/v1/streaming/end");
    LoopbackApi server;
    QVERIFY(startLoopback(server));
    int startCalls = 0;
    server.responder = [&](const RecordedApiRequest &request) {
        if (request.path == QLatin1String("/api/v1/streaming/session-start")) {
            ++startCalls;
            return jsonResponse(200, sessionStartJson(QStringLiteral("intent-1"),
                                                      QStringLiteral("credential-%1").arg(startCalls),
                                                      server));
        }
        if (request.path == QLatin1String("/api/v1/streaming/end"))
            return jsonResponse(204, QByteArray());
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    ApiClient api(QStringLiteral("secondary"));
    QVERIFY(configureClient(api, server));
    api.setBearerToken(QStringLiteral("user-jwt"));
    RealtimeSignaling signaling(QStringLiteral("secondary"), QStringLiteral("device-1"));
    MediaController media;
    SessionController controller(&api, &signaling, &media);
    controller.setAccessToken(QStringLiteral("user-jwt"));
    const auto fake = std::make_shared<FakeDecartDriver>();
    signaling.setDriverFactory([fake]() { return fake; });

    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
    QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), QStringLiteral("character-1"),
                                    QStringLiteral("hd")));
    QVERIFY(controller.m_startOperation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(server.count(startPath), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(startedSpy.count(), 1, 1000);
    QCOMPARE(controller.state(), SessionController::State::Connected);
    QCOMPARE(controller.sessionId(), QStringLiteral("intent-1"));
    QCOMPARE(controller.creditsPerSecond(), 2.0);
    QCOMPARE(controller.availableCredits(), 42.0);
    QTRY_COMPARE_WITH_TIMEOUT(fake->configs().size(), 1, 5000);
    QCOMPARE(fake->configs().constFirst().credential, QStringLiteral("credential-1"));
    QCOMPARE(fake->configs().constFirst().intentId, QStringLiteral("intent-1"));
    QCOMPARE(fake->configs().constFirst().tier, QStringLiteral("hd"));
    QVERIFY(fake->configs().constFirst().credential != QStringLiteral("user-jwt"));
    QVERIFY(controller.m_realtimeCredential.isEmpty());
    QVERIFY(controller.submitPrompt(QStringLiteral("frontend prompt")));
    QTRY_VERIFY_WITH_TIMEOUT(fake->prompts().contains(QStringLiteral("frontend prompt")), 5000);

    QList<RecordedApiRequest> startRequests = server.requestsFor(startPath);
    QCOMPARE(startRequests.size(), 1);
    verifyRequest(startRequests.constFirst(), QStringLiteral("POST"), startPath,
                  QByteArrayLiteral("Bearer user-jwt"),
                  QJsonObject{{QStringLiteral("model"), QStringLiteral("lucy-2.6")},
                              {QStringLiteral("character_id"), QStringLiteral("character-1")},
                              {QStringLiteral("tier"), QStringLiteral("hd")}});

    controller.reconnect();
    QCOMPARE(controller.reconnectAttempt(), 1);
    QVERIFY(controller.m_reconnectTimer.isActive());
    QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
    QVERIFY(controller.m_startPending);
    QVERIFY(controller.m_startOperation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(server.count(startPath), 2, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(controller.sessionId(), QStringLiteral("intent-1"));
    QTRY_COMPARE_WITH_TIMEOUT(fake->configs().size(), 2, 5000);
    QCOMPARE(fake->configs().at(1).credential, QStringLiteral("credential-2"));
    QCOMPARE(fake->configs().at(1).intentId, QStringLiteral("intent-1"));
    QVERIFY(fake->configs().at(1).credential != QStringLiteral("user-jwt"));
    QVERIFY(controller.m_realtimeCredential.isEmpty());

    startRequests = server.requestsFor(startPath);
    QCOMPARE(startRequests.size(), 2);
    verifyRequest(startRequests.at(1), QStringLiteral("POST"), startPath,
                  QByteArrayLiteral("Bearer user-jwt"),
                  QJsonObject{{QStringLiteral("model"), QStringLiteral("lucy-2.6")},
                              {QStringLiteral("character_id"), QStringLiteral("character-1")},
                              {QStringLiteral("tier"), QStringLiteral("hd")},
                              {QStringLiteral("session_id"), QStringLiteral("intent-1")}});

    controller.stopSession(QStringLiteral("user"));
    controller.stopSession(QStringLiteral("duplicate-user-stop"));
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCount(), 2, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(server.count(endPath), 1, 5000);
    QCOMPARE(stoppedSpy.count(), 1);
    QCOMPARE(stoppedSpy.constFirst().constFirst().toString(), QStringLiteral("user"));
    QVERIFY(!controller.isActive());
    QCOMPARE(controller.state(), SessionController::State::Idle);
    QVERIFY(controller.m_realtimeCredential.isEmpty());
    const RecordedApiRequest endRequest = server.requestsFor(endPath).constFirst();
    verifyRequest(endRequest, QStringLiteral("POST"), endPath, QByteArrayLiteral("Bearer user-jwt"),
                  QJsonObject{{QStringLiteral("session_id"), QStringLiteral("intent-1")},
                              {QStringLiteral("reason"), QStringLiteral("user")}});
    QCOMPARE(startCalls, 2);
    QCOMPARE(server.requests().size(), 3);
    media.shutdown();
    media.shutdown();
    api.cancelAll();
    api.cancelAll();
}

void FrontendIntegrationTest::licenseActivationAndOneTimeSecret()
{
    const QString validatePath = QStringLiteral("/api/v1/keys/validate");
    const QString statusPath = QStringLiteral("/api/v1/keys/status");
    const QString balancePath = QStringLiteral("/api/v1/credits/balance");
    const QString secret = QStringLiteral("TEST-LICENSE-KEY");
    LoopbackApi server;
    QVERIFY(startLoopback(server));

    QJsonObject activationPayload{
        {QStringLiteral("valid"), true},
        {QStringLiteral("found"), true},
        {QStringLiteral("active"), true},
        {QStringLiteral("expired"), false},
        {QStringLiteral("reason"), QString()},
        {QStringLiteral("plan"), QStringLiteral("pro")},
        {QStringLiteral("product"), QStringLiteral("secondary")},
        {QStringLiteral("activated_at"), QStringLiteral("2026-01-01T00:00:00Z")},
        {QStringLiteral("expires_at"), QStringLiteral("2030-01-01T00:00:00Z")},
        {QStringLiteral("device_id"), QStringLiteral("device-1")},
        {QStringLiteral("access_key"), secret},
        {QStringLiteral("credits"), QJsonObject{{QStringLiteral("purchased"), 75.0},
                                                {QStringLiteral("bonus"), 25.0},
                                                {QStringLiteral("total"), 100.0}}}
    };
    QJsonObject statusPayload = activationPayload;
    statusPayload.remove(QStringLiteral("access_key"));
    statusPayload.remove(QStringLiteral("credits"));
    server.responder = [&](const RecordedApiRequest &request) {
        if (request.path == validatePath)
            return jsonResponse(200, QJsonDocument(activationPayload).toJson(QJsonDocument::Compact));
        if (request.path == statusPath)
            return jsonResponse(200, QJsonDocument(statusPayload).toJson(QJsonDocument::Compact));
        if (request.path == balancePath)
            return jsonResponse(200, QByteArrayLiteral(
                "{\"credit_balance\":75,\"bonus_balance\":25,\"total\":100,\"credits\":100,\"plan\":\"pro\"}"));
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    ApiClient api(QStringLiteral("secondary"));
    QVERIFY(configureClient(api, server));
    api.setBearerToken(QStringLiteral("user-jwt"));
    BillingModel billing(&api);
    LicenseController controller(&api, &billing);
    QSignalSpy activationSpy(&controller, &LicenseController::activationSucceeded);

    const quint64 operation = controller.activate(QStringLiteral(" test-license-key "));
    QVERIFY(operation > 0);
    QVERIFY(controller.activating());
    QCOMPARE(controller.activate(secret), operation);
    QTRY_COMPARE_WITH_TIMEOUT(activationSpy.count(), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(server.count(statusPath), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(server.count(balancePath), 1, 5000);
    QTRY_VERIFY_WITH_TIMEOUT(!controller.statusLoading() && !billing.balanceLoading(), 5000);
    QVERIFY(controller.activationCompleted());
    QVERIFY(!controller.activating());
    QVERIFY(controller.licenseValid());
    QVERIFY(controller.activationError().isEmpty());
    QVERIFY(controller.statusError().isEmpty());
    QCOMPARE(controller.totalCredits(), 100.0);
    QCOMPARE(controller.takeActivationSecret(), secret);
    QVERIFY(controller.revealConsumed());
    QVERIFY(!controller.activationSecretAvailable());
    QVERIFY(controller.takeActivationSecret().isEmpty());
    QVERIFY(!controller.maskedSecret().isEmpty());
    QVERIFY(controller.maskedSecret() != secret);
    QCOMPARE(controller.displayedSecret(), controller.maskedSecret());

    verifyRequest(server.requestsFor(validatePath).constFirst(), QStringLiteral("POST"), validatePath,
                  QByteArrayLiteral("Bearer user-jwt"),
                  QJsonObject{{QStringLiteral("key"), secret},
                              {QStringLiteral("device_id"), QStringLiteral("device-1")}});
    verifyRequest(server.requestsFor(statusPath).constFirst(), QStringLiteral("POST"), statusPath,
                  QByteArrayLiteral("Bearer user-jwt"),
                  QJsonObject{{QStringLiteral("device_id"), QStringLiteral("device-1")}});
    verifyRequest(server.requestsFor(balancePath).constFirst(), QStringLiteral("GET"), balancePath,
                  QByteArrayLiteral("Bearer user-jwt"));
    QCOMPARE(server.requests().size(), 3);
    controller.shutdown();
    controller.shutdown();
    billing.shutdown();
    billing.shutdown();
    api.cancelAll();
    api.cancelAll();
}

void FrontendIntegrationTest::licensePlaintextStaysOutOfQmlBroadcast()
{
    const QString secret = QStringLiteral("synthetic-qml-boundary-secret");
    LoopbackApi api;
    QVERIFY(startLoopback(api));
    api.responder = [&secret](const RecordedApiRequest &request) {
        if (request.path == QStringLiteral("/api/v1/keys/validate")) {
            const QJsonObject body {
                {QStringLiteral("valid"), true},
                {QStringLiteral("found"), true},
                {QStringLiteral("active"), true},
                {QStringLiteral("expired"), false},
                {QStringLiteral("reason"), QString()},
                {QStringLiteral("plan"), QStringLiteral("pro")},
                {QStringLiteral("product"), QStringLiteral("secondary")},
                {QStringLiteral("activated_at"), QStringLiteral("2026-01-01T00:00:00Z")},
                {QStringLiteral("expires_at"), QStringLiteral("2030-01-01T00:00:00Z")},
                {QStringLiteral("device_id"), QStringLiteral("device-1")},
                {QStringLiteral("access_key"), secret},
                {QStringLiteral("key"), secret},
                {QStringLiteral("credits"), QJsonObject{{QStringLiteral("total"), 42.0}}}
            };
            return jsonResponse(200, QJsonDocument(body).toJson(QJsonDocument::Compact));
        }
        if (request.path == QStringLiteral("/api/v1/keys/status")) {
            return jsonResponse(200, QByteArrayLiteral(
                "{\"valid\":true,\"found\":true,\"active\":true,\"expired\":false,"
                "\"reason\":\"\",\"plan\":\"pro\",\"product\":\"secondary\","
                "\"activated_at\":\"2026-01-01T00:00:00Z\",\"expires_at\":\"2030-01-01T00:00:00Z\","
                "\"device_id\":\"device-1\"}"));
        }
        if (request.path == QStringLiteral("/api/v1/credits/balance"))
            return jsonResponse(200, QByteArrayLiteral("{\"credit_balance\":42,\"total\":42}"));
        if (request.path == QStringLiteral("/api/v1/health")) {
            return jsonResponse(200, QByteArrayLiteral(
                "{\"version\":\"1.0.0\",\"key\":\"ordinary-key\",\"access_key\":\"ordinary-access\"}"));
        }
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    ApiClient client(QStringLiteral("secondary"));
    QVERIFY(configureClient(client, api));
    client.setBearerToken(QStringLiteral("synthetic-token"));
    BillingModel billing(&client);
    LicenseController controller(&client, &billing);

    QQmlApplicationEngine engine;
    engine.rootContext()->setContextProperty(QStringLiteral("api"), &client);
    QQmlComponent component(&engine);
    component.setData(R"QML(
import QtQuick
Connections {
    target: api
    property int activationOperation: 0
    property int healthOperation: 0
    property bool sawActivation: false
    property bool activationHasAccessKey: false
    property bool activationHasKey: false
    property string activationJson: ""
    property bool sawHealth: false
    property var healthData: null
    function onRequestFinished(operationId, result) {
        if (operationId === activationOperation) {
            sawActivation = true
            activationHasAccessKey = result.data.access_key !== undefined
            activationHasKey = result.data.key !== undefined
            activationJson = JSON.stringify(result.data)
        } else if (operationId === healthOperation) {
            sawHealth = true
            healthData = result.data
        }
    }
}
)QML", QUrl(QStringLiteral("qrc:/license-boundary.qml")));
    QObject *listener = component.create();
    QVERIFY(listener != nullptr);

    const quint64 activationId = controller.activate(secret);
    QVERIFY(activationId > 0);
    listener->setProperty("activationOperation", QVariant::fromValue(activationId));
    QTRY_VERIFY_WITH_TIMEOUT(controller.activationSecretAvailable(), 5000);
    QTRY_VERIFY_WITH_TIMEOUT(listener->property("sawActivation").toBool(), 5000);
    QVERIFY(!listener->property("activationHasAccessKey").toBool());
    QVERIFY(!listener->property("activationHasKey").toBool());
    const QString publicJson = listener->property("activationJson").toString();
    QVERIFY(!publicJson.contains(secret));
    QVERIFY(publicJson.contains(QStringLiteral("pro")));
    verifyRequest(api.requestsFor(QStringLiteral("/api/v1/keys/validate")).constFirst(),
                  QStringLiteral("POST"), QStringLiteral("/api/v1/keys/validate"),
                  QByteArrayLiteral("Bearer synthetic-token"),
                  QJsonObject{{QStringLiteral("key"), secret.toUpper()},
                              {QStringLiteral("device_id"), QStringLiteral("device-1")}});

    QClipboard *clipboard = QGuiApplication::clipboard();
    QVERIFY(clipboard != nullptr);
    clipboard->clear(QClipboard::Clipboard);
    QVERIFY(controller.copyActivationSecretToClipboard());
    QCOMPARE(clipboard->text(QClipboard::Clipboard), secret.toUpper());
    QVERIFY(!controller.copyActivationSecretToClipboard());
    QCOMPARE(clipboard->text(QClipboard::Clipboard), secret.toUpper());
    QTRY_COMPARE_WITH_TIMEOUT(api.count(QStringLiteral("/api/v1/keys/status")), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(api.count(QStringLiteral("/api/v1/credits/balance")), 1, 5000);
    QTRY_VERIFY_WITH_TIMEOUT(!controller.statusLoading() && !billing.balanceLoading(), 5000);
    client.cancelAll();

    const quint64 healthId = client.fetchHealth();
    QVERIFY(healthId > 0);
    listener->setProperty("healthOperation", QVariant::fromValue(healthId));
    QTRY_VERIFY_WITH_TIMEOUT(listener->property("sawHealth").toBool(), 5000);
    const QVariantMap health = listener->property("healthData").toMap();
    QCOMPARE(health.value(QStringLiteral("key")).toString(), QStringLiteral("ordinary-key"));
    QCOMPARE(health.value(QStringLiteral("access_key")).toString(), QStringLiteral("ordinary-access"));
    verifyRequest(api.requestsFor(QStringLiteral("/api/v1/health")).constFirst(),
                  QStringLiteral("GET"), QStringLiteral("/api/v1/health"), {});

    delete listener;
    controller.shutdown();
    billing.shutdown();
    client.cancelAll();
}

void FrontendIntegrationTest::billingPackagesOrdersProvisioningBalance()
{
    LoopbackApi api;
    QVERIFY(startLoopback(api));
    ApiClient client(QStringLiteral("secondary"));
    QVERIFY(configureClient(client, api));
    client.setBearerToken(QStringLiteral("user-jwt"));
    BillingModel model(&client);

    QJsonObject packages{
        {QStringLiteral("currency"), QStringLiteral("USD")},
        {QStringLiteral("providers"), QJsonArray{QStringLiteral("paystack")}},
        {QStringLiteral("packages"), QJsonArray{
            QJsonObject{{QStringLiteral("key"), QStringLiteral("starter")},
                        {QStringLiteral("name"), QStringLiteral("Starter")},
                        {QStringLiteral("credits"), 100.0},
                        {QStringLiteral("price_usd"), 10.0}}}}
    };
    QJsonObject balance{
        {QStringLiteral("credit_balance"), 50.0},
        {QStringLiteral("bonus_balance"), 10.0},
        {QStringLiteral("total"), 60.0},
        {QStringLiteral("credits"), 60.0},
        {QStringLiteral("plan"), QStringLiteral("free")}
    };
    QHash<QString, QJsonObject> orders;
    int createCount = 0;
    api.responder = [&](const RecordedApiRequest &request) {
        if (request.path == QStringLiteral("/api/v1/payments/packages"))
            return jsonResponse(200, QJsonDocument(packages).toJson(QJsonDocument::Compact));
        if (request.path == QStringLiteral("/api/v1/credits/balance"))
            return jsonResponse(200, QJsonDocument(balance).toJson(QJsonDocument::Compact));
        if (request.path == QStringLiteral("/api/v1/credits/ledger"))
            return jsonResponse(200, QByteArrayLiteral("[]"));
        if (request.path == QStringLiteral("/api/v1/payments/orders") && request.method == QStringLiteral("POST")) {
            ++createCount;
            const QString id = QStringLiteral("order-%1").arg(createCount);
            const QJsonObject order{
                {QStringLiteral("order_id"), id},
                {QStringLiteral("package_key"), QStringLiteral("starter")},
                {QStringLiteral("credits"), 100.0},
                {QStringLiteral("status"), QStringLiteral("pending")},
                {QStringLiteral("reference"), QStringLiteral("ref-%1").arg(id)},
                {QStringLiteral("provider_ref"), QStringLiteral("ref-%1").arg(id)}
            };
            orders.insert(id, order);
            return jsonResponse(201, QJsonDocument(order).toJson(QJsonDocument::Compact));
        }
        if (request.path == QStringLiteral("/api/v1/payments/orders/verify") && request.method == QStringLiteral("POST")) {
            const QString id = requestJson(request).value(QStringLiteral("order_id")).toString();
            QJsonObject order = orders.value(id);
            order.insert(QStringLiteral("status"), QStringLiteral("provisioned"));
            order.insert(QStringLiteral("provisioned"), true);
            balance.insert(QStringLiteral("credit_balance"), 150.0);
            balance.insert(QStringLiteral("total"), 160.0);
            balance.insert(QStringLiteral("credits"), 160.0);
            order.insert(QStringLiteral("balance"), balance);
            orders.insert(id, order);
            return jsonResponse(200, QJsonDocument(order).toJson(QJsonDocument::Compact));
        }
        if (request.path.startsWith(QStringLiteral("/api/v1/payments/orders/")) && request.method == QStringLiteral("GET")) {
            const QString id = request.path.mid(QStringLiteral("/api/v1/payments/orders/").size());
            QJsonObject order = orders.value(id);
            if (order.value(QStringLiteral("status")).toString() == QStringLiteral("provisioned"))
                order.insert(QStringLiteral("balance"), balance);
            return jsonResponse(200, QJsonDocument(order).toJson(QJsonDocument::Compact));
        }
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    model.refreshPackages();
    QTRY_VERIFY_WITH_TIMEOUT(model.packagesLoaded(), 5000);
    QVERIFY(model.packagesError().isEmpty());
    QCOMPARE(model.packages().size(), 1);
    model.refreshBalance();
    QTRY_VERIFY_WITH_TIMEOUT(model.balanceLoaded(), 5000);
    QCOMPARE(model.creditBalance(), 50.0);
    QCOMPARE(model.totalCredits(), 60.0);

    model.setSelectedProvider(QStringLiteral("paystack"));
    QVERIFY(model.createOrder());
    QTRY_COMPARE_WITH_TIMEOUT(model.orderStateName(), QStringLiteral("pending"), 5000);
    QVERIFY(model.paymentPending());
    const QString orderId = model.currentOrderId();
    QCOMPARE(orderId, QStringLiteral("order-1"));
    QVERIFY(model.fetchOrderStatus(orderId));
    QTRY_COMPARE_WITH_TIMEOUT(api.count(QStringLiteral("/api/v1/payments/orders/order-1")), 1, 5000);
    QTRY_VERIFY_WITH_TIMEOUT(!model.orderBusy(), 5000);
    QCOMPARE(model.orderStateName(), QStringLiteral("pending"));
    QVERIFY(model.verifyOrder(orderId));
    QTRY_COMPARE_WITH_TIMEOUT(model.orderStateName(), QStringLiteral("provisioned"), 5000);
    QTRY_COMPARE_WITH_TIMEOUT(model.totalCredits(), 160.0, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(api.count(QStringLiteral("/api/v1/credits/balance")), 2, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(api.count(QStringLiteral("/api/v1/credits/ledger")), 1, 5000);
    QTRY_VERIFY_WITH_TIMEOUT(!model.balanceLoading() && !model.ledgerLoading(), 5000);
    QCOMPARE(createCount, 1);

    verifyRequest(api.requestsFor(QStringLiteral("/api/v1/payments/packages")).constFirst(),
                  QStringLiteral("GET"), QStringLiteral("/api/v1/payments/packages"), {});
    const QList<RecordedApiRequest> balanceRequests = api.requestsFor(QStringLiteral("/api/v1/credits/balance"));
    QCOMPARE(balanceRequests.size(), 2);
    for (const RecordedApiRequest &request : balanceRequests) {
        verifyRequest(request, QStringLiteral("GET"), QStringLiteral("/api/v1/credits/balance"),
                      QByteArrayLiteral("Bearer user-jwt"));
    }
    verifyRequest(api.requestsFor(QStringLiteral("/api/v1/payments/orders")).constFirst(),
                  QStringLiteral("POST"), QStringLiteral("/api/v1/payments/orders"),
                  QByteArrayLiteral("Bearer user-jwt"),
                  QJsonObject{{QStringLiteral("package_key"), QStringLiteral("starter")},
                              {QStringLiteral("provider"), QStringLiteral("paystack")},
                              {QStringLiteral("device_id"), QStringLiteral("device-1")},
                              {QStringLiteral("currency"), QStringLiteral("USD")}});
    verifyRequest(api.requestsFor(QStringLiteral("/api/v1/payments/orders/order-1")).constFirst(),
                  QStringLiteral("GET"), QStringLiteral("/api/v1/payments/orders/order-1"),
                  QByteArrayLiteral("Bearer user-jwt"));
    verifyRequest(api.requestsFor(QStringLiteral("/api/v1/payments/orders/verify")).constFirst(),
                  QStringLiteral("POST"), QStringLiteral("/api/v1/payments/orders/verify"),
                  QByteArrayLiteral("Bearer user-jwt"),
                  QJsonObject{{QStringLiteral("order_id"), QStringLiteral("order-1")},
                              {QStringLiteral("reference"), QStringLiteral("ref-order-1")}});
    verifyRequest(api.requestsFor(QStringLiteral("/api/v1/credits/ledger")).constFirst(),
                  QStringLiteral("GET"), QStringLiteral("/api/v1/credits/ledger"),
                  QByteArrayLiteral("Bearer user-jwt"));
    QCOMPARE(api.requests().size(), 7);
    model.shutdown();
    model.shutdown();
    client.cancelAll();
    client.cancelAll();
}

void FrontendIntegrationTest::presetServerSyncAndLocalPersistence()
{
    const QString charactersPath = QStringLiteral("/api/v1/characters/mine");
    const QString characterPath = QStringLiteral("/api/v1/characters/mine/server-preset-1");
    LoopbackApi server;
    QVERIFY(startLoopback(server));
    QJsonObject character;
    server.responder = [&character, charactersPath, characterPath](const RecordedApiRequest &request) {
        if (request.path == charactersPath && request.method == QLatin1String("POST")) {
            character = requestJson(request);
            const bool shutdownProbe = character.value(QStringLiteral("name")).toString()
                == QLatin1String("Shutdown Preset");
            character.insert(QStringLiteral("id"), shutdownProbe ? QStringLiteral("server-preset-shutdown")
                                                                  : QStringLiteral("server-preset-1"));
            // ApiClient requires the object-field envelope used by the service.
            // Do not duplicate root fields: PresetSyncController must consume
            // the same response shape as every other character client.
            const QJsonObject payload{{QStringLiteral("character"), character}};
            LoopbackResponse response = jsonResponse(201, QJsonDocument(payload).toJson(QJsonDocument::Compact));
            if (shutdownProbe)
                response.delayMs = 100;
            return response;
        }
        if (request.path == characterPath && request.method == QLatin1String("PUT")) {
            character.insert(QStringLiteral("prompt"), requestJson(request).value(QStringLiteral("prompt")));
            const QJsonObject payload{{QStringLiteral("character"), character}};
            return jsonResponse(200, QJsonDocument(payload).toJson(QJsonDocument::Compact));
        }
        if (request.path == characterPath && request.method == QLatin1String("DELETE"))
            return jsonResponse(204, QByteArray());
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    ApiClient api(QStringLiteral("secondary"));
    QVERIFY(configureClient(api, server));
    api.setBearerToken(QStringLiteral("user-jwt"));
    PresetModel model;
    const QString localId = model.createPreset({
        {QStringLiteral("name"), QStringLiteral("Frontend Preset")},
        {QStringLiteral("prompt"), QStringLiteral("Frontend prompt")}
    });
    QVERIFY(!localId.isEmpty());
    PresetSyncController sync(&api, &model);
    sync.setRetryPolicy(0, 0);
    QSignalSpy syncSpy(&sync, &PresetSyncController::syncFinished);

    QVERIFY(model.requestServerSync(localId));
    QVERIFY(sync.isPending(localId));
    QVERIFY(sync.operationIdFor(localId) > 0);
    QTRY_COMPARE_WITH_TIMEOUT(syncSpy.count(), 1, 5000);
    QVERIFY(syncSpy.constFirst().at(1).toBool());
    QVERIFY(!sync.isPending(localId));
    QCOMPARE(model.presetById(localId).value(QStringLiteral("serverId")).toString(),
             QStringLiteral("server-preset-1"));
    verifyRequest(server.requestsFor(charactersPath).constFirst(), QStringLiteral("POST"), charactersPath,
                  QByteArrayLiteral("Bearer user-jwt"),
                  QJsonObject{{QStringLiteral("name"), QStringLiteral("Frontend Preset")},
                              {QStringLiteral("prompt"), QStringLiteral("Frontend prompt")}});

    QVERIFY(model.updatePreset(localId, {{QStringLiteral("prompt"), QStringLiteral(" Updated prompt ")}}));
    QVERIFY(model.requestServerSync(localId));
    QVERIFY(sync.operationIdFor(localId) > 0);
    QTRY_COMPARE_WITH_TIMEOUT(syncSpy.count(), 2, 5000);
    QVERIFY(syncSpy.at(1).at(1).toBool());
    QVERIFY(!sync.isPending(localId));
    verifyRequest(server.requestsFor(characterPath).constFirst(), QStringLiteral("PUT"), characterPath,
                  QByteArrayLiteral("Bearer user-jwt"),
                  QJsonObject{{QStringLiteral("prompt"), QStringLiteral("Updated prompt")}});

    QVERIFY(model.persist());
    QVERIFY(!model.storagePath().isEmpty());
    PresetModel reloaded;
    QVERIFY(reloaded.load());
    QVERIFY(reloaded.containsPreset(localId));
    QCOMPARE(reloaded.presetById(localId).value(QStringLiteral("prompt")).toString(), QStringLiteral("Updated prompt"));
    QCOMPARE(reloaded.presetById(localId).value(QStringLiteral("serverId")).toString(),
             QStringLiteral("server-preset-1"));

    QVERIFY(model.requestServerDelete(localId));
    QVERIFY(sync.operationIdFor(localId) > 0);
    QTRY_COMPARE_WITH_TIMEOUT(syncSpy.count(), 3, 5000);
    QVERIFY(syncSpy.at(2).at(1).toBool());
    QVERIFY(!sync.isPending(localId));
    QVERIFY(model.presetById(localId).value(QStringLiteral("serverId")).toString().isEmpty());
    const QList<RecordedApiRequest> characterRequests = server.requestsFor(characterPath);
    QCOMPARE(characterRequests.size(), 2);
    verifyRequest(characterRequests.at(1), QStringLiteral("DELETE"), characterPath,
                  QByteArrayLiteral("Bearer user-jwt"));

    const QString shutdownId = model.createPreset({
        {QStringLiteral("name"), QStringLiteral("Shutdown Preset")},
        {QStringLiteral("prompt"), QStringLiteral("Delayed response must not link")}
    });
    QVERIFY(!shutdownId.isEmpty());
    QVERIFY(model.requestServerSync(shutdownId));
    QTRY_COMPARE_WITH_TIMEOUT(server.count(charactersPath), 2, 5000);
    sync.shutdown();
    sync.shutdown();
    QVERIFY(!sync.isPending(shutdownId));
    QTest::qWait(150);
    QCOMPARE(syncSpy.count(), 3);
    QVERIFY(model.presetById(shutdownId).value(QStringLiteral("serverId")).toString().isEmpty());
    QCOMPARE(server.requests().size(), 4);
    api.cancelAll();
    api.cancelAll();
}

void FrontendIntegrationTest::ledgerDownloadAndUsageAggregation()
{
    const QString ledgerPath = QStringLiteral("/api/v1/credits/ledger");
    const QString downloadsPath = QStringLiteral("/api/v1/downloads/list");
    const QByteArray ledgerJson = QByteArrayLiteral(
        "[{\"_id\":\"entry-purchase\",\"delta\":25,\"balance_after\":100,\"kind\":\"purchase\","
        "\"ref_id\":\"order-1\",\"created_at\":\"2026-01-01T00:00:00Z\"},"
        "{\"_id\":\"entry-generation\",\"delta\":-5,\"balance_after\":95,\"kind\":\"generation\","
        "\"ref_id\":\"session-1\",\"created_at\":\"2026-01-01T01:00:00Z\"}]");
    LoopbackApi server;
    QVERIFY(startLoopback(server));
    server.responder = [&](const RecordedApiRequest &request) {
        if (request.path == ledgerPath)
            return jsonResponse(200, ledgerJson);
        if (request.path == downloadsPath) {
            return jsonResponse(200, QByteArrayLiteral(
                "{\"downloads\":[{\"id\":\"linux\",\"version\":\"1.0.0\","
                "\"url\":\"https://downloads.example.test/omegamorph-linux.tar.gz\"}]}"));
        }
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    ApiClient api(QStringLiteral("secondary"));
    QVERIFY(configureClient(api, server));
    api.setBearerToken(QStringLiteral("user-jwt"));
    QList<ApiResult> results;
    connect(&api, &ApiClient::requestFinished, this,
            [&results](quint64, const ApiResult &result) { results.append(result); });
    const quint64 ledgerOperation = api.fetchCreditLedger();
    const quint64 downloadsOperation = api.fetchDownloads();
    QVERIFY(ledgerOperation > 0);
    QVERIFY(downloadsOperation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(results.size(), 2, 5000);
    const auto ledgerResult = completedResult(results, ledgerOperation);
    const auto downloadsResult = completedResult(results, downloadsOperation);
    QVERIFY(ledgerResult.has_value());
    QVERIFY(downloadsResult.has_value());
    QVERIFY(ledgerResult->ok);
    QVERIFY(downloadsResult->ok);
    QCOMPARE(ledgerResult->payloadShape, ApiResult::PayloadShape::Array);
    QCOMPARE(ledgerResult->items.size(), 2);
    QCOMPARE(downloadsResult->items.size(), 1);
    QCOMPARE(downloadsResult->items.constFirst().toMap().value(QStringLiteral("id")).toString(),
             QStringLiteral("linux"));
    verifyRequest(server.requestsFor(ledgerPath).constFirst(), QStringLiteral("GET"), ledgerPath,
                  QByteArrayLiteral("Bearer user-jwt"));
    verifyRequest(server.requestsFor(downloadsPath).constFirst(), QStringLiteral("GET"), downloadsPath,
                  QByteArrayLiteral("Bearer user-jwt"));
    QCOMPARE(server.requests().size(), 2);

    const QList<UsageLedgerEntry> entries = UsageModel::parseLedger(ledgerResult->items);
    QCOMPARE(entries.size(), 2);
    const UsageAggregate aggregate = UsageModel::aggregate(entries);
    QCOMPARE(aggregate.totalPurchases, 25.0);
    QCOMPARE(aggregate.totalSpend, 5.0);
    QCOMPARE(aggregate.purchaseEntryCount, 1);
    QCOMPARE(aggregate.spendEntryCount, 1);
    QVERIFY(!aggregate.chartData.isEmpty());

    UsageModel model;
    QSignalSpy ledgerSpy(&model, &UsageModel::ledgerChanged);
    QSignalSpy usageSpy(&model, &UsageModel::usageChanged);
    model.setLedger(ledgerResult->items);
    QCOMPARE(model.ledgerCount(), 2);
    QCOMPARE(model.totalPurchases(), 25.0);
    QCOMPARE(model.totalSpend(), 5.0);
    QCOMPARE(model.netCredits(), 20.0);
    QCOMPARE(model.purchaseEntryCount(), 1);
    QCOMPARE(model.spendEntryCount(), 1);
    QCOMPARE(ledgerSpy.count(), 1);
    QCOMPARE(usageSpy.count(), 1);
    QVERIFY(!model.chartData().isEmpty());
    model.setGroupBy(QStringLiteral("month"));
    QCOMPARE(model.chartData().size(), 1);
    model.clear();
    QCOMPARE(model.ledgerCount(), 0);
    api.cancelAll();
    api.cancelAll();
}

void FrontendIntegrationTest::supportProfileExportDeleteAndReset()
{
    const QString supportPath = QStringLiteral("/api/v1/support/tickets");
    const QString profilePath = QStringLiteral("/api/v1/auth/me");
    const QString exportPath = QStringLiteral("/api/v1/auth/export");
    const QString deletePath = QStringLiteral("/api/v1/auth/delete_account");
    LoopbackApi server;
    QVERIFY(startLoopback(server));
    int ticketCalls = 0;
    server.responder = [&](const RecordedApiRequest &request) {
        if (request.path == supportPath) {
            ++ticketCalls;
            LoopbackResponse response = jsonResponse(201, QJsonDocument(QJsonObject{
                {QStringLiteral("ticket_id"), QStringLiteral("ticket-%1").arg(ticketCalls)},
                {QStringLiteral("status"), QStringLiteral("open")}
            }).toJson(QJsonDocument::Compact));
            if (ticketCalls == 2)
                response.delayMs = 100;
            return response;
        }
        if (request.path == profilePath) {
            return jsonResponse(200, QByteArrayLiteral(
                "{\"id\":\"user-1\",\"email\":\"user@example.com\",\"display_name\":\"Loopback User\"}"));
        }
        if (request.path == exportPath)
            return jsonResponse(200, QByteArrayLiteral("{\"content\":\"{\\\"user\\\":true}\"}"));
        if (request.path == deletePath)
            return jsonResponse(200, QByteArrayLiteral("{\"deleted\":true}"));
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    ApiClient api(QStringLiteral("secondary"));
    QVERIFY(configureClient(api, server));
    api.setBearerToken(QStringLiteral("user-jwt"));
    AccountServices services(&api);

    QSignalSpy ticketSpy(&services, &AccountServices::supportTicketCreated);
    const quint64 ticketOperation = services.createSupportTicket(QStringLiteral(" Subject "),
                                                                 QStringLiteral(" Detailed message "));
    QVERIFY(ticketOperation > 0);
    QVERIFY(services.isBusy());
    QTRY_COMPARE_WITH_TIMEOUT(ticketSpy.count(), 1, 5000);
    QCOMPARE(services.lastTicket().value(QStringLiteral("ticket_id")).toString(), QStringLiteral("ticket-1"));
    QVERIFY(!services.isBusy());

    const quint64 profileOperation = services.refreshProfile();
    QVERIFY(profileOperation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(services.profile().value(QStringLiteral("email")).toString(),
                              QStringLiteral("user@example.com"), 5000);
    QVERIFY(!services.isBusy());

    QSignalSpy exportSpy(&services, &AccountServices::exportCompleted);
    const quint64 exportOperation = services.exportAccount();
    QVERIFY(exportOperation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(exportSpy.count(), 1, 5000);
    QVERIFY(services.exportReady());
    QCOMPARE(services.exportContent(), QStringLiteral("{\"user\":true}"));

    const quint64 deleteOperation = services.deleteAccount();
    QVERIFY(deleteOperation > 0);
    QTRY_VERIFY_WITH_TIMEOUT(services.accountDeleted(), 5000);
    QVERIFY(!services.isBusy());

    services.reset();
    QVERIFY(!services.accountDeleted());
    QVERIFY(!services.exportReady());
    QVERIFY(services.exportContent().isEmpty());
    QVERIFY(services.lastTicket().isEmpty());
    QCOMPARE(services.profile().value(QStringLiteral("email")).toString(), QStringLiteral("user@example.com"));

    const quint64 cancelledOperation = services.createSupportTicket(QStringLiteral(" Subject "),
                                                                    QStringLiteral(" Detailed message "));
    QVERIFY(cancelledOperation > 0);
    QVERIFY(services.isBusy());
    QTRY_COMPARE_WITH_TIMEOUT(server.count(supportPath), 2, 5000);
    services.cancelCurrent();
    QVERIFY(!services.isBusy());
    services.reset();
    services.reset();
    QTest::qWait(150);
    QVERIFY(services.lastTicket().isEmpty());
    QVERIFY(!services.accountDeleted());
    QVERIFY(!services.exportReady());
    QCOMPARE(exportSpy.count(), 1);

    const QList<RecordedApiRequest> supportRequests = server.requestsFor(supportPath);
    QCOMPARE(supportRequests.size(), 2);
    const QJsonObject supportBody{{QStringLiteral("subject"), QStringLiteral("Subject")},
                                  {QStringLiteral("message"), QStringLiteral("Detailed message")}};
    for (const RecordedApiRequest &request : supportRequests) {
        verifyRequest(request, QStringLiteral("POST"), supportPath,
                      QByteArrayLiteral("Bearer user-jwt"), supportBody);
    }
    verifyRequest(server.requestsFor(profilePath).constFirst(), QStringLiteral("GET"), profilePath,
                  QByteArrayLiteral("Bearer user-jwt"));
    verifyRequest(server.requestsFor(exportPath).constFirst(), QStringLiteral("POST"), exportPath,
                  QByteArrayLiteral("Bearer user-jwt"));
    verifyRequest(server.requestsFor(deletePath).constFirst(), QStringLiteral("POST"), deletePath,
                  QByteArrayLiteral("Bearer user-jwt"));
    QCOMPARE(server.requests().size(), 5);
    api.cancelAll();
    api.cancelAll();
}

void FrontendIntegrationTest::malformedDelayedCancellationAndIdempotentShutdown()
{
    struct InvalidCase {
        QByteArray body;
        QByteArray contentType;
        QByteArray expectedCode;
        bool arrayRoute;
    };
    const QList<InvalidCase> invalidCases{
        {QByteArrayLiteral("not valid json"), QByteArrayLiteral("application/json"),
         QByteArrayLiteral("malformed_response"), true},
        {QByteArrayLiteral("{}"), QByteArrayLiteral("application/json"),
         QByteArrayLiteral("unexpected_response_shape"), true},
        {QByteArrayLiteral("[]"), QByteArrayLiteral("application/json"),
         QByteArrayLiteral("unexpected_response_shape"), false},
        {QByteArrayLiteral("{}"), QByteArrayLiteral("text/plain"),
         QByteArrayLiteral("invalid_content_type"), false},
    };
    for (const InvalidCase &invalid : invalidCases) {
        LoopbackApi api;
        QVERIFY(startLoopback(api));
        ApiClient client(QStringLiteral("secondary"));
        QVERIFY(configureClient(client, api));
        QList<ApiResult> results;
        connect(&client, &ApiClient::requestFinished, this,
                [&results](quint64, const ApiResult &result) { results.append(result); });
        api.responder = [&invalid](const RecordedApiRequest &) {
            LoopbackResponse response = jsonResponse(200, invalid.body);
            response.contentType = invalid.contentType;
            return response;
        };
        const quint64 operation = invalid.arrayRoute ? client.fetchCatalog() : client.fetchBootstrap();
        QVERIFY(operation > 0);
        QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
        QVERIFY(!results.constLast().ok);
        QCOMPARE(results.constLast().operationId, operation);
        QCOMPARE(results.constLast().failure, ApiResult::Failure::InvalidResponse);
        QCOMPARE(results.constLast().code, QString::fromLatin1(invalid.expectedCode));
        QVERIFY(results.constLast().data.isEmpty());
        QVERIFY(results.constLast().items.isEmpty());
        const QString path = invalid.arrayRoute ? QStringLiteral("/api/v1/catalog")
                                                : QStringLiteral("/api/v1/bootstrap");
        verifyRequest(api.requestsFor(path).constFirst(), QStringLiteral("GET"), path, {});
        QCOMPARE(api.requests().size(), 1);
        client.cancelAll();
        client.cancelAll();
    }
    {
        LoopbackApi api;
        QVERIFY(startLoopback(api));
        ApiClient client(QStringLiteral("secondary"));
        QVERIFY(configureClient(client, api));
        QList<ApiResult> results;
        connect(&client, &ApiClient::requestFinished, this,
                [&results](quint64, const ApiResult &result) { results.append(result); });
        api.responder = [](const RecordedApiRequest &) {
            LoopbackResponse response = jsonResponse(200, QByteArrayLiteral("[{\"id\":\"entry-1\"}]"));
            response.delayMs = 75;
            return response;
        };
        const quint64 operation = client.fetchCatalog();
        QVERIFY(operation > 0);
        QTRY_COMPARE_WITH_TIMEOUT(api.count(QStringLiteral("/api/v1/catalog")), 1, 5000);
        client.cancelOperation(operation);
        client.cancelOperation(operation);
        QTRY_COMPARE_WITH_TIMEOUT(results.size(), 1, 5000);
        QVERIFY(results.constLast().cancelled);
        QCOMPARE(results.constLast().failure, ApiResult::Failure::Cancelled);
        client.cancelAll();
        client.cancelAll();
        QTest::qWait(125);
        QCOMPARE(results.size(), 1);
        verifyRequest(api.requestsFor(QStringLiteral("/api/v1/catalog")).constFirst(),
                      QStringLiteral("GET"), QStringLiteral("/api/v1/catalog"), {});
    }
    {
        LoopbackApi api;
        QVERIFY(startLoopback(api));
        const QString secret = QStringLiteral("SHUTDOWN-LICENSE-KEY");
        api.responder = [&secret](const RecordedApiRequest &request) {
            QByteArray body;
            if (request.path == QLatin1String("/api/v1/keys/validate")) {
                const QJsonObject payload{
                    {QStringLiteral("valid"), true}, {QStringLiteral("found"), true},
                    {QStringLiteral("active"), true}, {QStringLiteral("expired"), false},
                    {QStringLiteral("reason"), QString()}, {QStringLiteral("plan"), QStringLiteral("pro")},
                    {QStringLiteral("product"), QStringLiteral("secondary")},
                    {QStringLiteral("activated_at"), QStringLiteral("2026-01-01T00:00:00Z")},
                    {QStringLiteral("expires_at"), QStringLiteral("2030-01-01T00:00:00Z")},
                    {QStringLiteral("device_id"), QStringLiteral("device-1")},
                    {QStringLiteral("access_key"), secret},
                    {QStringLiteral("credits"), QJsonObject{{QStringLiteral("total"), 100.0}}}
                };
                body = QJsonDocument(payload).toJson(QJsonDocument::Compact);
            } else if (request.path == QLatin1String("/api/v1/credits/balance")) {
                body = QByteArrayLiteral("{\"credit_balance\":100,\"total\":100}");
            } else if (request.path == QLatin1String("/api/v1/support/tickets")) {
                body = QByteArrayLiteral("{\"ticket_id\":\"late-ticket\"}");
            } else {
                body = QByteArrayLiteral("{}");
            }
            LoopbackResponse response = jsonResponse(200, body);
            response.delayMs = 100;
            return response;
        };
        ApiClient client(QStringLiteral("secondary"));
        QVERIFY(configureClient(client, api));
        client.setBearerToken(QStringLiteral("user-jwt"));
        BillingModel billing(&client);
        LicenseController license(&client, &billing);
        AccountServices account(&client);
        QList<ApiResult> results;
        connect(&client, &ApiClient::requestFinished, this,
                [&results](quint64, const ApiResult &result) { results.append(result); });
        QSignalSpy activationSpy(&license, &LicenseController::activationSucceeded);
        QVERIFY(billing.refreshBalance() > 0);
        QVERIFY(license.activate(secret) > 0);
        QVERIFY(account.createSupportTicket(QStringLiteral("Subject"), QStringLiteral("Message")) > 0);
        QTRY_COMPARE_WITH_TIMEOUT(api.requests().size(), 3, 5000);
        license.shutdown();
        license.shutdown();
        billing.shutdown();
        billing.shutdown();
        account.reset();
        account.reset();
        client.cancelAll();
        client.cancelAll();
        QVERIFY(!license.activating());
        QVERIFY(!billing.balanceLoading());
        QVERIFY(!account.isBusy());
        const int resultsAfterShutdown = results.size();
        QTest::qWait(175);
        QCOMPARE(results.size(), resultsAfterShutdown);
        QCOMPARE(activationSpy.count(), 0);
        QVERIFY(!license.activationCompleted());
        QVERIFY(!license.activationSecretAvailable());
        QCOMPARE(billing.totalCredits(), 0.0);
        QVERIFY(account.lastTicket().isEmpty());
        QCOMPARE(api.requests().size(), 3);
    }
}

QTEST_MAIN(FrontendIntegrationTest)
#include "frontend_integration.moc"
