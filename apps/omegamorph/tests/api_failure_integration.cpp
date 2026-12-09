#include "loopback_api.h"

#include "core/AppController.h"
#include "core/AuthSession.h"
#include "core/SecureStore.h"
#include "models/ModelRegistry.h"
#include "services/ApiClient.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkProxy>
#include <QScopeGuard>
#include <QSettings>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QUuid>
#include <QtTest/QtTest>

#include <algorithm>
#include <memory>

namespace {

constexpr int kWaitMs = 5000;
constexpr int kHealthTimeoutMs = 15000;
constexpr qint64 kMaximumResponseBytes = 4LL * 1024 * 1024;

const QString kRefreshStorageKey = QStringLiteral("auth.refresh.v1");
const QString kProfileSettingsKey = QStringLiteral("auth/publicProfile");
const QString kLoginPath = QStringLiteral("/api/v1/auth/login");
const QString kRefreshPath = QStringLiteral("/api/v1/auth/refresh");
const QString kMePath = QStringLiteral("/api/v1/auth/me");
const QString kPlansPath = QStringLiteral("/api/v1/settings/plans");
const QString kHealthPath = QStringLiteral("/api/v1/health");
const QString kCatalogPath = QStringLiteral("/api/v1/catalog");
const QString kBalancePath = QStringLiteral("/api/v1/credits/balance");
const QString kLedgerPath = QStringLiteral("/api/v1/credits/ledger");

// The shipped AuthSession rejects access tokens without an audience claim,
// mirroring the backend's aud requirement, so fixtures mint opaque test JWTs.
QString opaqueAccessToken(const QString &label, const QString &audience = QStringLiteral("secondary"))
{
    static quint64 serial = 0;
    ++serial;
    const QByteArray input = label.toUtf8() + QByteArray::number(serial)
        + QUuid::createUuid().toByteArray(QUuid::WithoutBraces);
    const QByteArray seed = QCryptographicHash::hash(input, QCryptographicHash::Sha256).toHex();
    const auto encode = [](const QJsonObject &object) {
        return QJsonDocument(object).toJson(QJsonDocument::Compact)
            .toBase64(QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals);
    };
    const QByteArray header = encode({{QStringLiteral("alg"), QStringLiteral("HS256")},
                                      {QStringLiteral("typ"), QStringLiteral("JWT")}});
    const QByteArray body = encode({{QStringLiteral("sub"), QString::fromLatin1(seed.left(24))},
                                    {QStringLiteral("email"), QStringLiteral("user@example.com")},
                                    {QStringLiteral("typ"), QStringLiteral("access")},
                                    {QStringLiteral("aud"), audience}});
    return QString::fromLatin1(header) + QLatin1Char('.') + QString::fromLatin1(body)
        + QLatin1Char('.') + QString::fromLatin1(seed.left(43));
}

const QString kAccess1 = opaqueAccessToken(QStringLiteral("access-one"));
const QString kAccess2 = opaqueAccessToken(QStringLiteral("access-two"));
const QString kAccess3 = opaqueAccessToken(QStringLiteral("access-three"));
const QString kAccess4 = opaqueAccessToken(QStringLiteral("access-four"));
const QString kRefresh1 = QStringLiteral("refresh-one");
const QString kRefresh2 = QStringLiteral("refresh-two");
const QString kRefresh3 = QStringLiteral("refresh-three");
const QString kRefresh4 = QStringLiteral("refresh-four");

LoopbackResponse jsonResponse(int status, const QByteArray &body)
{
    LoopbackResponse response;
    response.status = status;
    response.body = body;
    return response;
}

QJsonObject requestJson(const RecordedApiRequest &request)
{
    return QJsonDocument::fromJson(request.body).object();
}

QJsonObject testUser()
{
    return {
        {QStringLiteral("id"), QStringLiteral("user-1")},
        {QStringLiteral("email"), QStringLiteral("user@example.com")},
        {QStringLiteral("display_name"), QStringLiteral("Loopback User")},
        {QStringLiteral("credit_balance"), 12.0},
        {QStringLiteral("bonus_balance"), 0.0},
    };
}

QByteArray authPayload(const QString &accessToken, const QString &refreshToken)
{
    const QJsonObject payload {
        {QStringLiteral("access_token"), accessToken},
        {QStringLiteral("refresh_token"), refreshToken},
        {QStringLiteral("expires_in"), 900},
        {QStringLiteral("user"), testUser()},
    };
    return QJsonDocument(payload).toJson(QJsonDocument::Compact);
}

const ApiResult *findResult(const QList<ApiResult> &results, quint64 operationId)
{
    const auto it = std::find_if(results.cbegin(), results.cend(), [operationId](const ApiResult &result) {
        return result.operationId == operationId;
    });
    return it == results.cend() ? nullptr : &*it;
}

bool successfulResult(const QList<ApiResult> &results, quint64 operationId)
{
    const ApiResult *result = findResult(results, operationId);
    return result && result->ok;
}

const ApiResult *findOperationResult(const QList<ApiResult> &results, const QString &operation)
{
    const auto it = std::find_if(results.cbegin(), results.cend(), [&operation](const ApiResult &result) {
        return result.operation == operation;
    });
    return it == results.cend() ? nullptr : &*it;
}

bool validLoopbackOrigin(const LoopbackApi &server)
{
    if (server.port() == 0)
        return false;
    const QUrl origin(server.baseUrl());
    return origin.isValid() && origin.scheme() == QLatin1String("http")
        && origin.host() == QLatin1String("127.0.0.1") && origin.port() == server.port()
        && origin.path().isEmpty() && !origin.hasQuery() && !origin.hasFragment();
}

void clearCredentialStorage()
{
    SecureStore::remove(kRefreshStorageKey);
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.remove(kProfileSettingsKey);
    settings.sync();
}

struct ClientFixture
{
    ClientFixture()
    {
        QObject::connect(&client, &ApiClient::requestFinished, &client,
                         [this](quint64, const ApiResult &result) { results.append(result); });
    }

    ~ClientFixture()
    {
        client.cancelAll();
        client.failRefresh();
    }

    bool start(const QString &accessValue = QStringLiteral("expired-access-1"))
    {
        if (!server.start() || !validLoopbackOrigin(server) || !client.setBaseUrl(server.baseUrl()))
            return false;
        if (!client.setDeviceId(QStringLiteral("api-failure-device"))
            || !client.setAppVersion(QStringLiteral("1.0.0-test"))) {
            return false;
        }
        if (!accessValue.isEmpty())
            client.setBearerToken(accessValue);
        return true;
    }

