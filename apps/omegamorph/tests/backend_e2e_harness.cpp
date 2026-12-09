#include "backend_e2e_harness.h"

#include "core/AuthSession.h"
#include "models/BillingModel.h"
#include "services/ApiClient.h"
#include "services/BalanceWebSocketClient.h"

#include <QtTest/QtTest>

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QElapsedTimer>
#include <QNetworkProxy>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QUrl>
#include <QUrlQuery>
#include <QUuid>
#include <QVariantMap>

#include <functional>
#include <memory>
#include <optional>

namespace {

constexpr int kDefaultWaitMs = 20000;
constexpr int kWebSocketWaitMs = 15000;

const QString kE2ePassword = QStringLiteral("omegamorph-e2e-password");
const QString kEmailDomain = QStringLiteral("e2e.omegamorph.invalid");

struct E2eAccount
{
    std::unique_ptr<ApiClient> api;
    std::unique_ptr<AuthSession> session;
    std::unique_ptr<QSignalSpy> spy;
    QString email;
    QString accessToken;
    QString refreshToken;
    QString userId;
};

std::optional<ApiResult> takeApiResult(QSignalSpy &spy, quint64 operationId, int timeoutMs)
{
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < timeoutMs) {
        for (int index = 0; index < spy.size(); ++index) {
            const QList<QVariant> arguments = spy.at(index);
            if (arguments.size() != 2 || arguments.constFirst().toULongLong() != operationId)
                continue;
            return arguments.at(1).value<ApiResult>();
        }
        QTest::qWait(25);
    }
    return std::nullopt;
}

bool waitFor(const std::function<bool()> &predicate, int timeoutMs)
{
    QElapsedTimer timer;
    timer.start();
    while (!predicate()) {
        if (timer.elapsed() >= timeoutMs)
            return false;
        QTest::qWait(25);
    }
    return true;
}

bool spyHasSuccessfulOperation(const QSignalSpy &spy, const QString &operation)
{
    for (int index = 0; index < spy.size(); ++index) {
        const QList<QVariant> arguments = spy.at(index);
        if (arguments.size() != 2)
            continue;
        const ApiResult result = arguments.at(1).value<ApiResult>();
        if (result.operation == operation && result.ok)
            return true;
    }
    return false;
}

bool pathCarriesNoSecret(const ApiResult &result, const QStringList &secrets)
{
    const QString path = result.path;
    if (path.contains(QLatin1String("token="), Qt::CaseInsensitive)
        || path.contains(QLatin1String("bearer"), Qt::CaseInsensitive)
        || path.contains(QLatin1String("eyJ"), Qt::CaseInsensitive)
        || path.contains(QLatin1String("api_key"), Qt::CaseInsensitive))
        return false;
    for (const QString &secret : secrets) {
        if (!secret.isEmpty() && path.contains(secret))
            return false;
    }
    return true;
}

bool resultIsClean(const ApiResult &result, const QStringList &secrets)
{
    const bool notRedirected = result.httpStatus < 300 || result.httpStatus >= 400;
    return notRedirected && pathCarriesNoSecret(result, secrets);
}

std::optional<E2eAccount> makeSignedInAccount(const QString &baseUrl, const QString &runTag,
                                              const QString &label, int sequence)
{
    E2eAccount account;
    account.email = QStringLiteral("e2e-%1-%2-%3@%4")
                        .arg(runTag, label, QString::number(sequence), kEmailDomain)
                        .toLower();
    account.api = std::make_unique<ApiClient>();
    if (!account.api->setBaseUrl(baseUrl)) {
        qWarning().noquote() << "OMEGAMORPH_E2E invalid base URL for account" << label;
        return std::nullopt;
    }
    account.api->setDeviceId(QStringLiteral("omegamorph-e2e-harness"));
    account.api->setAppVersion(QStringLiteral("1.0.0-e2e"));
    account.session = std::make_unique<AuthSession>(account.api.get());
    account.spy = std::make_unique<QSignalSpy>(account.api.get(), &ApiClient::requestFinished);
    const quint64 operation = account.session->registerAccount(
        account.email, kE2ePassword,
        QStringLiteral("E2E Harness %1").arg(label), true);
    if (operation == 0) {
        qWarning().noquote() << "OMEGAMORPH_E2E register rejected client-side for" << label;
        return std::nullopt;
    }
    if (!waitFor([&account] { return account.session->isAuthenticated(); }, kDefaultWaitMs)) {
        qWarning().noquote() << "OMEGAMORPH_E2E registration did not sign in for" << label;
        return std::nullopt;
    }
    const std::optional<ApiResult> registration = takeApiResult(*account.spy, operation, 5000);
    if (!registration || !registration->ok) {
        qWarning().noquote() << "OMEGAMORPH_E2E registration result missing for" << label;
        return std::nullopt;
    }
    account.accessToken = registration->data.value(QStringLiteral("access_token")).toString();
    account.refreshToken = registration->data.value(QStringLiteral("refresh_token")).toString();
    account.userId = registration->data.value(QStringLiteral("user")).toMap()
                         .value(QStringLiteral("id")).toString();
    if (account.accessToken.isEmpty() || account.refreshToken.isEmpty()
        || account.userId.isEmpty()) {
        qWarning().noquote() << "OMEGAMORPH_E2E registration payload incomplete for" << label;
        return std::nullopt;
    }
    if (!waitFor([&account] {
            return spyHasSuccessfulOperation(*account.spy, QStringLiteral("auth.me"));
        },
            kDefaultWaitMs)) {
        qWarning().noquote() << "OMEGAMORPH_E2E profile fetch did not complete for" << label;
        return std::nullopt;
    }
    return account;
}

void logoutAccount(E2eAccount &account)
{
    QSignalSpy logoutSpy(account.session.get(), &AuthSession::logoutCompleted);
    if (account.session->logout() == 0)
        return;
    waitFor([&logoutSpy] { return logoutSpy.size() > 0; }, kDefaultWaitMs);
}
} // namespace

void BackendE2eHarness::initTestCase()
{
    const QString configured = qEnvironmentVariable("OMEGAMORPH_E2E_BASE_URL").trimmed();
    if (configured.isEmpty()) {
        qWarning().noquote()
            << "OMEGAMORPH_E2E SKIPPED: OMEGAMORPH_E2E_BASE_URL is unset — the backend E2E "
               "harness exercises the real backend over HTTP and cannot run without it. Start "
               "the backend and export OMEGAMORPH_E2E_BASE_URL=http://127.0.0.1:<port> to enable "
               "these scenarios.";
        QSKIP("OMEGAMORPH_E2E_BASE_URL is not set — backend E2E harness skipped");
    }
    QVERIFY2(ApiClient::isValidBaseUrl(configured),
             "OMEGAMORPH_E2E_BASE_URL must be an absolute http(s) base URL");
    m_baseUrl = configured;
    m_runTag = QStringLiteral("%1-%2")
                   .arg(QDateTime::currentDateTimeUtc().toString(QStringLiteral("yyyyMMddHHmmss")),
                        QUuid::createUuid().toString(QUuid::Id128).left(8));
    qInfo().noquote() << "OMEGAMORPH_E2E running against" << m_baseUrl << "run tag" << m_runTag;
}

void BackendE2eHarness::cleanupTestCase()
{
    m_issuedSecrets.clear();
}

void BackendE2eHarness::healthEndpointIsReachable()
{
    if (m_baseUrl.isEmpty())
        QSKIP("OMEGAMORPH_E2E_BASE_URL is not set — backend E2E harness skipped");

    ApiClient client;
    QVERIFY(client.setBaseUrl(m_baseUrl));
    client.setDeviceId(QStringLiteral("omegamorph-e2e-harness"));
    client.setAppVersion(QStringLiteral("1.0.0-e2e"));
    QSignalSpy spy(&client, &ApiClient::requestFinished);
    const quint64 operation = client.fetchHealth();
    QVERIFY(operation != 0);
    const std::optional<ApiResult> result = takeApiResult(spy, operation, kDefaultWaitMs);
    QVERIFY2(result.has_value(), "GET /api/v1/health did not complete");
    QVERIFY(result->ok);
    QCOMPARE(result->httpStatus, 200);
    QCOMPARE(result->data.value(QStringLiteral("status")).toString(), QStringLiteral("ok"));
    QVERIFY(!result->data.value(QStringLiteral("version")).toString().isEmpty());
    QVERIFY2(resultIsClean(*result, m_issuedSecrets),
             qPrintable(QStringLiteral("unexpected redirect or secret in request path %1 (status %2)")
                            .arg(result->path).arg(result->httpStatus)));
}