    LoopbackApi server;
    QList<ApiResult> results;
    ApiClient client;
};

class ApiFailureIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void portZeroLoopbacksAreIndependent();
    void bootstrapProductIdentity_data();
    void bootstrapProductIdentity();
    void bootstrapRejectsInvalidProductIdentity_data();
    void bootstrapRejectsInvalidProductIdentity();
    void bootstrapAllowedModelsConstrainSessionStart();
    void invalidResponses_data();
    void invalidResponses();
    void exactMaximumSizedResponseIsAccepted();
    void streamedResponseOverContentLimitIsRejected();
    void truncatedResponseIsTransportFailure();
    void delayedTimeouts_data();
    void delayedTimeouts();
    void cancellationFencesLateResponseAndIsIdempotent();
    void newerGenerationFencesOlderResponse();
    void queuedOlderGenerationNeverDispatches();
    void httpFailures_data();
    void httpFailures();
    void repeatedUnauthorizedDoesNotLoop();
    void failedRefreshReleasesAllWaitersAndCleanupIsIdempotent();
    void cancellingOneRefreshWaiterPreservesTheOther();
    void refreshFailureLifecycle_data();
    void refreshFailureLifecycle();
    void refreshSingleFlightRotationAndShutdown();
};

void ApiFailureIntegrationTest::portZeroLoopbacksAreIndependent()
{
    ClientFixture first;
    ClientFixture second;
    QVERIFY(first.start());
    QVERIFY(second.start());
    QVERIFY(first.server.port() != second.server.port());
    QCOMPARE(QUrl(first.client.baseUrl()).port(), first.server.port());
    QCOMPARE(QUrl(second.client.baseUrl()).port(), second.server.port());

    first.server.responder = [](const RecordedApiRequest &) {
        return jsonResponse(200, QByteArrayLiteral("{\"origin\":\"first\"}"));
    };
    second.server.responder = [](const RecordedApiRequest &) {
        return jsonResponse(200, QByteArrayLiteral("{\"origin\":\"second\"}"));
    };
    const quint64 firstOperation = first.client.fetchHealth();
    const quint64 secondOperation = second.client.fetchHealth();
    QVERIFY(firstOperation != 0);
    QVERIFY(secondOperation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(first.results.size(), 1, kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(second.results.size(), 1, kWaitMs);

    const ApiResult *firstResult = findResult(first.results, firstOperation);
    const ApiResult *secondResult = findResult(second.results, secondOperation);
    QVERIFY(firstResult);
    QVERIFY(secondResult);
    QVERIFY(firstResult->ok);
    QVERIFY(secondResult->ok);
    QCOMPARE(firstResult->data.value(QStringLiteral("origin")).toString(), QStringLiteral("first"));
    QCOMPARE(secondResult->data.value(QStringLiteral("origin")).toString(), QStringLiteral("second"));
    QCOMPARE(first.server.count(kHealthPath), 1);
    QCOMPARE(second.server.count(kHealthPath), 1);
}

void ApiFailureIntegrationTest::bootstrapProductIdentity_data()
{
    QTest::addColumn<QString>("requestedProduct");
    QTest::addColumn<QString>("responseProduct");
    QTest::addColumn<bool>("expectedOk");
    QTest::newRow("canonical secondary") << QStringLiteral("secondary")
        << QStringLiteral("secondary") << true;
    QTest::newRow("secondary alias accepts renamed non-primary slot") << QStringLiteral("sec")
        << QStringLiteral("partner-production") << true;
    QTest::newRow("exact custom non-primary slot") << QStringLiteral("partner-production")
        << QStringLiteral("partner-production") << true;
    QTest::newRow("primary fallback rejected") << QStringLiteral("secondary")
        << QStringLiteral("livemorph") << false;
    QTest::newRow("primary alias fallback rejected") << QStringLiteral("sec")
        << QStringLiteral("lm") << false;
    QTest::newRow("custom slot cannot become secondary") << QStringLiteral("partner-production")
        << QStringLiteral("secondary") << false;
}

void ApiFailureIntegrationTest::bootstrapProductIdentity()
{
    QFETCH(QString, requestedProduct);
    QFETCH(QString, responseProduct);
    QFETCH(bool, expectedOk);

    ClientFixture fixture;
    QVERIFY(fixture.start());
    QVERIFY(fixture.client.setProductId(requestedProduct));
    fixture.server.responder = [&responseProduct](const RecordedApiRequest &) {
        const QJsonObject body{
            {QStringLiteral("ok"), true},
            {QStringLiteral("product"), responseProduct},
        };
        return jsonResponse(200, QJsonDocument(body).toJson(QJsonDocument::Compact));
    };

    const quint64 operation = fixture.client.fetchBootstrap();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kWaitMs);
    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(result->ok);
    QCOMPARE(result->httpStatus, 200);
    QCOMPARE(AppController::bootstrapTenantMatches(requestedProduct, result->data), expectedOk);
    const QList<RecordedApiRequest> requests = fixture.server.requestsFor(
        QStringLiteral("/api/v1/bootstrap"));
    QCOMPARE(requests.size(), 1);
    QCOMPARE(requests.constFirst().method, QStringLiteral("GET"));
    QCOMPARE(requests.constFirst().header(QByteArrayLiteral("x-frontend-id")), requestedProduct.toUtf8());
    QCOMPARE(requests.constFirst().header(QByteArrayLiteral("x-client-product")), requestedProduct.toUtf8());
    QCOMPARE(result->failure, ApiResult::Failure::None);
    QCOMPARE(result->data.value(QStringLiteral("product")).toString(), responseProduct);
}

void ApiFailureIntegrationTest::bootstrapRejectsInvalidProductIdentity_data()
{
    QTest::addColumn<QByteArray>("productMember");
    QTest::newRow("missing product") << QByteArray();
    QTest::newRow("null product") << QByteArrayLiteral("\"product\":null");
    QTest::newRow("numeric product") << QByteArrayLiteral("\"product\":42");
    QTest::newRow("array product") << QByteArrayLiteral("\"product\":[\"secondary\"]");
    QTest::newRow("object product") << QByteArrayLiteral("\"product\":{\"id\":\"secondary\"}");
    QTest::newRow("empty product") << QByteArrayLiteral("\"product\":\"\"");
    QTest::newRow("whitespace product") << QByteArrayLiteral("\"product\":\"   \"");
    QTest::newRow("invalid product identifier") << QByteArrayLiteral("\"product\":\"bad id\"");
}

void ApiFailureIntegrationTest::bootstrapRejectsInvalidProductIdentity()
{
    QFETCH(QByteArray, productMember);

    ClientFixture fixture;
    QVERIFY(fixture.start());
    fixture.server.responder = [productMember](const RecordedApiRequest &) {
        QByteArray body = QByteArrayLiteral("{\"ok\":true");
        if (!productMember.isEmpty())
            body += ',' + productMember;
        body += '}';
        return jsonResponse(200, body);
    };

    const quint64 operation = fixture.client.fetchBootstrap();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kWaitMs);
    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(result->ok);
    QCOMPARE(result->payloadShape, ApiResult::PayloadShape::Object);
    QVERIFY(!AppController::bootstrapTenantMatches(QStringLiteral("secondary"), result->data));
    QCOMPARE(fixture.server.requests().size(), 1);
    QCOMPARE(fixture.server.requests().constFirst().path, QStringLiteral("/api/v1/bootstrap"));
    QCOMPARE(fixture.server.count(kMePath), 0);
    QCOMPARE(fixture.server.count(kBalancePath), 0);
}