void BackendE2eHarness::bootstrapCarriesSecondaryProductIdentity()
{
    if (m_baseUrl.isEmpty())
        QSKIP("OMEGAMORPH_E2E_BASE_URL is not set — backend E2E harness skipped");

    ApiClient client;
    QVERIFY(client.setBaseUrl(m_baseUrl));
    client.setDeviceId(QStringLiteral("omegamorph-e2e-harness"));
    client.setAppVersion(QStringLiteral("1.0.0-e2e"));
    QSignalSpy spy(&client, &ApiClient::requestFinished);
    const quint64 operation = client.fetchBootstrap();
    QVERIFY(operation != 0);
    const std::optional<ApiResult> result = takeApiResult(spy, operation, kDefaultWaitMs);
    QVERIFY2(result.has_value(), "GET /api/v1/bootstrap did not complete");
    QVERIFY(result->ok);
    QCOMPARE(result->httpStatus, 200);
    QCOMPARE(result->data.value(QStringLiteral("product")).toString(), QStringLiteral("secondary"));
    QVERIFY(result->data.contains(QStringLiteral("config_revision")));
    const QVariant revision = result->data.value(QStringLiteral("config_revision"));
    QCOMPARE(revision.typeId(), QMetaType::QString);
    QVERIFY(!revision.toString().isEmpty());
    m_configRevision = revision.toString();
    const QVariantMap credits = result->data.value(QStringLiteral("credits")).toMap();
    QVERIFY(credits.contains(QStringLiteral("credits_per_second")));
    QVERIFY(credits.contains(QStringLiteral("hd_multiplier")));
    QVERIFY(credits.value(QStringLiteral("credits_per_second")).canConvert<double>());
    QVERIFY(credits.value(QStringLiteral("hd_multiplier")).canConvert<double>());
    QVERIFY(credits.value(QStringLiteral("credits_per_second")).toDouble() > 0.0);
    QVERIFY(credits.value(QStringLiteral("hd_multiplier")).toDouble() > 0.0);
    const QString balanceWs = result->data.value(QStringLiteral("endpoints")).toMap()
                                  .value(QStringLiteral("balance_ws")).toString();
    QVERIFY(balanceWs.contains(QStringLiteral("/api/v1/ws")));
    QVERIFY(ApiClient::productIdentityMatches(QStringLiteral("secondary"), QStringLiteral("SECONDARY")));
    QVERIFY(!ApiClient::productIdentityMatches(QStringLiteral("secondary"),
                                               QStringLiteral("livemorph")));
    QVERIFY2(resultIsClean(*result, m_issuedSecrets),
             qPrintable(QStringLiteral("unexpected redirect or secret in request path %1 (status %2)")
                            .arg(result->path).arg(result->httpStatus)));
}

void BackendE2eHarness::registerLoginMeBalanceLedgerLogoutLifecycle()
{
    if (m_baseUrl.isEmpty())
        QSKIP("OMEGAMORPH_E2E_BASE_URL is not set — backend E2E harness skipped");

    std::optional<E2eAccount> account = makeSignedInAccount(m_baseUrl, m_runTag,
                                                            QStringLiteral("auth"),
                                                            ++m_accountCounter);
    QVERIFY2(account.has_value(), "register + profile fetch did not complete against the backend");
    E2eAccount &user = *account;
    m_issuedSecrets.append(user.accessToken);
    m_issuedSecrets.append(user.refreshToken);
    const auto assertClean = [this](const ApiResult &result) {
        QVERIFY2(resultIsClean(result, m_issuedSecrets),
                 qPrintable(QStringLiteral("unexpected redirect or secret in request path %1 (status %2)")
                                .arg(result.path).arg(result.httpStatus)));
    };

    QVERIFY(user.session->isAuthenticated());
    QCOMPARE(user.session->email(), user.email);
    QCOMPARE(user.session->userId(), user.userId);
    QCOMPARE(user.session->profile().value(QStringLiteral("product")).toString(),
             QStringLiteral("secondary"));

    const quint64 loginOperation = user.session->login(user.email, kE2ePassword);
    QVERIFY(loginOperation != 0);
    const std::optional<ApiResult> login = takeApiResult(*user.spy, loginOperation, kDefaultWaitMs);
    QVERIFY2(login.has_value() && login->ok, "POST /api/v1/auth/login did not succeed");
    assertClean(*login);
    const QString loginAccessToken = login->data.value(QStringLiteral("access_token")).toString();
    const QString loginRefreshToken = login->data.value(QStringLiteral("refresh_token")).toString();
    QVERIFY(!loginAccessToken.isEmpty());
    QVERIFY(!loginRefreshToken.isEmpty());
    QVERIFY(loginAccessToken != user.accessToken);
    m_issuedSecrets.append(loginAccessToken);
    m_issuedSecrets.append(loginRefreshToken);
    QCOMPARE(user.session->userId(), user.userId);
    QCOMPARE(user.session->profile().value(QStringLiteral("product")).toString(),
             QStringLiteral("secondary"));

    const quint64 meOperation = user.api->fetchCurrentUser();
    QVERIFY(meOperation != 0);
    const std::optional<ApiResult> me = takeApiResult(*user.spy, meOperation, kDefaultWaitMs);
    QVERIFY2(me.has_value() && me->ok, "GET /api/v1/auth/me did not succeed");
    QCOMPARE(me->httpStatus, 200);
    assertClean(*me);
    QCOMPARE(me->data.value(QStringLiteral("id")).toString(), user.userId);
    QCOMPARE(me->data.value(QStringLiteral("email")).toString(), user.email);
    QCOMPARE(me->data.value(QStringLiteral("product")).toString(), QStringLiteral("secondary"));

    const quint64 balanceOperation = user.api->fetchCreditsBalance();
    QVERIFY(balanceOperation != 0);
    const std::optional<ApiResult> balance = takeApiResult(*user.spy, balanceOperation,
                                                           kDefaultWaitMs);
    QVERIFY2(balance.has_value() && balance->ok, "GET /api/v1/credits/balance did not succeed");
    assertClean(*balance);
    QCOMPARE(balance->data.value(QStringLiteral("product")).toString(), QStringLiteral("secondary"));
    QVERIFY(balance->data.value(QStringLiteral("credit_balance")).canConvert<double>());
    QVERIFY(balance->data.value(QStringLiteral("bonus_balance")).canConvert<double>());
    QVERIFY(balance->data.value(QStringLiteral("total")).canConvert<double>());
    const double creditBalance = balance->data.value(QStringLiteral("credit_balance")).toDouble();
    const double bonusBalance = balance->data.value(QStringLiteral("bonus_balance")).toDouble();
    const double totalBalance = balance->data.value(QStringLiteral("total")).toDouble();
    QCOMPARE(totalBalance, creditBalance + bonusBalance);
    QVERIFY(totalBalance > 0.0);

    const quint64 ledgerOperation = user.api->fetchCreditLedger();
    QVERIFY(ledgerOperation != 0);
    const std::optional<ApiResult> ledger = takeApiResult(*user.spy, ledgerOperation, kDefaultWaitMs);
    QVERIFY2(ledger.has_value() && ledger->ok, "GET /api/v1/credits/ledger did not succeed");
    assertClean(*ledger);
    QCOMPARE(ledger->payloadShape, ApiResult::PayloadShape::Array);
    QVERIFY(!ledger->items.isEmpty());
    for (const QVariant &entry : std::as_const(ledger->items)) {
        const QVariantMap item = entry.toMap();
        QVERIFY(!item.value(QStringLiteral("kind")).toString().isEmpty());
        QVERIFY(item.value(QStringLiteral("delta")).canConvert<double>());
        QVERIFY(item.value(QStringLiteral("balance_after")).canConvert<double>());
    }
    QCOMPARE(ledger->items.constFirst().toMap().value(QStringLiteral("kind")).toString(),
             QStringLiteral("signup_bonus"));

    logoutAccount(user);
    QVERIFY(!user.session->isAuthenticated());
    QVERIFY(!user.api->hasBearerToken());
}

void BackendE2eHarness::refreshRotationPositivePathAndReplayRevocation()
{
    if (m_baseUrl.isEmpty())
        QSKIP("OMEGAMORPH_E2E_BASE_URL is not set — backend E2E harness skipped");

    std::optional<E2eAccount> account = makeSignedInAccount(m_baseUrl, m_runTag,
                                                            QStringLiteral("refresh"),
                                                            ++m_accountCounter);
    QVERIFY2(account.has_value(), "register + profile fetch did not complete against the backend");
    E2eAccount &user = *account;
    m_issuedSecrets.append(user.accessToken);
    m_issuedSecrets.append(user.refreshToken);
    const QString originalRefresh = user.refreshToken;
    const QString originalAccess = user.accessToken;
    const auto assertClean = [this](const ApiResult &result) {
        QVERIFY2(resultIsClean(result, m_issuedSecrets),
                 qPrintable(QStringLiteral("unexpected redirect or secret in request path %1 (status %2)")
                                .arg(result.path).arg(result.httpStatus)));
    };

    const quint64 rotateOperation = user.api->refreshSession(originalRefresh);
    QVERIFY(rotateOperation != 0);
    const std::optional<ApiResult> rotated = takeApiResult(*user.spy, rotateOperation,
                                                           kDefaultWaitMs);
    QVERIFY2(rotated.has_value() && rotated->ok, "POST /api/v1/auth/refresh did not succeed");
    QCOMPARE(rotated->httpStatus, 200);
    assertClean(*rotated);
    const QString rotatedAccess = rotated->data.value(QStringLiteral("access_token")).toString();
    const QString rotatedRefresh = rotated->data.value(QStringLiteral("refresh_token")).toString();
    QVERIFY(!rotatedAccess.isEmpty());
    QVERIFY(!rotatedRefresh.isEmpty());
    QVERIFY(rotatedAccess != originalAccess);
    QVERIFY(rotatedRefresh != originalRefresh);
    m_issuedSecrets.append(rotatedAccess);
    m_issuedSecrets.append(rotatedRefresh);

    user.api->setBearerToken(rotatedAccess);
    const quint64 meOperation = user.api->fetchCurrentUser();
    QVERIFY(meOperation != 0);
    const std::optional<ApiResult> me = takeApiResult(*user.spy, meOperation, kDefaultWaitMs);
    QVERIFY2(me.has_value() && me->ok, "GET /api/v1/auth/me did not succeed with rotated token");
    QCOMPARE(me->httpStatus, 200);
    assertClean(*me);
    QCOMPARE(me->data.value(QStringLiteral("id")).toString(), user.userId);

    const quint64 replayOperation = user.api->refreshSession(originalRefresh);
    QVERIFY(replayOperation != 0);
    const std::optional<ApiResult> replay = takeApiResult(*user.spy, replayOperation,
                                                          kDefaultWaitMs);
    QVERIFY2(replay.has_value(), "consumed refresh token replay did not complete");
    QVERIFY(!replay->ok);
    QCOMPARE(replay->httpStatus, 401);
    QCOMPARE(replay->failure, ApiResult::Failure::Http);
    assertClean(*replay);

    logoutAccount(user);
    QVERIFY(!user.session->isAuthenticated());
}