void ApiFailureIntegrationTest::bootstrapAllowedModelsConstrainSessionStart()
{
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    ClientFixture fixture;
    QVERIFY(fixture.start(kAccess1));
    fixture.server.responder = [&startPath](const RecordedApiRequest &request) {
        if (request.path == QLatin1String("/api/v1/bootstrap")) {
            const QJsonObject body{
                {QStringLiteral("ok"), true},
                {QStringLiteral("product"), QStringLiteral("secondary")},
                {QStringLiteral("decart"), QJsonObject{
                    {QStringLiteral("default_model"), QStringLiteral("lucy-2.1")},
                    {QStringLiteral("allowed_models"), QJsonArray{QStringLiteral("lucy-2.1")}},
                }},
            };
            return jsonResponse(200, QJsonDocument(body).toJson(QJsonDocument::Compact));
        }
        if (request.path == startPath) {
            const QString model = requestJson(request).value(QStringLiteral("model")).toString();
            if (model == QLatin1String("lucy-2.1")) {
                return jsonResponse(200, QByteArrayLiteral(
                    "{\"session_id\":\"allowed-intent\",\"api_key\":\"single-use\"}"));
            }
            return jsonResponse(400, QByteArrayLiteral("{\"error\":\"model_not_allowed\"}"));
        }
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    const quint64 bootstrap = fixture.client.fetchBootstrap();
    QVERIFY(bootstrap != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kWaitMs);
    const ApiResult *bootstrapResult = findResult(fixture.results, bootstrap);
    QVERIFY(bootstrapResult);
    QVERIFY(bootstrapResult->ok);
    QCOMPARE(ModelRegistry::allowedModelIds(bootstrapResult->data),
             QStringList{QStringLiteral("lucy-2.1")});
    QVERIFY(ModelRegistry::validateBootstrap(bootstrapResult->data).isValid());
    QCOMPARE(ModelRegistry::validateSelection(QStringLiteral("lucy-2.6"), ModelSurface::Realtime,
                                               bootstrapResult->data).error,
             ModelValidationError::ModelNotAllowed);

    AppController controller(nullptr);
    controller.applyAllowedModels(bootstrapResult->data);
    QCOMPARE(controller.allowedModelIds(), QStringList{QStringLiteral("lucy-2.1")});
    QVERIFY(!controller.isModelAllowed(QStringLiteral("lucy-2.6")));
    QVERIFY(controller.isModelAllowed(QStringLiteral("lucy-2.1")));
    controller.setCurrentRouteForced(QStringLiteral("lucy-2.6|realtime"));
    QCOMPARE(controller.currentVersion(), QStringLiteral("lucy-2.1"));

    const quint64 allowed = fixture.client.startStreamingSession(
        controller.currentVersion(), {}, QStringLiteral("standard"));
    QVERIFY(allowed != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 2, kWaitMs);
    const ApiResult *allowedResult = findResult(fixture.results, allowed);
    QVERIFY(allowedResult);
    QVERIFY(allowedResult->ok);
    QCOMPARE(allowedResult->data.value(QStringLiteral("session_id")).toString(),
             QStringLiteral("allowed-intent"));
    const QList<RecordedApiRequest> starts = fixture.server.requestsFor(startPath);
    QCOMPARE(starts.size(), 1);
    QCOMPARE(requestJson(starts.constFirst()).value(QStringLiteral("model")).toString(),
             QStringLiteral("lucy-2.1"));
    QCOMPARE(requestJson(starts.constFirst()).value(QStringLiteral("tier")).toString(),
             QStringLiteral("standard"));
    QCOMPARE(starts.constFirst().header(QByteArrayLiteral("authorization")),
             QByteArray("Bearer ") + kAccess1.toUtf8());
}

void ApiFailureIntegrationTest::invalidResponses_data()
{
    QTest::addColumn<QByteArray>("body");
    QTest::addColumn<QByteArray>("contentType");
    QTest::addColumn<qint64>("declaredLength");
    QTest::addColumn<QString>("expectedCode");

    const auto add = [](const char *name, const QByteArray &body, const QByteArray &contentType,
                        qint64 declaredLength, const char *expectedCode) {
        QTest::newRow(name) << body << contentType << declaredLength << QString::fromLatin1(expectedCode);
    };

    add("malformed JSON", QByteArrayLiteral("{]"), QByteArrayLiteral("application/json"), -1,
        "malformed_response");
    add("unexpected empty array root", QByteArrayLiteral("[]"), QByteArrayLiteral("application/json"), -1,
        "unexpected_response_shape");
    add("unexpected populated array root", QByteArrayLiteral("[{\"ok\":true}]"),
        QByteArrayLiteral("application/json"), -1, "unexpected_response_shape");
    add("scalar null rejected", QByteArrayLiteral("null"), QByteArrayLiteral("application/json"), -1,
        "malformed_response");
    add("scalar boolean rejected", QByteArrayLiteral("true"), QByteArrayLiteral("application/json"), -1,
        "malformed_response");
    add("scalar number rejected", QByteArrayLiteral("42"), QByteArrayLiteral("application/json"), -1,
        "malformed_response");
    add("scalar string rejected", QByteArrayLiteral("\"secondary\""),
        QByteArrayLiteral("application/json"), -1, "malformed_response");
    const QByteArray deep = QByteArray(65, '[') + QByteArrayLiteral("0") + QByteArray(65, ']');
    add("JSON depth above 64", deep, QByteArrayLiteral("application/json"), -1,
        "json_depth_exceeded");
    add("wrong content type", QByteArrayLiteral("{}"), QByteArrayLiteral("text/plain"), -1,
        "invalid_content_type");
    add("missing content type", QByteArrayLiteral("{}"), QByteArray(), -1,
        "invalid_content_type");
    add("declared content length above limit", QByteArray(), QByteArrayLiteral("application/json"),
        kMaximumResponseBytes + 1, "response_too_large");
}

void ApiFailureIntegrationTest::invalidResponses()
{
    QFETCH(QByteArray, body);
    QFETCH(QByteArray, contentType);
    QFETCH(qint64, declaredLength);
    QFETCH(QString, expectedCode);

    ClientFixture fixture;
    QVERIFY(fixture.start());
    fixture.server.responder = [&](const RecordedApiRequest &) {
        LoopbackResponse response = jsonResponse(200, body);
        response.contentType = contentType;
        if (declaredLength >= 0)
            response.declaredContentLength = declaredLength;
        return response;
    };

    const quint64 operation = fixture.client.fetchBootstrap();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kWaitMs);
    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(!result->ok);
    QCOMPARE(result->failure, ApiResult::Failure::InvalidResponse);
    QCOMPARE(result->code, expectedCode);
    QCOMPARE(result->httpStatus, 200);
    QCOMPARE(result->payloadShape, ApiResult::PayloadShape::Empty);
    QVERIFY(result->data.isEmpty());
    QVERIFY(result->items.isEmpty());
    QCOMPARE(fixture.server.count(QStringLiteral("/api/v1/bootstrap")), 1);
}