void BackendE2eHarness::streamingSessionStartReconnectAndIdempotentEnd()
{
    if (m_baseUrl.isEmpty())
        QSKIP("OMEGAMORPH_E2E_BASE_URL is not set — backend E2E harness skipped");

    std::optional<E2eAccount> account = makeSignedInAccount(m_baseUrl, m_runTag,
                                                            QStringLiteral("streaming"),
                                                            ++m_accountCounter);
    QVERIFY2(account.has_value(), "register + profile fetch did not complete against the backend");
    E2eAccount &user = *account;
    m_issuedSecrets.append(user.accessToken);
    m_issuedSecrets.append(user.refreshToken);
    const auto assertClean = [this](const ApiResult &result) {
        QVERIFY2(resultIsClean(result, m_issuedSecrets),
                 qPrintable(QStringLiteral("unexpected redirect or secret in request path %1 (status %2)")
                                .arg(result.path).arg(result.httpStatus)));
    };

    quint64 startOperation = user.api->startStreamingSession(QStringLiteral("lucy-2.5"), {},
                                                             QStringLiteral("standard"));
    QVERIFY(startOperation != 0);
    std::optional<ApiResult> started = takeApiResult(*user.spy, startOperation, kDefaultWaitMs);
    QVERIFY2(started.has_value(), "POST /api/v1/streaming/session-start did not complete");
    if (started->httpStatus == 429) {
        const int retryAfterSeconds = started->retryAfterSeconds > 0 ? started->retryAfterSeconds : 5;
        const int delayMs = qBound(250, retryAfterSeconds * 1000, 15000);
        qWarning().noquote() << "OMEGAMORPH_E2E session-start rate limited; retrying once after"
                             << delayMs << "ms";
        QTest::qWait(delayMs);
        startOperation = user.api->startStreamingSession(QStringLiteral("lucy-2.5"), {},
                                                         QStringLiteral("standard"));
        QVERIFY(startOperation != 0);
        started = takeApiResult(*user.spy, startOperation, kDefaultWaitMs);
        QVERIFY2(started.has_value(), "POST /api/v1/streaming/session-start retry did not complete");
    }
    QVERIFY(started->ok);
    QCOMPARE(started->httpStatus, 200);
    assertClean(*started);
    const QString sessionId = started->data.value(QStringLiteral("session_id")).toString();
    QVERIFY(!sessionId.isEmpty());
    QCOMPARE(started->data.value(QStringLiteral("model")).toString(), QStringLiteral("lucy-2.5"));
    QVERIFY(!started->data.contains(QStringLiteral("tier")));
    const QString handshake = started->data.value(QStringLiteral("api_key")).toString();
    QVERIFY(!handshake.isEmpty());
    m_issuedSecrets.append(handshake);
    const QString realtimeUrl = started->data.value(QStringLiteral("realtime_url")).toString();
    const QString realtimeBaseUrl = started->data.value(QStringLiteral("realtime_base_url")).toString();
    QVERIFY(realtimeUrl.contains(QStringLiteral("/api/v1/realtime")));
    QVERIFY(realtimeBaseUrl.contains(QStringLiteral("/api/v1/realtime")));
    QVERIFY(!realtimeUrl.contains(handshake));
    QVERIFY(started->data.value(QStringLiteral("credits_per_second")).canConvert<double>());
    QVERIFY(started->data.value(QStringLiteral("credits_per_second")).toDouble() > 0.0);
    QCOMPARE(started->data.value(QStringLiteral("product")).toString(), QStringLiteral("secondary"));
    QVERIFY(!started->data.value(QStringLiteral("handshake_expires_at")).toString().isEmpty());

    const quint64 reconnectOperation = user.api->startStreamingSession(QStringLiteral("lucy-2.5"), {},
                                                                       QStringLiteral("standard"),
                                                                       sessionId);
    QVERIFY(reconnectOperation != 0);
    const std::optional<ApiResult> reconnect = takeApiResult(*user.spy, reconnectOperation,
                                                             kDefaultWaitMs);
    QVERIFY2(reconnect.has_value() && reconnect->ok,
             "reconnect with the same session id was not accepted");
    assertClean(*reconnect);
    QCOMPARE(reconnect->data.value(QStringLiteral("session_id")).toString(), sessionId);
    QVERIFY(!reconnect->data.contains(QStringLiteral("tier")));
    const QString rotatedHandshake = reconnect->data.value(QStringLiteral("api_key")).toString();
    QVERIFY(!rotatedHandshake.isEmpty());
    QVERIFY(rotatedHandshake != handshake);
    m_issuedSecrets.append(rotatedHandshake);

    const quint64 endOperation = user.api->endStreamingSession(sessionId, QStringLiteral("client"));
    QVERIFY(endOperation != 0);
    const std::optional<ApiResult> ended = takeApiResult(*user.spy, endOperation, kDefaultWaitMs);
    QVERIFY2(ended.has_value() && ended->ok, "POST /api/v1/streaming/end did not succeed");
    assertClean(*ended);
    QVERIFY(ended->data.value(QStringLiteral("ok")).toBool());

    const quint64 endAgainOperation = user.api->endStreamingSession(sessionId,
                                                                    QStringLiteral("client"));
    QVERIFY(endAgainOperation != 0);
    const std::optional<ApiResult> endedAgain = takeApiResult(*user.spy, endAgainOperation,
                                                              kDefaultWaitMs);
    QVERIFY2(endedAgain.has_value() && endedAgain->ok,
             "second POST /api/v1/streaming/end was not idempotent");
    assertClean(*endedAgain);
    QVERIFY(endedAgain->data.value(QStringLiteral("ok")).toBool());

    logoutAccount(user);
    QVERIFY(!user.session->isAuthenticated());
}