void ApiFailureIntegrationTest::exactMaximumSizedResponseIsAccepted()
{
    ClientFixture fixture;
    QVERIFY(fixture.start());
    const QByteArray prefix = QByteArrayLiteral("{\"padding\":\"");
    const QByteArray suffix = QByteArrayLiteral("\"}");
    const qsizetype paddingSize = static_cast<qsizetype>(
        kMaximumResponseBytes - prefix.size() - suffix.size());
    QVERIFY(paddingSize > 0);
    const QByteArray body = prefix + QByteArray(paddingSize, 'x') + suffix;
    QCOMPARE(static_cast<qint64>(body.size()), kMaximumResponseBytes);
    fixture.server.responder = [body](const RecordedApiRequest &) {
        return jsonResponse(200, body);
    };

    const quint64 operation = fixture.client.fetchBootstrap();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kWaitMs);
    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(result->ok);
    QCOMPARE(result->failure, ApiResult::Failure::None);
    QCOMPARE(result->httpStatus, 200);
    QCOMPARE(result->networkError, 0);
    QCOMPARE(result->payloadShape, ApiResult::PayloadShape::Object);
    QCOMPARE(result->data.value(QStringLiteral("padding")).toString().size(), paddingSize);
    QVERIFY(result->items.isEmpty());
    QCOMPARE(fixture.server.count(QStringLiteral("/api/v1/bootstrap")), 1);
}

void ApiFailureIntegrationTest::streamedResponseOverContentLimitIsRejected()
{
    ClientFixture fixture;
    QVERIFY(fixture.start());
    fixture.server.responder = [](const RecordedApiRequest &) {
        LoopbackResponse response = jsonResponse(200, QByteArray(kMaximumResponseBytes + 1, 'x'));
        response.omitContentLength = true;
        return response;
    };

    const quint64 operation = fixture.client.fetchBootstrap();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kWaitMs);
    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(!result->ok);
    QCOMPARE(result->failure, ApiResult::Failure::InvalidResponse);
    QCOMPARE(result->code, QStringLiteral("response_too_large"));
    QCOMPARE(result->httpStatus, 200);
    QCOMPARE(result->payloadShape, ApiResult::PayloadShape::Empty);
    QVERIFY(result->data.isEmpty());
    QVERIFY(result->items.isEmpty());
    QCOMPARE(fixture.server.count(QStringLiteral("/api/v1/bootstrap")), 1);
}

void ApiFailureIntegrationTest::truncatedResponseIsTransportFailure()
{
    ClientFixture fixture;
    QVERIFY(fixture.start());
    fixture.server.responder = [](const RecordedApiRequest &) {
        LoopbackResponse response = jsonResponse(200, QByteArrayLiteral("{"));
        response.declaredContentLength = 2;
        return response;
    };

    const quint64 operation = fixture.client.fetchBootstrap();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kWaitMs);
    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(!result->ok);
    QVERIFY(!result->cancelled);
    QCOMPARE(result->failure, ApiResult::Failure::Transport);
    QCOMPARE(result->code, QStringLiteral("transport_error"));
    QCOMPARE(result->httpStatus, 200);
    QVERIFY(result->networkError != 0);
    QCOMPARE(result->payloadShape, ApiResult::PayloadShape::Empty);
    QCOMPARE(fixture.server.count(QStringLiteral("/api/v1/bootstrap")), 1);
}

void ApiFailureIntegrationTest::delayedTimeouts_data()
{
    QTest::addColumn<bool>("headersAlreadyReceived");
    QTest::addColumn<int>("expectedHttpStatus");
    QTest::newRow("delayed response headers") << false << 0;
    QTest::newRow("delayed body after headers") << true << 200;
}

void ApiFailureIntegrationTest::delayedTimeouts()
{
    QFETCH(bool, headersAlreadyReceived);
    QFETCH(int, expectedHttpStatus);

    ClientFixture fixture;
    QVERIFY(fixture.start());
    fixture.server.responder = [headersAlreadyReceived](const RecordedApiRequest &) {
        LoopbackResponse response = jsonResponse(200, QByteArrayLiteral("{}"));
        if (headersAlreadyReceived) {
            response.body = QByteArrayLiteral("{");
            response.declaredContentLength = 2;
            response.keepOpen = true;
        } else {
            response.delayMs = kHealthTimeoutMs + 100;
        }
        return response;
    };

    const quint64 operation = fixture.client.fetchHealth();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.server.count(kHealthPath), 1, kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kHealthTimeoutMs + 4000);
    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(!result->ok);
    QCOMPARE(result->failure, ApiResult::Failure::Timeout);
    QCOMPARE(result->code, QStringLiteral("timeout"));
    QCOMPARE(result->httpStatus, expectedHttpStatus);

    fixture.client.cancelOperation(operation);
    fixture.client.cancelAll();
    fixture.client.cancelAll();
    QCOMPARE(fixture.results.size(), 1);
}

void ApiFailureIntegrationTest::cancellationFencesLateResponseAndIsIdempotent()
{
    ClientFixture fixture;
    QVERIFY(fixture.start());
    fixture.server.responder = [](const RecordedApiRequest &) {
        LoopbackResponse response = jsonResponse(200, QByteArrayLiteral("[{\"id\":\"late\"}]"));
        response.delayMs = 200;
        return response;
    };

    const quint64 operation = fixture.client.fetchCatalog();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.server.count(kCatalogPath), 1, kWaitMs);
    fixture.client.cancelOperation(operation);
    fixture.client.cancelOperation(operation);
    fixture.client.cancelOperation(operation + 1000);
    fixture.client.cancelAll();
    fixture.client.cancelAll();

    QCOMPARE(fixture.results.size(), 1);
    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(result->cancelled);
    QVERIFY(!result->ok);
    QCOMPARE(result->failure, ApiResult::Failure::Cancelled);
    QCOMPARE(result->code, QStringLiteral("cancelled"));

    QTest::qWait(300);
    QCOMPARE(fixture.results.size(), 1);
    QCOMPARE(fixture.server.count(kCatalogPath), 1);
}

void ApiFailureIntegrationTest::newerGenerationFencesOlderResponse()
{
    ClientFixture fixture;
    QVERIFY(fixture.start());
    int calls = 0;
    fixture.server.responder = [&calls](const RecordedApiRequest &) {
        ++calls;
        LoopbackResponse response = jsonResponse(
            200, calls == 1 ? QByteArrayLiteral("{\"credit_balance\":1}")
                            : QByteArrayLiteral("{\"credit_balance\":2}"));
        if (calls == 1)
            response.delayMs = 200;
        return response;
    };

    const quint64 older = fixture.client.fetchCreditsBalance();
    QVERIFY(older != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.server.count(kBalancePath), 1, kWaitMs);
    const quint64 newer = fixture.client.fetchCreditsBalance();
    QVERIFY(newer != 0);
    QVERIFY(newer != older);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 2, kWaitMs);

    const ApiResult *stale = findResult(fixture.results, older);
    const ApiResult *current = findResult(fixture.results, newer);
    QVERIFY(stale);
    QVERIFY(current);
    QVERIFY(stale->stale);
    QVERIFY(!stale->ok);
    QCOMPARE(stale->failure, ApiResult::Failure::Stale);
    QCOMPARE(stale->code, QStringLiteral("stale_response"));
    QVERIFY(current->ok);
    QCOMPARE(current->data.value(QStringLiteral("credit_balance")).toInt(), 2);
    QVERIFY(current->generation > stale->generation);
    QCOMPARE(fixture.client.currentGeneration(QStringLiteral("credits.balance")), current->generation);
    QCOMPARE(fixture.server.count(kBalancePath), 2);

    QTest::qWait(300);
    QCOMPARE(fixture.results.size(), 2);
}

void ApiFailureIntegrationTest::queuedOlderGenerationNeverDispatches()
{
    ClientFixture fixture;
    QVERIFY(fixture.start());
    fixture.server.responder = [](const RecordedApiRequest &) {
        return jsonResponse(200, QByteArrayLiteral("{\"credit_balance\":2}"));
    };

    const quint64 older = fixture.client.fetchCreditsBalance();
    const quint64 newer = fixture.client.fetchCreditsBalance();
    QVERIFY(older != 0);
    QVERIFY(newer != 0);
    QVERIFY(newer != older);
    QCOMPARE(fixture.results.size(), 1);
    const ApiResult *stale = findResult(fixture.results, older);
    QVERIFY(stale);
    QVERIFY(stale->stale);
    QCOMPARE(stale->failure, ApiResult::Failure::Stale);
    QCOMPARE(stale->code, QStringLiteral("stale_response"));
    const quint64 staleGeneration = stale->generation;
    QCOMPARE(fixture.server.count(kBalancePath), 0);

    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 2, kWaitMs);
    const ApiResult *current = findResult(fixture.results, newer);
    QVERIFY(current);
    QVERIFY(current->ok);
    QCOMPARE(current->data.value(QStringLiteral("credit_balance")).toInt(), 2);
    QVERIFY(current->generation > staleGeneration);
    QCOMPARE(fixture.client.currentGeneration(QStringLiteral("credits.balance")), current->generation);
    QCOMPARE(fixture.server.count(kBalancePath), 1);
    QTest::qWait(75);
    QCOMPARE(fixture.results.size(), 2);
    QCOMPARE(fixture.server.count(kBalancePath), 1);
}

void ApiFailureIntegrationTest::httpFailures_data()
{
    QTest::addColumn<int>("status");
    QTest::addColumn<QString>("serverCode");
    QTest::addColumn<QString>("expectedCode");
    QTest::addColumn<QString>("expectedMessage");
    QTest::addColumn<QByteArray>("retryAfter");
    QTest::addColumn<int>("expectedRetryAfter");

    const auto add = [](const char *name, int status, const char *serverCode,
                        const char *expectedCode, const QString &expectedMessage,
                        const QByteArray &retryAfter = {}, int expectedRetryAfter = 0) {
        QTest::newRow(name) << status << QString::fromLatin1(serverCode)
                            << QString::fromLatin1(expectedCode) << expectedMessage << retryAfter
                            << expectedRetryAfter;
    };

    add("401", 401, "unauthorized", "unauthorized", QStringLiteral("Authentication failed"));
    add("402", 402, "insufficient_credits", "insufficient_credits", QStringLiteral("Insufficient credits"));
    add("403", 403, "forbidden", "forbidden", QStringLiteral("This action is not allowed"));
    add("409", 409, "conflict", "conflict", QString::fromUtf8("Conflict — please try again"));
    add("429 delta seconds", 429, "rate_limited", "rate_limited",
        QString::fromUtf8("Too many attempts — please wait"), QByteArrayLiteral(" 12 "), 12);
    add("429 clamped", 429, "rate_limited", "rate_limited",
        QString::fromUtf8("Too many attempts — please wait"), QByteArrayLiteral("999999999999999999999"),
        86400);
    add("429 invalid", 429, "rate_limited", "rate_limited",
        QString::fromUtf8("Too many attempts — please wait"), QByteArrayLiteral("soon"), 0);
    add("500", 500, "internal", "internal", QString::fromUtf8("Server error — please try again later"));
    add("503", 503, "service_unavailable", "service_unavailable", QString::fromUtf8("Server error — please try again later"));
}

void ApiFailureIntegrationTest::httpFailures()
{
    QFETCH(int, status);
    QFETCH(QString, serverCode);
    QFETCH(QString, expectedCode);
    QFETCH(QString, expectedMessage);
    QFETCH(QByteArray, retryAfter);
    QFETCH(int, expectedRetryAfter);

    ClientFixture fixture;
    QVERIFY(fixture.start());
    fixture.server.responder = [&](const RecordedApiRequest &) {
        const QJsonObject error {
            {QStringLiteral("error"), serverCode},
            {QStringLiteral("message"), QStringLiteral("private\nserver\tdetail")},
        };
        LoopbackResponse response = jsonResponse(
            status, QJsonDocument(error).toJson(QJsonDocument::Compact));
        if (!retryAfter.isEmpty())
            response.extraHeaders = {{QByteArrayLiteral("Retry-After"), retryAfter}};
        return response;
    };

    const quint64 operation = fixture.client.fetchPlans();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kWaitMs);
    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(!result->ok);
    QCOMPARE(result->failure, ApiResult::Failure::Http);
    QCOMPARE(result->httpStatus, status);
    QCOMPARE(result->code, expectedCode);
    QCOMPARE(result->message, expectedMessage);
    QCOMPARE(result->serverMessage, QStringLiteral("private server detail"));
    QCOMPARE(result->retryAfterSeconds, expectedRetryAfter);
    QVERIFY(!result->message.contains(QStringLiteral("private"), Qt::CaseInsensitive));
    QCOMPARE(fixture.server.count(kPlansPath), 1);
    QVERIFY(!fixture.client.refreshPending());
}

void ApiFailureIntegrationTest::repeatedUnauthorizedDoesNotLoop()
{
    ClientFixture fixture;
    QVERIFY(fixture.start(kAccess1));
    fixture.server.responder = [](const RecordedApiRequest &) {
        return jsonResponse(401, QByteArrayLiteral("{\"error\":\"unauthorized\",\"message\":\"expired\"}"));
    };

    QSignalSpy refreshSignals(&fixture.client, &ApiClient::refreshRequired);
    QObject::connect(&fixture.client, &ApiClient::refreshRequired, &fixture.client,
                     [&](quint64) { fixture.client.setBearerToken(kAccess2); });
    const quint64 operation = fixture.client.fetchCurrentUser();
    QVERIFY(operation != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 1, kWaitMs);

    const ApiResult *result = findResult(fixture.results, operation);
    QVERIFY(result);
    QVERIFY(!result->ok);
    QCOMPARE(result->failure, ApiResult::Failure::Authentication);
    QCOMPARE(result->httpStatus, 401);
    QCOMPARE(result->code, QStringLiteral("unauthorized"));
    QCOMPARE(refreshSignals.size(), 1);
    QCOMPARE(fixture.server.count(kMePath), 2);
    QVERIFY(!fixture.client.refreshPending());
}