void BackendE2eHarness::balanceWebSocketHelloBalanceAndPingPong()
{
    if (m_baseUrl.isEmpty())
        QSKIP("OMEGAMORPH_E2E_BASE_URL is not set — backend E2E harness skipped");
    if (qEnvironmentVariable("OMEGAMORPH_E2E_SKIP_WS") == QLatin1String("1")) {
        qWarning().noquote()
            << "OMEGAMORPH_E2E SKIPPED: OMEGAMORPH_E2E_SKIP_WS=1 — the balance WebSocket "
               "scenarios are disabled for this run.";
        QSKIP("OMEGAMORPH_E2E_SKIP_WS=1 — balance WebSocket scenarios skipped");
    }

    std::optional<E2eAccount> account = makeSignedInAccount(m_baseUrl, m_runTag,
                                                            QStringLiteral("ws"),
                                                            ++m_accountCounter);
    QVERIFY2(account.has_value(), "register + profile fetch did not complete against the backend");
    E2eAccount &user = *account;
    m_issuedSecrets.append(user.accessToken);
    m_issuedSecrets.append(user.refreshToken);

    BalanceWebSocketClient ws;
    BalanceWebSocketTiming timing;
    timing.connectTimeoutMs = 8000;
    timing.helloTimeoutMs = 8000;
    timing.pingIntervalMs = 1000;
    timing.pongTimeoutMs = 8000;
    timing.reconnectBaseDelayMs = 1000;
    timing.reconnectMaxDelayMs = 8000;
    timing.reconnectJitterRatio = 0.0;
    QVERIFY(ws.setTiming(timing));
    QSignalSpy hello(&ws, &BalanceWebSocketClient::helloReceived);
    QSignalSpy balances(&ws, &BalanceWebSocketClient::balanceUpdated);
    QSignalSpy pongs(&ws, &BalanceWebSocketClient::pongReceived);
    QSignalSpy warnings(&ws, &BalanceWebSocketClient::protocolWarning);

    QVERIFY(ws.start(QUrl(m_baseUrl), QStringLiteral("secondary"), user.accessToken));
    QCOMPARE(ws.productId(), QStringLiteral("secondary"));
    QTRY_VERIFY_WITH_TIMEOUT(ws.isReady(), kWebSocketWaitMs);
    QCOMPARE(ws.userId(), user.userId);
    const QUrl socketUrl = ws.serverUrl();
    QCOMPARE(socketUrl.path(), QStringLiteral("/api/v1/ws"));
    const QUrlQuery query(socketUrl);
    QCOMPARE(query.queryItemValue(QStringLiteral("product")), QStringLiteral("secondary"));
    QCOMPARE(query.queryItemValue(QStringLiteral("frontend_id")), QStringLiteral("secondary"));
    QVERIFY(!query.hasQueryItem(QStringLiteral("token")));
    QVERIFY(!socketUrl.toString().contains(user.accessToken));
    QVERIFY(!socketUrl.toString().contains(QStringLiteral("eyJ")));

    QTRY_VERIFY_WITH_TIMEOUT(hello.size() >= 1, kWebSocketWaitMs);
    const QVariant revision = hello.constFirst().at(0);
    QCOMPARE(revision.typeId(), QMetaType::QString);
    QVERIFY(!revision.toString().isEmpty());
    if (!m_configRevision.isEmpty())
        QCOMPARE(revision.toString(), m_configRevision);

    QTRY_VERIFY_WITH_TIMEOUT(balances.size() >= 1, kWebSocketWaitMs);
    const QVariantMap balance = balances.constFirst().constFirst().toMap();
    QCOMPARE(balance.value(QStringLiteral("product")).toString(), QStringLiteral("secondary"));
    QCOMPARE(balance.value(QStringLiteral("user_id")).toString(), user.userId);
    QVERIFY(balance.value(QStringLiteral("credit_balance")).canConvert<double>());
    QVERIFY(balance.value(QStringLiteral("bonus_balance")).canConvert<double>());
    QVERIFY(balance.value(QStringLiteral("total")).canConvert<double>());

    QTRY_VERIFY_WITH_TIMEOUT(pongs.size() >= 1, kWebSocketWaitMs);
    QCOMPARE(warnings.size(), 0);

    ws.stop();
    QVERIFY(!ws.isActive());
}

void BackendE2eHarness::orderLifecycleWithManualProvider()
{
    if (m_baseUrl.isEmpty())
        QSKIP("OMEGAMORPH_E2E_BASE_URL is not set — backend E2E harness skipped");

    std::optional<E2eAccount> account = makeSignedInAccount(m_baseUrl, m_runTag,
                                                            QStringLiteral("orders"),
                                                            ++m_accountCounter);
    QVERIFY2(account.has_value(), "register + profile fetch did not complete against the backend");
    E2eAccount &user = *account;
    m_issuedSecrets.append(user.accessToken);
    m_issuedSecrets.append(user.refreshToken);
    const auto assertClean = [this](const ApiResult &result) {
        QVERIFY2(resultIsClean(result, m_issuedSecrets),
                 qPrintable(QStringLiteral("unexpected redirect or secret in request path %1 (status %2)")
                                .arg(result.path).arg(result.httpStatus)));
    };

    const quint64 packagesOperation = user.api->fetchPaymentPackages();
    QVERIFY(packagesOperation != 0);
    const std::optional<ApiResult> packages = takeApiResult(*user.spy, packagesOperation,
                                                            kDefaultWaitMs);
    QVERIFY2(packages.has_value() && packages->ok, "GET /api/v1/payments/packages did not succeed");
    assertClean(*packages);
    QVERIFY(!packages->items.isEmpty());
    QVariant basicPackage;
    for (const QVariant &item : std::as_const(packages->items)) {
        if (item.toMap().value(QStringLiteral("key")).toString() == QLatin1String("basic")) {
            basicPackage = item;
            break;
        }
    }
    QVERIFY2(!basicPackage.isNull(), "packages catalog did not include the basic package");
    const QVariantMap package = basicPackage.toMap();
    const double packageCredits = package.value(QStringLiteral("credits")).toDouble();
    QVERIFY(packageCredits > 0.0);

    const quint64 beforeOperation = user.api->fetchCreditsBalance();
    QVERIFY(beforeOperation != 0);
    const std::optional<ApiResult> before = takeApiResult(*user.spy, beforeOperation,
                                                          kDefaultWaitMs);
    QVERIFY2(before.has_value() && before->ok, "balance before order did not succeed");
    assertClean(*before);
    QCOMPARE(before->data.value(QStringLiteral("product")).toString(), QStringLiteral("secondary"));
    QVERIFY(before->data.value(QStringLiteral("total")).canConvert<double>());
    const double totalBefore = before->data.value(QStringLiteral("total")).toDouble();

    const quint64 createOperation = user.api->createPaymentOrder(QStringLiteral("basic"),
                                                                 QStringLiteral("manual"),
                                                                 QStringLiteral("NGN"));
    QVERIFY(createOperation != 0);
    const std::optional<ApiResult> created = takeApiResult(*user.spy, createOperation,
                                                           kDefaultWaitMs);
    QVERIFY2(created.has_value(), "POST /api/v1/payments/orders did not complete");
    if (!created->ok) {
        qWarning().noquote()
            << "OMEGAMORPH_E2E SKIPPED: manual order creation was rejected with status"
            << created->httpStatus << "- the backend does not have ALLOW_MANUAL_PAYMENTS enabled, "
               "so only graceful rejection is asserted and order verification/provisioning and "
               "the credit top-up check are skipped entirely.";
        QCOMPARE(created->httpStatus, 403);
        QCOMPARE(created->failure, ApiResult::Failure::Http);
        assertClean(*created);
        QSKIP("manual payments disabled on this backend — order provisioning scenarios skipped");
    }
    QCOMPARE(created->httpStatus, 201);
    assertClean(*created);
    const QString orderId = created->data.value(QStringLiteral("order_id")).toString();
    QVERIFY(!orderId.isEmpty());
    QVERIFY(BillingModel::isValidOrderId(orderId));
    QCOMPARE(created->data.value(QStringLiteral("provider")).toString(), QStringLiteral("manual"));
    QCOMPARE(created->data.value(QStringLiteral("status")).toString(), QStringLiteral("pending"));
    QVERIFY(created->data.value(QStringLiteral("credits")).canConvert<double>());
    QCOMPARE(created->data.value(QStringLiteral("credits")).toDouble(), packageCredits);
    QVERIFY(!created->data.value(QStringLiteral("reference")).toString().isEmpty());
    QVERIFY(created->data.value(QStringLiteral("authorization_url")).toString().isEmpty());

    const quint64 statusOperation = user.api->fetchPaymentOrder(orderId);
    QVERIFY(statusOperation != 0);
    const std::optional<ApiResult> status = takeApiResult(*user.spy, statusOperation,
                                                          kDefaultWaitMs);
    QVERIFY2(status.has_value() && status->ok, "GET /api/v1/payments/orders/{id} did not succeed");
    assertClean(*status);
    QCOMPARE(status->data.value(QStringLiteral("order_id")).toString(), orderId);
    QCOMPARE(status->data.value(QStringLiteral("status")).toString(), QStringLiteral("pending"));

    const quint64 verifyOperation = user.api->verifyPaymentOrder(orderId);
    QVERIFY(verifyOperation != 0);
    const std::optional<ApiResult> verified = takeApiResult(*user.spy, verifyOperation,
                                                            kDefaultWaitMs);
    QVERIFY2(verified.has_value(), "POST /api/v1/payments/orders/verify did not complete");
    if (!verified->ok) {
        qWarning().noquote()
            << "OMEGAMORPH_E2E SKIPPED: manual order verification was rejected with status"
            << verified->httpStatus << "- only order creation, status polling and graceful "
               "rejection are asserted; provisioning and the credit top-up check are skipped.";
        QCOMPARE(verified->httpStatus, 403);
        QCOMPARE(verified->failure, ApiResult::Failure::Http);
        assertClean(*verified);
        const quint64 cancelOperation = user.api->cancelPaymentOrder(orderId);
        QVERIFY(cancelOperation != 0);
        const std::optional<ApiResult> cancelled = takeApiResult(*user.spy, cancelOperation,
                                                                 kDefaultWaitMs);
        QVERIFY2(cancelled.has_value() && cancelled->ok,
                 "POST /api/v1/payments/orders/cancel did not succeed");
        assertClean(*cancelled);
        QSKIP("manual payment verification unavailable — provisioning scenarios skipped");
    }
    QVERIFY(verified->ok);
    assertClean(*verified);
    QCOMPARE(verified->data.value(QStringLiteral("order_id")).toString(), orderId);
    const QString verifiedStatus = verified->data.value(QStringLiteral("status")).toString();
    QVERIFY(verifiedStatus == QLatin1String("provisioned")
            || verifiedStatus == QLatin1String("paid")
            || verifiedStatus == QLatin1String("provisioning"));
    QCOMPARE(verified->data.value(QStringLiteral("balance")).toMap()
                 .value(QStringLiteral("id")).toString(), user.userId);

    QString finalStatus = verifiedStatus;
    for (int poll = 0; poll < 4 && !BillingModel::isTerminalStatus(finalStatus); ++poll) {
        QTest::qWait(1000);
        const quint64 pollOperation = user.api->fetchPaymentOrder(orderId);
        QVERIFY(pollOperation != 0);
        const std::optional<ApiResult> polled = takeApiResult(*user.spy, pollOperation,
                                                              kDefaultWaitMs);
        QVERIFY2(polled.has_value() && polled->ok, "order status poll did not succeed");
        assertClean(*polled);
        finalStatus = polled->data.value(QStringLiteral("status")).toString();
    }
    QVERIFY2(BillingModel::isTerminalStatus(finalStatus),
             qPrintable(QStringLiteral("order never reached a terminal status, last: %1")
                            .arg(finalStatus)));
    QCOMPARE(finalStatus, QStringLiteral("provisioned"));

    const quint64 afterOperation = user.api->fetchCreditsBalance();
    QVERIFY(afterOperation != 0);
    const std::optional<ApiResult> after = takeApiResult(*user.spy, afterOperation, kDefaultWaitMs);
    QVERIFY2(after.has_value() && after->ok, "balance after provisioning did not succeed");
    assertClean(*after);
    QVERIFY(after->data.value(QStringLiteral("total")).canConvert<double>());
    QCOMPARE(after->data.value(QStringLiteral("total")).toDouble(),
             totalBefore + packageCredits);

    logoutAccount(user);
    QVERIFY(!user.session->isAuthenticated());
}

int main(int argc, char **argv)
{
    QTemporaryDir isolatedRoot;
    if (!isolatedRoot.isValid())
        return 2;
    qputenv("XDG_DATA_HOME", QDir(isolatedRoot.path()).filePath(QStringLiteral("data")).toUtf8());
    qputenv("XDG_CONFIG_HOME", QDir(isolatedRoot.path()).filePath(QStringLiteral("config")).toUtf8());
    qputenv("XDG_CACHE_HOME", QDir(isolatedRoot.path()).filePath(QStringLiteral("cache")).toUtf8());
    QCoreApplication application(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorph"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("omegamorph.invalid"));
    QCoreApplication::setApplicationName(QStringLiteral("OmegaMorphBackendE2eHarness"));
    QCoreApplication::setApplicationVersion(QStringLiteral("1.0.0-test"));
    QNetworkProxy::setApplicationProxy(QNetworkProxy(QNetworkProxy::NoProxy));
    qRegisterMetaType<ApiResult>("ApiResult");
    BackendE2eHarness harness;
    return QTest::qExec(&harness, argc, argv);
}