void ApiFailureIntegrationTest::failedRefreshReleasesAllWaitersAndCleanupIsIdempotent()
{
    ClientFixture fixture;
    QVERIFY(fixture.start(kAccess1));
    fixture.server.responder = [](const RecordedApiRequest &) {
        return jsonResponse(401, QByteArrayLiteral("{\"error\":\"unauthorized\"}"));
    };

    QSignalSpy refreshSignals(&fixture.client, &ApiClient::refreshRequired);
    const quint64 balance = fixture.client.fetchCreditsBalance();
    const quint64 ledger = fixture.client.fetchCreditLedger();
    QVERIFY(balance != 0);
    QVERIFY(ledger != 0);
    QTRY_VERIFY_WITH_TIMEOUT(fixture.client.refreshPending()
                                 && fixture.server.count(kBalancePath) == 1
                                 && fixture.server.count(kLedgerPath) == 1,
                             kWaitMs);
    QCOMPARE(refreshSignals.size(), 1);

    fixture.client.failRefresh();
    fixture.client.failRefresh();
    QCOMPARE(fixture.results.size(), 2);
    for (const quint64 operation : {balance, ledger}) {
        const ApiResult *result = findResult(fixture.results, operation);
        QVERIFY(result);
        QVERIFY(!result->ok);
        QVERIFY(!result->cancelled);
        QCOMPARE(result->failure, ApiResult::Failure::Authentication);
        QCOMPARE(result->httpStatus, 401);
    }
    QVERIFY(!fixture.client.refreshPending());

    fixture.client.cancelAll();
    fixture.client.cancelAll();
    fixture.client.failRefresh();
    fixture.client.setBearerToken(kAccess2);
    QTest::qWait(75);
    QCOMPARE(fixture.results.size(), 2);
    QCOMPARE(fixture.server.count(kBalancePath), 1);
    QCOMPARE(fixture.server.count(kLedgerPath), 1);
}

void ApiFailureIntegrationTest::cancellingOneRefreshWaiterPreservesTheOther()
{
    ClientFixture fixture;
    QVERIFY(fixture.start(kAccess1));
    fixture.server.responder = [](const RecordedApiRequest &request) {
        if (request.header(QByteArrayLiteral("authorization"))
            == QByteArray("Bearer ") + kAccess2.toUtf8()) {
            return jsonResponse(200, request.path == kBalancePath
                                         ? QByteArrayLiteral("{\"credit_balance\":42}")
                                         : QByteArrayLiteral("[{\"delta\":1}]"));
        }
        return jsonResponse(401, QByteArrayLiteral("{\"error\":\"unauthorized\"}"));
    };

    QSignalSpy refreshSignals(&fixture.client, &ApiClient::refreshRequired);
    const quint64 balance = fixture.client.fetchCreditsBalance();
    const quint64 ledger = fixture.client.fetchCreditLedger();
    QVERIFY(balance != 0);
    QVERIFY(ledger != 0);
    QTRY_VERIFY_WITH_TIMEOUT(fixture.client.refreshPending()
                                 && fixture.server.count(kBalancePath) == 1
                                 && fixture.server.count(kLedgerPath) == 1,
                             kWaitMs);
    QCOMPARE(refreshSignals.size(), 1);

    fixture.client.cancelOperation(balance);
    fixture.client.cancelOperation(balance);
    QCOMPARE(fixture.results.size(), 1);
    const ApiResult *cancelled = findResult(fixture.results, balance);
    QVERIFY(cancelled);
    QVERIFY(cancelled->cancelled);
    QCOMPARE(cancelled->failure, ApiResult::Failure::Cancelled);
    QVERIFY(fixture.client.refreshPending());
    QCOMPARE(fixture.server.count(kBalancePath), 1);
    QCOMPARE(fixture.server.count(kLedgerPath), 1);

    fixture.client.setBearerToken(kAccess2);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 2, kWaitMs);
    const ApiResult *resolved = findResult(fixture.results, ledger);
    QVERIFY(resolved);
    QVERIFY(resolved->ok);
    QCOMPARE(resolved->payloadShape, ApiResult::PayloadShape::Array);
    QCOMPARE(resolved->items.size(), 1);
    QVERIFY(!fixture.client.refreshPending());
    QCOMPARE(refreshSignals.size(), 1);
    QCOMPARE(fixture.server.count(kBalancePath), 1);
    QCOMPARE(fixture.server.count(kLedgerPath), 2);
    QCOMPARE(fixture.server.requestsFor(kLedgerPath).constLast().header(
                 QByteArrayLiteral("authorization")),
             QByteArray("Bearer ") + kAccess2.toUtf8());

    fixture.client.setBearerToken(kAccess3);
    QTest::qWait(75);
    QCOMPARE(fixture.results.size(), 2);
    QCOMPARE(fixture.server.count(kBalancePath), 1);
    QCOMPARE(fixture.server.count(kLedgerPath), 2);
}

void ApiFailureIntegrationTest::refreshFailureLifecycle_data()
{
    QTest::addColumn<int>("status");
    QTest::addColumn<bool>("sessionSurvives");
    QTest::newRow("rejected refresh expires session") << 401 << false;
    QTest::newRow("ambiguous refresh failure expires session") << 503 << false;
}

void ApiFailureIntegrationTest::refreshFailureLifecycle()
{
    QFETCH(int, status);
    QFETCH(bool, sessionSurvives);
    clearCredentialStorage();
    const auto credentialCleanup = qScopeGuard([] { clearCredentialStorage(); });

    ClientFixture fixture;
    QVERIFY(fixture.start(QString()));
    int refreshCalls = 0;
    fixture.server.responder = [&](const RecordedApiRequest &request) {
        if (request.path == kLoginPath)
            return jsonResponse(200, authPayload(kAccess1, kRefresh1));
        if (request.path == kMePath)
            return jsonResponse(200, QJsonDocument(testUser()).toJson(QJsonDocument::Compact));
        if (request.path == kRefreshPath) {
            ++refreshCalls;
            const QByteArray code = status == 401 ? QByteArrayLiteral("unauthorized")
                                                  : QByteArrayLiteral("service_unavailable");
            return jsonResponse(status, QByteArrayLiteral("{\"error\":\"") + code
                                            + QByteArrayLiteral("\"}"));
        }
        if (request.path == kBalancePath || request.path == kLedgerPath) {
            if (request.header(QByteArrayLiteral("authorization"))
                == QByteArray("Bearer ") + kAccess1.toUtf8()) {
                return jsonResponse(401, QByteArrayLiteral("{\"error\":\"unauthorized\"}"));
            }
            return jsonResponse(403, QByteArrayLiteral("{\"error\":\"forbidden\"}"));
        }
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    auto session = std::make_unique<AuthSession>(&fixture.client);
    const quint64 login = session->login(QStringLiteral("user@example.com"),
                                         QStringLiteral("correct-horse-42"));
    QVERIFY(login != 0);
    QTRY_VERIFY_WITH_TIMEOUT(session->isAuthenticated(), kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(successfulResult(fixture.results, login), kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 2, kWaitMs);
    QCOMPARE(session->accessToken(), kAccess1);
    QCOMPARE(session->hasStoredSession(), SecureStore::isAvailable());
    if (SecureStore::isAvailable())
        QCOMPARE(SecureStore::read(kRefreshStorageKey), kRefresh1);

    QSignalSpy refreshSignals(&fixture.client, &ApiClient::refreshRequired);
    QSignalSpy refreshCompleted(session.get(), &AuthSession::refreshCompleted);
    QSignalSpy expiredSignals(session.get(), &AuthSession::sessionExpired);
    QSignalSpy signedOutSignals(session.get(), &AuthSession::signedOut);
    const quint64 balance = fixture.client.fetchCreditsBalance();
    const quint64 ledger = fixture.client.fetchCreditLedger();
    QVERIFY(balance != 0);
    QVERIFY(ledger != 0);
    QTRY_COMPARE_WITH_TIMEOUT(refreshCompleted.size(), 1, kWaitMs);
    QVERIFY(!refreshCompleted.constFirst().constFirst().toBool());
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 5, kWaitMs);

    const ApiResult *refreshResult = findOperationResult(fixture.results, QStringLiteral("auth.refresh"));
    QVERIFY(refreshResult);
    QVERIFY(!refreshResult->ok);
    QCOMPARE(refreshResult->failure, ApiResult::Failure::Http);
    QCOMPARE(refreshResult->httpStatus, status);
    for (const quint64 operation : {balance, ledger}) {
        const ApiResult *result = findResult(fixture.results, operation);
        QVERIFY(result);
        QVERIFY(!result->ok);
        QVERIFY(!result->cancelled);
        QCOMPARE(result->failure, ApiResult::Failure::Authentication);
        QCOMPARE(result->httpStatus, 401);
        QCOMPARE(result->code, QStringLiteral("unauthorized"));
    }
    QCOMPARE(refreshSignals.size(), 1);
    QCOMPARE(refreshCalls, 1);
    QCOMPARE(fixture.server.count(kRefreshPath), 1);
    QCOMPARE(fixture.server.count(kBalancePath), 1);
    QCOMPARE(fixture.server.count(kLedgerPath), 1);
    QVERIFY(!session->refreshInFlight());
    QVERIFY(!session->isBusy());
    QVERIFY(!fixture.client.refreshPending());

    if (sessionSurvives) {
        QVERIFY(session->isAuthenticated());
        QCOMPARE(session->accessToken(), kAccess1);
        QVERIFY(fixture.client.hasBearerToken());
        QCOMPARE(session->errorCode(), QStringLiteral("service_unavailable"));
        QCOMPARE(expiredSignals.size(), 0);
        QCOMPARE(signedOutSignals.size(), 0);
        QCOMPARE(session->hasStoredSession(), SecureStore::isAvailable());
        if (SecureStore::isAvailable())
            QCOMPARE(SecureStore::read(kRefreshStorageKey), kRefresh1);
    } else {
        QVERIFY(!session->isAuthenticated());
        QVERIFY(session->accessToken().isEmpty());
        QVERIFY(session->tokenProvider()().isEmpty());
        QVERIFY(!fixture.client.hasBearerToken());
        QVERIFY(!session->hasStoredSession());
        QVERIFY(session->profile().isEmpty());
        QVERIFY(SecureStore::read(kRefreshStorageKey).isEmpty());
        QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        QVERIFY(!settings.contains(kProfileSettingsKey));
        QCOMPARE(expiredSignals.size(), 1);
        QCOMPARE(signedOutSignals.size(), 0);
    }

    const int requestCount = fixture.server.requests().size();
    const int resultCount = fixture.results.size();
    QTest::qWait(100);
    QCOMPARE(fixture.server.requests().size(), requestCount);
    QCOMPARE(fixture.results.size(), resultCount);
    QCOMPARE(refreshCompleted.size(), 1);
    session->shutdown();
    session->shutdown();
    fixture.client.cancelAll();
    fixture.client.cancelAll();
}

void ApiFailureIntegrationTest::refreshSingleFlightRotationAndShutdown()
{
    clearCredentialStorage();
    const auto credentialCleanup = qScopeGuard([] { clearCredentialStorage(); });

    ClientFixture fixture;
    QVERIFY(fixture.start(QString()));
    int refreshCalls = 0;
    fixture.server.responder = [&](const RecordedApiRequest &request) {
        if (request.path == kLoginPath)
            return jsonResponse(200, authPayload(kAccess1, kRefresh1));
        if (request.path == kMePath)
            return jsonResponse(200, QJsonDocument(testUser()).toJson(QJsonDocument::Compact));
        if (request.path == kRefreshPath) {
            ++refreshCalls;
            QString access = kAccess4;
            QString refresh = kRefresh4;
            if (refreshCalls == 1) {
                access = kAccess2;
                refresh = kRefresh2;
            } else if (refreshCalls == 2) {
                access = kAccess3;
                refresh = kRefresh3;
            }
            LoopbackResponse response = jsonResponse(200, authPayload(access, refresh));
            if (refreshCalls == 1)
                response.delayMs = 200;
            if (refreshCalls == 3)
                response.delayMs = 250;
            return response;
        }
        if (request.path == kBalancePath || request.path == kLedgerPath) {
            if (request.header(QByteArrayLiteral("authorization"))
                == QByteArray("Bearer ") + kAccess1.toUtf8()) {
                return jsonResponse(401, QByteArrayLiteral("{\"error\":\"unauthorized\"}"));
            }
            if (request.header(QByteArrayLiteral("authorization"))
                == QByteArray("Bearer ") + kAccess2.toUtf8()) {
                return jsonResponse(200, request.path == kBalancePath
                                             ? QByteArrayLiteral("{\"credit_balance\":42}")
                                             : QByteArrayLiteral("[]"));
            }
            return jsonResponse(403, QByteArrayLiteral("{\"error\":\"forbidden\"}"));
        }
        return jsonResponse(404, QByteArrayLiteral("{\"error\":\"not_found\"}"));
    };

    auto session = std::make_unique<AuthSession>(&fixture.client);
    const quint64 login = session->login(QStringLiteral("user@example.com"),
                                         QStringLiteral("correct-horse-42"));
    QVERIFY(login != 0);
    QTRY_VERIFY_WITH_TIMEOUT(session->isAuthenticated(), kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(successfulResult(fixture.results, login), kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.server.count(kMePath), 1, kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.results.size(), 2, kWaitMs);
    QCOMPARE(session->accessToken(), kAccess1);

    QSignalSpy refreshSignals(&fixture.client, &ApiClient::refreshRequired);
    QSignalSpy refreshCompleted(session.get(), &AuthSession::refreshCompleted);
    const quint64 balance = fixture.client.fetchCreditsBalance();
    const quint64 ledger = fixture.client.fetchCreditLedger();
    const quint64 firstRefresh = session->refreshSession();
    QVERIFY(balance != 0);
    QVERIFY(ledger != 0);
    QVERIFY(firstRefresh != 0);
    QCOMPARE(session->refreshSession(), firstRefresh);
    QCOMPARE(session->refreshSession(), firstRefresh);

    QTRY_COMPARE_WITH_TIMEOUT(refreshCompleted.size(), 1, kWaitMs);
    QVERIFY(refreshCompleted.constFirst().constFirst().toBool());
    QTRY_VERIFY_WITH_TIMEOUT(successfulResult(fixture.results, balance)
                                 && successfulResult(fixture.results, ledger),
                             kWaitMs);
    QCOMPARE(refreshSignals.size(), 1);
    QCOMPARE(refreshCalls, 1);
    QCOMPARE(fixture.server.count(kRefreshPath), 1);
    QCOMPARE(fixture.server.count(kBalancePath), 2);
    QCOMPARE(fixture.server.count(kLedgerPath), 2);
    QCOMPARE(session->accessToken(), kAccess2);
    QVERIFY(!session->refreshInFlight());
    QVERIFY(!fixture.client.refreshPending());

    const QList<RecordedApiRequest> balanceRequests = fixture.server.requestsFor(kBalancePath);
    const QList<RecordedApiRequest> ledgerRequests = fixture.server.requestsFor(kLedgerPath);
    QCOMPARE(balanceRequests.at(1).header(QByteArrayLiteral("authorization")),
             QByteArray("Bearer ") + kAccess2.toUtf8());
    QCOMPARE(ledgerRequests.at(1).header(QByteArrayLiteral("authorization")),
             QByteArray("Bearer ") + kAccess2.toUtf8());
    QList<RecordedApiRequest> refreshRequests = fixture.server.requestsFor(kRefreshPath);
    QCOMPARE(requestJson(refreshRequests.constFirst()).value(QStringLiteral("refresh_token")).toString(),
             kRefresh1);
    QCOMPARE(session->hasStoredSession(), SecureStore::isAvailable());
    if (SecureStore::isAvailable())
        QCOMPARE(SecureStore::read(kRefreshStorageKey), kRefresh2);

    const quint64 secondRefresh = session->refreshSession();
    QVERIFY(secondRefresh != 0);
    QVERIFY(secondRefresh != firstRefresh);
    QCOMPARE(session->refreshSession(), secondRefresh);
    QTRY_COMPARE_WITH_TIMEOUT(refreshCompleted.size(), 2, kWaitMs);
    QVERIFY(refreshCompleted.at(1).constFirst().toBool());
    QCOMPARE(session->accessToken(), kAccess3);
    QCOMPARE(refreshCalls, 2);
    refreshRequests = fixture.server.requestsFor(kRefreshPath);
    QCOMPARE(refreshRequests.size(), 2);
    QCOMPARE(requestJson(refreshRequests.at(1)).value(QStringLiteral("refresh_token")).toString(),
             kRefresh2);
    QCOMPARE(session->hasStoredSession(), SecureStore::isAvailable());
    if (SecureStore::isAvailable())
        QCOMPARE(SecureStore::read(kRefreshStorageKey), kRefresh3);

    const quint64 interruptedRefresh = session->refreshSession();
    QVERIFY(interruptedRefresh != 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.server.count(kRefreshPath), 3, kWaitMs);
    QVERIFY(session->refreshInFlight());
    session->shutdown();
    session->shutdown();
    fixture.client.cancelAll();
    fixture.client.cancelAll();
    fixture.client.failRefresh();
    fixture.client.failRefresh();

    QVERIFY(!session->isBusy());
    QVERIFY(!session->isRestoring());
    QVERIFY(!session->refreshInFlight());
    QVERIFY(!fixture.client.refreshPending());
    QVERIFY(!fixture.client.hasBearerToken());
    QVERIFY(session->accessToken().isEmpty());
    QVERIFY(session->tokenProvider()().isEmpty());
    const ApiResult *drained = findResult(fixture.results, interruptedRefresh);
    QVERIFY(drained);
    // The shipped shutdown drains the in-flight rotation and persists its
    // definitive result instead of cancelling a consumed-token request.
    QVERIFY(drained->ok);
    QVERIFY(!drained->cancelled);
    QCOMPARE(refreshCompleted.size(), 3);
    QCOMPARE(session->hasStoredSession(), SecureStore::isAvailable());
    if (SecureStore::isAvailable())
        QCOMPARE(SecureStore::read(kRefreshStorageKey), kRefresh4);
    QCOMPARE(session->refreshSession(), quint64{0});
    QCOMPARE(session->restoreSession(), quint64{0});
    QCOMPARE(session->login(QStringLiteral("user@example.com"), QStringLiteral("correct-horse-42")),
             quint64{0});

    const int requestCount = fixture.server.requests().size();
    const int resultCount = fixture.results.size();
    QTest::qWait(350);
    QCOMPARE(fixture.server.requests().size(), requestCount);
    QCOMPARE(fixture.results.size(), resultCount);
    QCOMPARE(refreshCompleted.size(), 3);
    QVERIFY(session->accessToken().isEmpty());
    QVERIFY(!fixture.client.hasBearerToken());
}

} // namespace

int main(int argc, char **argv)
{
    qputenv("QT_QPA_PLATFORM", QByteArrayLiteral("offscreen"));
    QTemporaryDir isolatedRoot;
    if (!isolatedRoot.isValid())
        return 2;
    qputenv("XDG_DATA_HOME", QDir(isolatedRoot.path()).filePath(QStringLiteral("data")).toUtf8());
    qputenv("XDG_CONFIG_HOME", QDir(isolatedRoot.path()).filePath(QStringLiteral("config")).toUtf8());
    qputenv("XDG_CACHE_HOME", QDir(isolatedRoot.path()).filePath(QStringLiteral("cache")).toUtf8());

    QCoreApplication application(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorphTests"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("omegamorph.invalid"));
    QCoreApplication::setApplicationName(QStringLiteral("OmegaMorphApiFailureIntegration"));
    QCoreApplication::setApplicationVersion(QStringLiteral("1.0.0-test"));
    QNetworkProxy::setApplicationProxy(QNetworkProxy(QNetworkProxy::NoProxy));
    qRegisterMetaType<ApiResult>("ApiResult");

    ApiFailureIntegrationTest test;
    return QTest::qExec(&test, argc, argv);
}

#include "api_failure_integration.moc"
