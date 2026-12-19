#include "auth_session_integration.h"

#include "core/AuthSession.h"
#include "core/SecureStore.h"
#include "services/ApiClient.h"

#include <QtTest/QtTest>

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QScopeGuard>
#include <QSettings>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QUuid>

#include <memory>
#include <optional>

namespace {

const QString kRefreshKey = QStringLiteral("auth.refresh.v1");
const QString kProfileKey = QStringLiteral("auth/publicProfile");
const QString kLoginPath = QStringLiteral("/api/v1/auth/login");
const QString kRefreshPath = QStringLiteral("/api/v1/auth/refresh");
const QString kMePath = QStringLiteral("/api/v1/auth/me");

QString opaqueToken(const QString &label, const QString &audience = QStringLiteral("secondary"))
{
    static quint64 serial = 0;
    ++serial;
    const QByteArray input = label.toUtf8() + QByteArray::number(serial)
        + QUuid::createUuid().toByteArray(QUuid::WithoutBraces);
    const QByteArray seed = QCryptographicHash::hash(input, QCryptographicHash::Sha256).toHex();
    QJsonObject payload {
        {QStringLiteral("sub"), QString::fromLatin1(seed.left(24))},
        {QStringLiteral("email"), QStringLiteral("user@example.com")},
        {QStringLiteral("typ"), QStringLiteral("access")},
        {QStringLiteral("aud"), audience},
    };
    const auto encode = [](const QJsonObject &object) {
        return QJsonDocument(object).toJson(QJsonDocument::Compact)
            .toBase64(QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals);
    };
    const QByteArray header = encode({{QStringLiteral("alg"), QStringLiteral("HS256")},
                                      {QStringLiteral("typ"), QStringLiteral("JWT")}});
    const QByteArray body = encode(payload);
    return QString::fromLatin1(header) + QLatin1Char('.') + QString::fromLatin1(body)
        + QLatin1Char('.') + QString::fromLatin1(seed.left(43));
}

QJsonObject profileJson(const QString &id, const QString &email,
                        const QString &displayName, double credits = 12.0)
{
    return {{QStringLiteral("id"), id},
            {QStringLiteral("email"), email},
            {QStringLiteral("display_name"), displayName},
            {QStringLiteral("credit_balance"), credits},
            {QStringLiteral("bonus_balance"), 2.0},
            {QStringLiteral("tier"), QStringLiteral("pro")},
            {QStringLiteral("plan"), QStringLiteral("creator")},
            {QStringLiteral("product"), QStringLiteral("secondary")}};
}

QJsonObject authJson(const QString &access, const QString &refresh,
                     const QJsonObject &user, qint64 expiresIn = 900)
{
    return {{QStringLiteral("access_token"), access},
            {QStringLiteral("refresh_token"), refresh},
            {QStringLiteral("expires_in"), expiresIn},
            {QStringLiteral("user"), user}};
}

QVariantMap publicCache(const QJsonObject &user)
{
    QVariantMap cached = user.toVariantMap();
    cached.insert(QStringLiteral("avatar_url"), QString());
    return cached;
}

std::optional<ApiResult> takeApiResult(QSignalSpy &spy, quint64 operationId,
                                       int timeoutMs = 6000)
{
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < timeoutMs) {
        for (int index = 0; index < spy.size(); ++index) {
            const QList<QVariant> &arguments = spy.at(index);
            if (arguments.size() != 2 || arguments.constFirst().toULongLong() != operationId)
                continue;
            const ApiResult result = qvariant_cast<ApiResult>(arguments.at(1));
            spy.removeAt(index);
            return result;
        }
        QTest::qWait(2);
    }
    return std::nullopt;
}

struct AuthFixture
{
    AuthFixture()
    {
        api.setDeviceId(QStringLiteral("loopback-device"));
        api.setAppVersion(QStringLiteral("1.0.0-test"));
    }

    ~AuthFixture()
    {
        if (session)
            session->shutdown();
        api.cancelAll();
    }

    void start()
    {
        api.setBaseUrl(server.origin().toString());
        session = std::make_unique<AuthSession>(&api);
    }

    AuthLoopbackServer server;
    ApiClient api;
    std::unique_ptr<AuthSession> session;
};

ApiResult signIn(AuthFixture &fixture, const QString &email = QStringLiteral("User@Example.com"))
{
    QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
    const quint64 operation = fixture.session->login(email, QStringLiteral("correct-horse-42"));
    if (operation == 0)
        return {};
    return takeApiResult(finished, operation).value_or(ApiResult{});
}

QString storedRefreshToken(SecureStore::ReadStatus *status = nullptr)
{
    return SecureStore::read(kRefreshKey, status);
}

QString secureDirectory()
{
    const QString base = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    return base.isEmpty() ? QString() : QDir(base).filePath(QStringLiteral("secure"));
}

QString secureFilePath(const QString &key)
{
    const QByteArray digest = QCryptographicHash::hash(key.toUtf8(), QCryptographicHash::Sha256).toHex();
    return QDir(secureDirectory()).filePath(QString::fromLatin1(digest) + QStringLiteral(".vault"));
}

bool isFileBackend()
{
    const QString backend = SecureStore::backendName();
    return backend == QLatin1String("windows-dpapi")
        || backend == QLatin1String("aes-256-gcm-vault");
}

bool writeTestFile(const QString &path, const QByteArray &contents)
{
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate))
        return false;
    const bool written = file.write(contents) == contents.size() && file.flush();
    file.close();
    return written && QFile::setPermissions(path, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
}

class SecureReadOutage final
{
public:
    SecureReadOutage()
        : m_directory(secureDirectory())
        , m_held(m_directory + QStringLiteral(".held-") + QUuid::createUuid().toString(QUuid::WithoutBraces))
    {
        if (m_directory.isEmpty() || !QDir().rename(m_directory, m_held))
            return;
        QFile blocker(m_directory);
        m_valid = blocker.open(QIODevice::WriteOnly);
        blocker.close();
    }

    ~SecureReadOutage()
    {
        QFile::remove(m_directory);
        if (!m_held.isEmpty())
            QDir().rename(m_held, m_directory);
    }

    bool isValid() const { return m_valid; }
    QString heldCredentialPath() const
    {
        return QDir(m_held).filePath(QFileInfo(secureFilePath(kRefreshKey)).fileName());
    }

private:
    QString m_directory;
    QString m_held;
    bool m_valid = false;
};

class AuthSessionIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void init()
    {
        SecureStore::remove(kRefreshKey);
        QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        settings.setFallbacksEnabled(false);
        settings.remove(kProfileKey);
        settings.sync();
        QSettings organizationSettings(QStringLiteral("OmegaMorph"), QString());
        organizationSettings.setFallbacksEnabled(false);
        organizationSettings.remove(kProfileKey);
        organizationSettings.sync();
    }

    void cleanup()
    {
        SecureStore::remove(kRefreshKey);
        QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        settings.setFallbacksEnabled(false);
        settings.remove(kProfileKey);
        settings.sync();
        QSettings organizationSettings(QStringLiteral("OmegaMorph"), QString());
        organizationSettings.setFallbacksEnabled(false);
        organizationSettings.remove(kProfileKey);
        organizationSettings.sync();
    }

    void registerLoginAndCachedProfile()
    {
        const QString accessRegister = opaqueToken(QStringLiteral("access-register"));
        const QString refreshRegister = opaqueToken(QStringLiteral("refresh-register"));
        const QString accessLogin = opaqueToken(QStringLiteral("access-login"));
        const QString refreshLogin = opaqueToken(QStringLiteral("refresh-login"));
        const QJsonObject registered = profileJson(QStringLiteral("user-1"),
                                                   QStringLiteral("user@example.com"),
                                                   QStringLiteral("Initial Name"), 20.0);
        QJsonObject serverProfile = registered;

        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == QStringLiteral("/api/v1/auth/register"))
                return AuthLoopbackResponse::json(authJson(accessRegister, refreshRegister, registered), 201);
            if (request.path == kLoginPath) {
                serverProfile = profileJson(QStringLiteral("user-1"), QStringLiteral("user@example.com"),
                                            QStringLiteral("Login Name"), 30.0);
                return AuthLoopbackResponse::json(authJson(accessLogin, refreshLogin, serverProfile));
            }
            if (request.path == kMePath) {
                QJsonObject updated = serverProfile;
                updated.insert(QStringLiteral("display_name"), QStringLiteral("Server Updated"));
                updated.insert(QStringLiteral("credit_balance"), 42.0);
                return AuthLoopbackResponse::json(updated);
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        QSignalSpy registeredSignal(fixture.session.get(), &AuthSession::registrationCompleted);
        QSignalSpy signedIn(fixture.session.get(), &AuthSession::signedIn);
        const quint64 registration = fixture.session->registerAccount(
            QStringLiteral(" User@Example.COM "), QStringLiteral("correct-horse-42"),
            QStringLiteral(" Initial Name "), true, QStringLiteral(" ref-code "));
        QVERIFY(registration != 0);
        const auto registrationResult = takeApiResult(finished, registration);
        QVERIFY(registrationResult.has_value());
        QVERIFY(registrationResult->ok);
        QCOMPARE(registrationResult->httpStatus, 201);
        QCOMPARE(registeredSignal.size(), 1);
        QCOMPARE(signedIn.size(), 1);
        QVERIFY(fixture.session->isAuthenticated());
        QCOMPARE(fixture.session->accessToken(), accessRegister);
        QCOMPARE(fixture.session->tokenProvider()(), accessRegister);
        QCOMPARE(storedRefreshToken(), refreshRegister);

        const auto registerRequests = fixture.server.requests(QStringLiteral("/api/v1/auth/register"));
        QCOMPARE(registerRequests.size(), 1);
        QCOMPARE(registerRequests.constFirst().body.value(QStringLiteral("email")).toString(),
                 QStringLiteral("user@example.com"));
        QCOMPARE(registerRequests.constFirst().body.value(QStringLiteral("display_name")).toString(),
                 QStringLiteral("Initial Name"));
        QCOMPARE(registerRequests.constFirst().body.value(QStringLiteral("referral_code")).toString(),
                 QStringLiteral("REF-CODE"));
        QVERIFY(registerRequests.constFirst().body.value(QStringLiteral("accepted_terms")).toBool());
        QCOMPARE(registerRequests.constFirst().body.value(QStringLiteral("device_id")).toString(),
                 QStringLiteral("loopback-device"));
        QCOMPARE(registerRequests.constFirst().header("x-frontend-id"), QByteArray("secondary"));
        QCOMPARE(registerRequests.constFirst().header("x-client-product"), QByteArray("secondary"));

        QTRY_COMPARE_WITH_TIMEOUT(fixture.session->displayName(), QStringLiteral("Server Updated"), 2000);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.session->creditBalance(), 42.0, 2000);
        QSettings cachedSettings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        cachedSettings.setFallbacksEnabled(false);
        QVariantMap cached = cachedSettings.value(kProfileKey).toMap();
        QCOMPARE(cached.size(), 9);
        QVERIFY(!cached.contains(QStringLiteral("access_token")));
        QVERIFY(!cached.contains(QStringLiteral("refresh_token")));
        QVERIFY(!cached.contains(QStringLiteral("password")));

        QSignalSpy loginCompleted(fixture.session.get(), &AuthSession::loginCompleted);
        const ApiResult login = signIn(fixture);
        QVERIFY(login.ok);
        QCOMPARE(loginCompleted.size(), 1);
        QCOMPARE(fixture.session->accessToken(), accessLogin);
        QCOMPARE(storedRefreshToken(), refreshLogin);
        const auto loginRequests = fixture.server.requests(kLoginPath);
        QCOMPARE(loginRequests.size(), 1);
        QCOMPARE(loginRequests.constFirst().body.value(QStringLiteral("email")).toString(),
                 QStringLiteral("user@example.com"));
        QCOMPARE(loginRequests.constFirst().body.value(QStringLiteral("device_id")).toString(),
                 QStringLiteral("loopback-device"));
        QTRY_COMPARE_WITH_TIMEOUT(fixture.session->displayName(), QStringLiteral("Server Updated"), 2000);

        const QStringList requiredProperties {
            QStringLiteral("ready"), QStringLiteral("authenticated"), QStringLiteral("busy"),
            QStringLiteral("loading"), QStringLiteral("restoring"), QStringLiteral("hasStoredSession"),
            QStringLiteral("errorMessage"), QStringLiteral("errorCode"), QStringLiteral("profile"),
            QStringLiteral("account"), QStringLiteral("userId"), QStringLiteral("email"),
            QStringLiteral("displayName"), QStringLiteral("avatarUrl"), QStringLiteral("tier"),
            QStringLiteral("plan"), QStringLiteral("creditBalance"), QStringLiteral("bonusBalance"),
            QStringLiteral("totalBalance")
        };
        for (const QString &property : requiredProperties)
            QVERIFY(AuthSession::staticMetaObject.indexOfProperty(property.toUtf8().constData()) >= 0);
        const QStringList requiredSignals {
            QStringLiteral("readyChanged()"), QStringLiteral("authenticatedChanged()"),
            QStringLiteral("busyChanged()"), QStringLiteral("restoringChanged()"),
            QStringLiteral("storedSessionChanged()"), QStringLiteral("errorChanged()"),
            QStringLiteral("profileChanged()"), QStringLiteral("signedIn()"),
            QStringLiteral("signedOut()"), QStringLiteral("sessionExpired()"),
            QStringLiteral("registrationCompleted()"), QStringLiteral("loginCompleted()"),
            QStringLiteral("refreshCompleted(bool)"), QStringLiteral("passwordResetRequested()"),
            QStringLiteral("passwordResetCompleted()"), QStringLiteral("logoutCompleted(bool)"),
            QStringLiteral("logoutAllCompleted(bool)")
        };
        for (const QString &signal : requiredSignals)
            QVERIFY(AuthSession::staticMetaObject.indexOfSignal(signal.toUtf8().constData()) >= 0);
        const QStringList requiredSlots {
            QStringLiteral("registerAccount(QString,QString,QString,bool,QString)"),
            QStringLiteral("login(QString,QString)"), QStringLiteral("restoreSession()"),
            QStringLiteral("refreshSession()"), QStringLiteral("requestPasswordReset(QString)"),
            QStringLiteral("resetPassword(QString,QString,QString)"), QStringLiteral("logout()"),
            QStringLiteral("logoutAll()"), QStringLiteral("clearError()"), QStringLiteral("shutdown()"),
            QStringLiteral("rejectTenantMismatch(QString)")
        };
        for (const QString &slot : requiredSlots)
            QVERIFY(AuthSession::staticMetaObject.indexOfSlot(slot.toUtf8().constData()) >= 0);
        const QStringList forbiddenProperties {
            QStringLiteral("accessToken"), QStringLiteral("refreshToken"),
            QStringLiteral("password"), QStringLiteral("tokenProvider"), QStringLiteral("tokenEpoch")
        };
        for (const QString &property : forbiddenProperties)
            QCOMPARE(AuthSession::staticMetaObject.indexOfProperty(property.toUtf8().constData()), -1);
        QCOMPARE(AuthSession::staticMetaObject.indexOfMethod("accessToken()"), -1);
        QCOMPARE(AuthSession::staticMetaObject.indexOfMethod("tokenProvider()"), -1);
    }

    void restoreUsesCacheAndRotates()
    {
        if (!SecureStore::isOsBacked())
            QSKIP("Automatic restore is deliberately closed without OS-backed storage");
        const QString oldRefresh = opaqueToken(QStringLiteral("stored-refresh"));
        const QString newAccess = opaqueToken(QStringLiteral("restored-access"));
        const QString newRefresh = opaqueToken(QStringLiteral("restored-refresh"));
        const QJsonObject cachedUser = profileJson(QStringLiteral("cached-user"),
                                                   QStringLiteral("cached@example.com"),
                                                   QStringLiteral("Cached Name"), 8.0);
        QVERIFY(SecureStore::write(kRefreshKey, oldRefresh));
        QVariantMap seededCache = publicCache(cachedUser);
        seededCache.insert(QStringLiteral("refresh_token"), oldRefresh);
        seededCache.insert(QStringLiteral("legacy_secret"), QStringLiteral("not-public"));
        QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        settings.setFallbacksEnabled(false);
        settings.setValue(kProfileKey, seededCache);
        settings.sync();

        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kRefreshPath) {
                AuthLoopbackResponse response = AuthLoopbackResponse::json(
                    authJson(newAccess, newRefresh, cachedUser));
                response.delayMs = 150;
                return response;
            }
            if (request.path == kMePath) {
                QJsonObject updated = cachedUser;
                updated.insert(QStringLiteral("display_name"), QStringLiteral("Reconciled Name"));
                return AuthLoopbackResponse::json(updated);
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QSignalSpy refreshed(fixture.session.get(), &AuthSession::refreshCompleted);
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isRestoring(), 1000);
        QCOMPARE(fixture.session->userId(), QStringLiteral("cached-user"));
        QCOMPARE(fixture.session->displayName(), QStringLiteral("Cached Name"));
        QVERIFY(!fixture.session->isAuthenticated());
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isAuthenticated(), 3000);
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 3000);
        QCOMPARE(refreshed.size(), 1);
        QVERIFY(refreshed.constFirst().constFirst().toBool());
        QCOMPARE(fixture.session->accessToken(), newAccess);
        QCOMPARE(storedRefreshToken(), newRefresh);
        const auto refreshRequests = fixture.server.requests(kRefreshPath);
        QCOMPARE(refreshRequests.size(), 1);
        QCOMPARE(refreshRequests.constFirst().body.value(QStringLiteral("refresh_token")).toString(), oldRefresh);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.session->displayName(), QStringLiteral("Reconciled Name"), 2000);

        QSettings cleanedSettings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        cleanedSettings.setFallbacksEnabled(false);
        const QVariantMap cleanedCache = cleanedSettings.value(kProfileKey).toMap();
        QCOMPARE(cleanedCache.size(), 9);
        QVERIFY(!cleanedCache.contains(QStringLiteral("refresh_token")));
        QVERIFY(!cleanedCache.contains(QStringLiteral("legacy_secret")));
    }

    void restoreIgnoresOrganizationFallbackProfile()
    {
        if (!SecureStore::isOsBacked())
            QSKIP("Automatic restore is deliberately closed without OS-backed storage");
        const QString oldRefresh = opaqueToken(QStringLiteral("fallback-stored-refresh"));
        const QString newAccess = opaqueToken(QStringLiteral("fallback-restored-access"));
        const QString newRefresh = opaqueToken(QStringLiteral("fallback-restored-refresh"));
        const QJsonObject fallbackUser = profileJson(QStringLiteral("fallback-user"),
                                                     QStringLiteral("fallback@example.com"),
                                                     QStringLiteral("Fallback User"), 999.0);
        const QJsonObject serverUser = profileJson(QStringLiteral("primary-user"),
                                                   QStringLiteral("primary@example.com"),
                                                   QStringLiteral("Primary User"), 11.0);
        QVERIFY(SecureStore::write(kRefreshKey, oldRefresh));
        QSettings primarySettings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        primarySettings.setFallbacksEnabled(false);
        primarySettings.remove(kProfileKey);
        primarySettings.sync();
        QSettings organizationSettings(QStringLiteral("OmegaMorph"), QString());
        organizationSettings.setFallbacksEnabled(false);
        QVERIFY(organizationSettings.fileName() != primarySettings.fileName());
        organizationSettings.setValue(kProfileKey, publicCache(fallbackUser));
        organizationSettings.sync();
        QCOMPARE(organizationSettings.status(), QSettings::NoError);

        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kRefreshPath) {
                AuthLoopbackResponse response = AuthLoopbackResponse::json(
                    authJson(newAccess, newRefresh, serverUser));
                response.delayMs = 250;
                return response;
            }
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(serverUser);
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isRestoring(), 1000);
        const QVariantMap profileDuringRestore = fixture.session->profile();
        const QString userDuringRestore = fixture.session->userId();

        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isAuthenticated(), 3000);
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 3000);
        QCOMPARE(fixture.session->accessToken(), newAccess);
        QCOMPARE(storedRefreshToken(), newRefresh);
        QCOMPARE(fixture.session->userId(), QStringLiteral("primary-user"));
        QVERIFY(profileDuringRestore.isEmpty());
        QVERIFY(userDuringRestore.isEmpty());

        primarySettings.sync();
        QCOMPARE(primarySettings.value(kProfileKey).toMap().value(QStringLiteral("id")).toString(),
                 QStringLiteral("primary-user"));
        organizationSettings.sync();
        QCOMPARE(organizationSettings.value(kProfileKey).toMap().value(QStringLiteral("id")).toString(),
                 QStringLiteral("fallback-user"));
    }

    void passwordResetLifecycle()
    {
        const QString access = opaqueToken(QStringLiteral("reset-access"));
        const QString refresh = opaqueToken(QStringLiteral("reset-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("reset-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Reset User"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            if (request.path == QStringLiteral("/api/v1/auth/password-reset-request")
                || request.path == QStringLiteral("/api/v1/auth/password-reset"))
                return AuthLoopbackResponse::json(QJsonObject{{QStringLiteral("ok"), true}});
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);

        QSignalSpy requested(fixture.session.get(), &AuthSession::passwordResetRequested);
        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        const quint64 requestOperation = fixture.session->requestPasswordReset(QStringLiteral(" User@Example.com "));
        QVERIFY(requestOperation != 0);
        const auto requestResult = takeApiResult(finished, requestOperation);
        QVERIFY(requestResult.has_value());
        QVERIFY(requestResult->ok);
        QCOMPARE(requested.size(), 1);
        const auto resetRequests = fixture.server.requests(QStringLiteral("/api/v1/auth/password-reset-request"));
        QCOMPARE(resetRequests.size(), 1);
        QCOMPARE(resetRequests.constFirst().body.value(QStringLiteral("email")).toString(),
                 QStringLiteral("user@example.com"));

        QSignalSpy completed(fixture.session.get(), &AuthSession::passwordResetCompleted);
        QSignalSpy signedOut(fixture.session.get(), &AuthSession::signedOut);
        const QString resetToken = opaqueToken(QStringLiteral("password-reset"));
        const quint64 completionOperation = fixture.session->resetPassword(
            resetToken, QStringLiteral("new-correct-horse-42"), QStringLiteral("USER@example.com"));
        QVERIFY(completionOperation != 0);
        const auto completionResult = takeApiResult(finished, completionOperation);
        QVERIFY(completionResult.has_value());
        QVERIFY(completionResult->ok);
        QCOMPARE(completed.size(), 1);
        QCOMPARE(signedOut.size(), 1);
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QVERIFY(fixture.session->profile().isEmpty());
        const auto completions = fixture.server.requests(QStringLiteral("/api/v1/auth/password-reset"));
        QCOMPARE(completions.size(), 1);
        QCOMPARE(completions.constFirst().body.value(QStringLiteral("token")).toString(), resetToken);
        QCOMPARE(completions.constFirst().body.value(QStringLiteral("email")).toString(),
                 QStringLiteral("user@example.com"));
    }

    void logoutClearsLocallyOnFailure()
    {
        const QString access = opaqueToken(QStringLiteral("logout-access"));
        const QString refresh = opaqueToken(QStringLiteral("logout-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("logout-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Logout User"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            if (request.path == QStringLiteral("/api/v1/auth/logout")) {
                AuthLoopbackResponse response = AuthLoopbackResponse::error(
                    503, QStringLiteral("internal"), QStringLiteral("unavailable"));
                response.delayMs = 100;
                return response;
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);

        QSignalSpy signedOut(fixture.session.get(), &AuthSession::signedOut);
        QSignalSpy completed(fixture.session.get(), &AuthSession::logoutCompleted);
        const quint64 operation = fixture.session->logout();
        QVERIFY(operation != 0);
        QCOMPARE(fixture.session->logout(), operation);
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        QVERIFY(fixture.session->profile().isEmpty());
        QCOMPARE(signedOut.size(), 1);
        QTRY_COMPARE_WITH_TIMEOUT(completed.size(), 1, 3000);
        QVERIFY(!completed.constFirst().constFirst().toBool());
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("logout_unconfirmed"));
        QCOMPARE(fixture.server.requestCount(QStringLiteral("/api/v1/auth/logout")), 1);
        const auto logoutRequests = fixture.server.requests(QStringLiteral("/api/v1/auth/logout"));
        QCOMPARE(logoutRequests.constFirst().body.value(QStringLiteral("refresh_token")).toString(), refresh);
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);

        QCOMPARE(fixture.session->logout(), quint64{0});
        QCOMPARE(completed.size(), 2);
        QCOMPARE(signedOut.size(), 1);
    }

    void logoutAllSingleFlightAndFailure()
    {
        const QString access = opaqueToken(QStringLiteral("logout-all-access"));
        const QString refresh = opaqueToken(QStringLiteral("logout-all-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("logout-all-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Logout All"));
        int attempts = 0;
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            if (request.path == QStringLiteral("/api/v1/auth/logout_all")) {
                ++attempts;
                if (attempts == 1) {
                    AuthLoopbackResponse response = AuthLoopbackResponse::error(
                        503, QStringLiteral("internal"), QStringLiteral("unavailable"));
                    response.delayMs = 75;
                    return response;
                }
                return AuthLoopbackResponse::json(QJsonObject{{QStringLiteral("ok"), true}});
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);

        QSignalSpy completed(fixture.session.get(), &AuthSession::logoutAllCompleted);
        const quint64 first = fixture.session->logoutAll();
        QVERIFY(first != 0);
        QCOMPARE(fixture.session->logoutAll(), first);
        QTRY_COMPARE_WITH_TIMEOUT(completed.size(), 1, 3000);
        QVERIFY(!completed.constFirst().constFirst().toBool());
        QVERIFY(fixture.session->isAuthenticated());
        QCOMPARE(fixture.session->accessToken(), access);
        QCOMPARE(storedRefreshToken(), refresh);
        QCOMPARE(attempts, 1);

        const quint64 second = fixture.session->logoutAll();
        QVERIFY(second != 0);
        QTRY_COMPARE_WITH_TIMEOUT(completed.size(), 2, 3000);
        QVERIFY(completed.at(1).constFirst().toBool());
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(storedRefreshToken().isEmpty());
        QCOMPARE(attempts, 2);
        const auto requests = fixture.server.requests(QStringLiteral("/api/v1/auth/logout_all"));
        QCOMPARE(requests.size(), 2);
        for (const auto &request : requests)
            QCOMPARE(request.header("authorization"), QByteArray("Bearer ") + access.toUtf8());
    }

    void refreshSingleFlightRotationAndProtectedContinuation()
    {
        const QString access1 = opaqueToken(QStringLiteral("access-one"));
        const QString refresh1 = opaqueToken(QStringLiteral("refresh-one"));
        const QString access2 = opaqueToken(QStringLiteral("access-two"));
        const QString refresh2 = opaqueToken(QStringLiteral("refresh-two"));
        const QString access3 = opaqueToken(QStringLiteral("access-three"));
        const QString refresh3 = opaqueToken(QStringLiteral("refresh-three"));
        const QJsonObject user = profileJson(QStringLiteral("rotation-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Rotation User"));
        int refreshes = 0;
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access1, refresh1, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            if (request.path == kRefreshPath) {
                ++refreshes;
                AuthLoopbackResponse response = refreshes == 1
                    ? AuthLoopbackResponse::json(authJson(access2, refresh2, user))
                    : AuthLoopbackResponse::json(authJson(access3, refresh3, user));
                if (refreshes == 1)
                    response.delayMs = 150;
                return response;
            }
            if (request.path == QStringLiteral("/api/v1/credits/balance")) {
                if (request.header("authorization") == QByteArray("Bearer ") + access1.toUtf8())
                    return AuthLoopbackResponse::error(401, QStringLiteral("unauthorized"),
                                                       QStringLiteral("expired"));
                if (request.header("authorization") == QByteArray("Bearer ") + access2.toUtf8())
                    return AuthLoopbackResponse::json(QJsonObject{{QStringLiteral("credit_balance"), 42.0}});
                return AuthLoopbackResponse::error(403, QStringLiteral("forbidden"), QStringLiteral("wrong token"));
            }
            if (request.path == QStringLiteral("/api/v1/credits/ledger")) {
                if (request.header("authorization") == QByteArray("Bearer ") + access1.toUtf8())
                    return AuthLoopbackResponse::error(401, QStringLiteral("unauthorized"),
                                                       QStringLiteral("expired"));
                if (request.header("authorization") == QByteArray("Bearer ") + access2.toUtf8())
                    return AuthLoopbackResponse::json(QJsonArray{});
                return AuthLoopbackResponse::error(403, QStringLiteral("forbidden"), QStringLiteral("wrong token"));
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kMePath), 1, 2000);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        QSignalSpy refreshed(fixture.session.get(), &AuthSession::refreshCompleted);
        const quint64 balance = fixture.api.fetchCreditsBalance();
        const quint64 ledger = fixture.api.fetchCreditLedger();
        const quint64 manualRefresh = fixture.session->refreshSession();
        QVERIFY(manualRefresh != 0);
        QCOMPARE(fixture.session->refreshSession(), manualRefresh);
        QCOMPARE(fixture.session->refreshSession(), manualRefresh);
        QTRY_COMPARE_WITH_TIMEOUT(refreshes, 1, 2000);
        QTRY_COMPARE_WITH_TIMEOUT(refreshed.size(), 1, 4000);
        QVERIFY(refreshed.constFirst().constFirst().toBool());
        const auto balanceResult = takeApiResult(finished, balance);
        const auto ledgerResult = takeApiResult(finished, ledger);
        QVERIFY(balanceResult.has_value());
        QVERIFY(ledgerResult.has_value());
        QVERIFY(balanceResult->ok);
        QVERIFY(ledgerResult->ok);
        QCOMPARE(refreshes, 1);
        QCOMPARE(fixture.session->accessToken(), access2);
        QCOMPARE(storedRefreshToken(), refresh2);
        QCOMPARE(fixture.server.requestCount(QStringLiteral("/api/v1/credits/balance")), 2);
        QCOMPARE(fixture.server.requestCount(QStringLiteral("/api/v1/credits/ledger")), 2);
        const auto balanceRequests = fixture.server.requests(QStringLiteral("/api/v1/credits/balance"));
        QCOMPARE(balanceRequests.at(0).header("authorization"), QByteArray("Bearer ") + access1.toUtf8());
        QCOMPARE(balanceRequests.at(1).header("authorization"), QByteArray("Bearer ") + access2.toUtf8());

        const quint64 secondRefresh = fixture.session->refreshSession();
        QVERIFY(secondRefresh != 0);
        QCOMPARE(fixture.session->refreshSession(), secondRefresh);
        QTRY_COMPARE_WITH_TIMEOUT(refreshed.size(), 2, 3000);
        QVERIFY(refreshed.at(1).constFirst().toBool());
        QCOMPARE(refreshes, 2);
        QCOMPARE(fixture.session->accessToken(), access3);
        QCOMPARE(storedRefreshToken(), refresh3);
        const auto refreshRequests = fixture.server.requests(kRefreshPath);
        QCOMPARE(refreshRequests.size(), 2);
        QCOMPARE(refreshRequests.at(0).body.value(QStringLiteral("refresh_token")).toString(), refresh1);
        QCOMPARE(refreshRequests.at(1).body.value(QStringLiteral("refresh_token")).toString(), refresh2);
    }

    void expiryDrivesAutomaticRefresh()
    {
        const QString access1 = opaqueToken(QStringLiteral("expiring-access"));
        const QString refresh1 = opaqueToken(QStringLiteral("expiring-refresh"));
        const QString access2 = opaqueToken(QStringLiteral("expiry-renewed-access"));
        const QString refresh2 = opaqueToken(QStringLiteral("expiry-renewed-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("expiry-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Expiry User"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access1, refresh1, user, 1));
            if (request.path == kRefreshPath)
                return AuthLoopbackResponse::json(authJson(access2, refresh2, user, 900));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QSignalSpy refreshed(fixture.session.get(), &AuthSession::refreshCompleted);
        QVERIFY(signIn(fixture).ok);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kRefreshPath), 1, 4000);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.session->accessToken(), access2, 3000);
        QTRY_COMPARE_WITH_TIMEOUT(refreshed.size(), 1, 3000);
        QVERIFY(refreshed.constFirst().constFirst().toBool());
        QCOMPARE(storedRefreshToken(), refresh2);
        QVERIFY(fixture.session->isAuthenticated());
    }

    void ambiguousRefreshFailureIsTerminal()
    {
        const QString access = opaqueToken(QStringLiteral("failure-access"));
        const QString refresh = opaqueToken(QStringLiteral("failure-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("failure-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Failure User"), 19.0);
        const QString jwt = QStringLiteral("eyJ") + opaqueToken(QStringLiteral("jwt-header")).left(8)
            + QLatin1Char('.') + opaqueToken(QStringLiteral("jwt-payload"))
            + QLatin1Char('.') + opaqueToken(QStringLiteral("jwt-signature"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            if (request.path == QStringLiteral("/api/v1/credits/balance")) {
                if (request.header("authorization") == QByteArray("Bearer ") + access.toUtf8())
                    return AuthLoopbackResponse::error(401, QStringLiteral("unauthorized"),
                                                       QStringLiteral("expired"));
                return AuthLoopbackResponse::json(QJsonObject{{QStringLiteral("credit_balance"), 19.0}});
            }
            if (request.path == kRefreshPath) {
                AuthLoopbackResponse response = AuthLoopbackResponse::error(
                    418, QStringLiteral("bad code"),
                    QStringLiteral("refresh_token=%1 Bearer %2 password=hunter2 token=%3 jwt=%4")
                        .arg(refresh, access, refresh, jwt));
                response.headers.insert(QByteArray("Retry-After"), QByteArray("5"));
                return response;
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        QSignalSpy refreshed(fixture.session.get(), &AuthSession::refreshCompleted);
        QSignalSpy expired(fixture.session.get(), &AuthSession::sessionExpired);
        const quint64 balance = fixture.api.fetchCreditsBalance();
        QTRY_COMPARE_WITH_TIMEOUT(refreshed.size(), 1, 4000);
        QVERIFY(!refreshed.constFirst().constFirst().toBool());
        const auto protectedResult = takeApiResult(finished, balance);
        QVERIFY(protectedResult.has_value());
        QVERIFY(!protectedResult->ok);
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        QVERIFY(fixture.session->profile().isEmpty());
        QCOMPARE(expired.size(), 1);
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("request_failed"));
        const QString safeError = fixture.session->errorMessage();
        QVERIFY(!safeError.contains(access));
        QVERIFY(!safeError.contains(refresh));
        QVERIFY(!safeError.contains(jwt));
        QVERIFY(!safeError.contains(QStringLiteral("hunter2")));
        QVERIFY(!safeError.contains(QLatin1Char('\n')));
        QVERIFY(!safeError.contains(QLatin1Char('\r')));
        QVERIFY(safeError.size() <= 512);
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QVERIFY(!fixture.session->errorMessage().contains(refresh));

        QCOMPARE(fixture.session->refreshSession(), quint64{0});
        QVERIFY(storedRefreshToken().isEmpty());
        // The server advertised Retry-After: 5. Waiting past that window
        // proves the ambiguous failure never schedules a replay of the old
        // refresh token.
        QTest::qWait(5600);
        QCOMPARE(fixture.server.requestCount(kRefreshPath), 1);
        QVERIFY(storedRefreshToken().isEmpty());
    }

    void definitiveRefreshRejectionIsTerminal()
    {
        const QString access = opaqueToken(QStringLiteral("rejected-access"));
        const QString refresh = opaqueToken(QStringLiteral("rejected-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("rejected-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Rejected User"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            if (request.path == QStringLiteral("/api/v1/credits/balance"))
                return AuthLoopbackResponse::error(401, QStringLiteral("unauthorized"),
                                                   QStringLiteral("expired"));
            if (request.path == kRefreshPath)
                return AuthLoopbackResponse::error(401, QStringLiteral("refresh_revoked"),
                                                   QStringLiteral("refresh token revoked"));
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        QSignalSpy refreshed(fixture.session.get(), &AuthSession::refreshCompleted);
        QSignalSpy expired(fixture.session.get(), &AuthSession::sessionExpired);
        const quint64 balance = fixture.api.fetchCreditsBalance();
        QTRY_COMPARE_WITH_TIMEOUT(refreshed.size(), 1, 4000);
        QVERIFY(!refreshed.constFirst().constFirst().toBool());
        const auto protectedResult = takeApiResult(finished, balance);
        QVERIFY(protectedResult.has_value());
        QVERIFY(!protectedResult->ok);
        QCOMPARE(expired.size(), 1);
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QTest::qWait(400);
        QCOMPARE(fixture.server.requestCount(kRefreshPath), 1);
    }

    void staleCredentialRefreshAndProfileResponses()
    {
        const QString access1 = opaqueToken(QStringLiteral("stale-access-one"));
        const QString refresh1 = opaqueToken(QStringLiteral("stale-refresh-one"));
        const QString access2 = opaqueToken(QStringLiteral("current-access-two"));
        const QString refresh2 = opaqueToken(QStringLiteral("current-refresh-two"));
        const QString staleAccess = opaqueToken(QStringLiteral("stale-refresh-access"));
        const QString staleRefresh = opaqueToken(QStringLiteral("stale-refresh-token"));
        const QString access3 = opaqueToken(QStringLiteral("current-access-three"));
        const QString refresh3 = opaqueToken(QStringLiteral("current-refresh-three"));
        const QString access4 = opaqueToken(QStringLiteral("current-access-four"));
        const QString refresh4 = opaqueToken(QStringLiteral("current-refresh-four"));
        const QJsonObject user1 = profileJson(QStringLiteral("old-user"), QStringLiteral("old@example.com"),
                                              QStringLiteral("Old User"));
        const QJsonObject user2 = profileJson(QStringLiteral("current-user-2"), QStringLiteral("two@example.com"),
                                              QStringLiteral("Current Two"));
        const QJsonObject user3 = profileJson(QStringLiteral("current-user-3"), QStringLiteral("three@example.com"),
                                              QStringLiteral("Current Three"));
        const QJsonObject user4 = profileJson(QStringLiteral("current-user-4"), QStringLiteral("four@example.com"),
                                              QStringLiteral("Current Four"));
        int logins = 0;
        bool holdProfile = false;
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath) {
                ++logins;
                const QJsonObject responseUser = logins == 1 ? user1 : (logins == 2 ? user2 : (logins == 3 ? user3 : user4));
                const QString responseAccess = logins == 1 ? access1 : (logins == 2 ? access2 : (logins == 3 ? access3 : access4));
                const QString responseRefresh = logins == 1 ? refresh1 : (logins == 2 ? refresh2 : (logins == 3 ? refresh3 : refresh4));
                AuthLoopbackResponse response = AuthLoopbackResponse::json(
                    authJson(responseAccess, responseRefresh, responseUser));
                if (logins == 1)
                    response.delayMs = 200;
                return response;
            }
            if (request.path == kRefreshPath) {
                AuthLoopbackResponse response = AuthLoopbackResponse::json(
                    authJson(staleAccess, staleRefresh, user1));
                response.delayMs = 200;
                return response;
            }
            if (request.path == kMePath) {
                QJsonObject responseUser = logins == 2 ? user2 : (logins == 3 ? user3 : user4);
                AuthLoopbackResponse response = AuthLoopbackResponse::json(responseUser);
                if (holdProfile) {
                    holdProfile = false;
                    response.delayMs = 200;
                }
                return response;
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);

        QSignalSpy firstFinished(&fixture.api, &ApiClient::requestFinished);
        const quint64 oldLogin = fixture.session->login(QStringLiteral("old@example.com"),
                                                        QStringLiteral("correct-horse-42"));
        QVERIFY(oldLogin != 0);
        QTRY_COMPARE_WITH_TIMEOUT(logins, 1, 2000);
        QSignalSpy pendingSignedOut(fixture.session.get(), &AuthSession::signedOut);
        QCOMPARE(fixture.session->logout(), quint64{0});
        QCOMPARE(pendingSignedOut.size(), 1);
        const auto cancelled = takeApiResult(firstFinished, oldLogin);
        QVERIFY(cancelled.has_value());
        QVERIFY(cancelled->cancelled);

        const ApiResult second = signIn(fixture, QStringLiteral("two@example.com"));
        QVERIFY(second.ok);
        QCOMPARE(fixture.session->userId(), QStringLiteral("current-user-2"));
        QTest::qWait(300);
        QCOMPARE(fixture.session->userId(), QStringLiteral("current-user-2"));
        QCOMPARE(fixture.session->accessToken(), access2);
        QCOMPARE(storedRefreshToken(), refresh2);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kMePath), 1, 2000);

        const quint64 staleRefreshOperation = fixture.session->refreshSession();
        QVERIFY(staleRefreshOperation != 0);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kRefreshPath), 1, 2000);
        holdProfile = true;
        const ApiResult third = signIn(fixture, QStringLiteral("three@example.com"));
        QVERIFY(third.ok);
        QCOMPARE(fixture.session->userId(), QStringLiteral("current-user-3"));
        QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kMePath), 2, 2000);
        const ApiResult fourth = signIn(fixture, QStringLiteral("four@example.com"));
        QVERIFY(fourth.ok);
        QCOMPARE(fixture.session->userId(), QStringLiteral("current-user-4"));
        QTest::qWait(350);
        QCOMPARE(fixture.session->userId(), QStringLiteral("current-user-4"));
        QCOMPARE(fixture.session->accessToken(), access4);
        QCOMPARE(storedRefreshToken(), refresh4);
        QVERIFY(fixture.session->errorMessage().isEmpty());
    }

    void refreshedProfileCannotSwitchIdentity()
    {
        const QString access1 = opaqueToken(QStringLiteral("identity-access-one"));
        const QString refresh1 = opaqueToken(QStringLiteral("identity-refresh-one"));
        const QString access2 = opaqueToken(QStringLiteral("identity-access-two"));
        const QString refresh2 = opaqueToken(QStringLiteral("identity-refresh-two"));
        const QJsonObject user1 = profileJson(QStringLiteral("identity-one"),
                                              QStringLiteral("one@example.com"),
                                              QStringLiteral("Identity One"));
        const QJsonObject user2 = profileJson(QStringLiteral("identity-two"),
                                              QStringLiteral("two@example.com"),
                                              QStringLiteral("Identity Two"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access1, refresh1, user1));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user2);
            if (request.path == kRefreshPath)
                return AuthLoopbackResponse::json(authJson(access2, refresh2, user2));
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.session->errorCode(), QStringLiteral("invalid_response"), 2000);
        QCOMPARE(fixture.session->userId(), QStringLiteral("identity-one"));
        QCOMPARE(fixture.session->accessToken(), access1);
        QCOMPARE(storedRefreshToken(), refresh1);
        QVERIFY(fixture.session->isAuthenticated());

        QSignalSpy refreshed(fixture.session.get(), &AuthSession::refreshCompleted);
        const quint64 operation = fixture.session->refreshSession();
        QVERIFY(operation != 0);
        QTRY_COMPARE_WITH_TIMEOUT(refreshed.size(), 1, 3000);
        QVERIFY(!refreshed.constFirst().constFirst().toBool());
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        QVERIFY(fixture.session->userId().isEmpty());
        QVERIFY(fixture.session->profile().isEmpty());
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("invalid_response"));
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QTest::qWait(400);
        QCOMPARE(fixture.server.requestCount(kRefreshPath), 1);
    }

    void secureReadOutageOffersRetryAndRecovers()
    {
        if (!SecureStore::isOsBacked() || !isFileBackend())
            QSKIP("This native-outage case requires an OS-backed file vault backend");

        const QString oldRefresh = opaqueToken(QStringLiteral("outage-old-refresh"));
        const QString restoredAccess = opaqueToken(QStringLiteral("outage-restored-access"));
        const QString restoredRefresh = opaqueToken(QStringLiteral("outage-restored-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("outage-user"),
                                             QStringLiteral("outage@example.com"),
                                             QStringLiteral("Outage User"));
        QVERIFY(SecureStore::write(kRefreshKey, oldRefresh));
        QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        settings.setFallbacksEnabled(false);
        settings.setValue(kProfileKey, publicCache(user));
        settings.sync();

        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kRefreshPath)
                return AuthLoopbackResponse::json(authJson(restoredAccess, restoredRefresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });

        bool retryOffered = false;
        bool credentialSurvived = false;
        {
            SecureReadOutage outage;
            QVERIFY(outage.isValid());
            fixture.start();
            QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
            QCOMPARE(fixture.session->errorCode(), QStringLiteral("storage_unavailable"));
            QVERIFY(!fixture.session->isAuthenticated());
            retryOffered = fixture.session->hasStoredSession();
            credentialSurvived = QFileInfo::exists(outage.heldCredentialPath());
            QCOMPARE(fixture.server.requestCount(kRefreshPath), 0);
        }

        QVERIFY(credentialSurvived);
        // AuthPage exposes its retry action only while hasStoredSession is true.
        QVERIFY(retryOffered);
        QCOMPARE(storedRefreshToken(), oldRefresh);
        QSignalSpy refreshed(fixture.session.get(), &AuthSession::refreshCompleted);
        const quint64 restore = fixture.session->restoreSession();
        QVERIFY(restore != 0);
        QTRY_COMPARE_WITH_TIMEOUT(refreshed.size(), 1, 3000);
        QVERIFY(refreshed.constFirst().constFirst().toBool());
        QVERIFY(fixture.session->isAuthenticated());
        QCOMPARE(fixture.session->accessToken(), restoredAccess);
        QCOMPARE(storedRefreshToken(), restoredRefresh);
        const auto requests = fixture.server.requests(kRefreshPath);
        QCOMPARE(requests.size(), 1);
        QCOMPARE(requests.constFirst().body.value(QStringLiteral("refresh_token")).toString(), oldRefresh);
    }

    void failedCredentialWriteClearsStoredSession()
    {
        if (!SecureStore::isOsBacked() || !isFileBackend())
            QSKIP("This native-write-outage case requires an OS-backed file vault backend");

        const QString previousRefresh = opaqueToken(QStringLiteral("write-outage-previous-refresh"));
        const QString loginAccess = opaqueToken(QStringLiteral("write-outage-login-access"));
        const QString loginRefresh = opaqueToken(QStringLiteral("write-outage-login-refresh"));
        const QString restoredAccess = opaqueToken(QStringLiteral("write-outage-restored-access"));
        const QString restoredRefresh = opaqueToken(QStringLiteral("write-outage-restored-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("write-outage-user"),
                                             QStringLiteral("write-outage@example.com"),
                                             QStringLiteral("Write Outage User"));
        const QByteArray originalDataHome = qgetenv("XDG_DATA_HOME");
        const auto restoreDataHome = qScopeGuard([originalDataHome] {
            qputenv("XDG_DATA_HOME", originalDataHome);
        });
        const QString destinationSecure = secureDirectory();
        QTemporaryDir seedRoot;
        QVERIFY(seedRoot.isValid());
        qputenv("XDG_DATA_HOME", QDir(seedRoot.path()).filePath(QStringLiteral("data")).toUtf8());
        QVERIFY(SecureStore::write(kRefreshKey, previousRefresh));

        QByteArray masterKey;
        QByteArray encryptedCredential;
        {
            QFile keyFile(QDir(secureDirectory()).filePath(QStringLiteral("install.key")));
            QFile credentialFile(secureFilePath(kRefreshKey));
            QVERIFY(keyFile.open(QIODevice::ReadOnly));
            QVERIFY(credentialFile.open(QIODevice::ReadOnly));
            masterKey = keyFile.readAll();
            encryptedCredential = credentialFile.readAll();
        }
        QCOMPARE(masterKey.size(), 32);
        QVERIFY(!encryptedCredential.isEmpty());
        qputenv("XDG_DATA_HOME", originalDataHome);
        QVERIFY(QDir().mkpath(destinationSecure));
        const QString destinationKey = QDir(destinationSecure).filePath(QStringLiteral("install.key"));
        const QString destinationCredential = QDir(destinationSecure).filePath(
            QFileInfo(secureFilePath(kRefreshKey)).fileName());
        QVERIFY(writeTestFile(destinationKey, masterKey));
        QVERIFY(writeTestFile(destinationCredential, encryptedCredential));

        // A bad install key makes authenticated writes fail while deletion still
        // succeeds. This models a temporary vault/crypto outage without making
        // the directory itself read-only.
        QVERIFY(writeTestFile(destinationKey, QByteArray("invalid")));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(loginAccess, loginRefresh, user));
            if (request.path == kRefreshPath)
                return AuthLoopbackResponse::json(authJson(restoredAccess, restoredRefresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("storage_unavailable"));
        QVERIFY(signIn(fixture).ok);
        QVERIFY(fixture.session->isAuthenticated());
        QCOMPARE(fixture.session->accessToken(), loginAccess);
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("session_not_persisted"));
        const bool previousCredentialRetained = QFileInfo::exists(destinationCredential);

        // Restore crypto access before asserting so a failure cannot leave the
        // shared test vault unusable for cleanup or later cases.
        QVERIFY(writeTestFile(destinationKey, masterKey));
        QVERIFY(!previousCredentialRetained);
        SecureStore::ReadStatus withdrawStatus = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&withdrawStatus).isEmpty());
        QCOMPARE(withdrawStatus, SecureStore::ReadStatus::NotFound);

        fixture.session->shutdown();
        fixture.session = std::make_unique<AuthSession>(&fixture.api);
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QCOMPARE(fixture.server.requestCount(kRefreshPath), 0);
        QVERIFY(signIn(fixture).ok);
        QVERIFY(fixture.session->isAuthenticated());
        QCOMPARE(storedRefreshToken(), loginRefresh);
    }

    void credentialFailuresNeverEchoPasswords()
    {
        const QString loginPassword = QStringLiteral("login-password-DoNotEcho-42");
        const QString registrationPassword = QStringLiteral("registration-password-DoNotEcho-42");
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath) {
                return AuthLoopbackResponse::error(
                    422, QStringLiteral("credential_rejected"),
                    QStringLiteral("Rejected credentials: %1").arg(loginPassword));
            }
            if (request.path == QStringLiteral("/api/v1/auth/register")) {
                return AuthLoopbackResponse::error(
                    422, QStringLiteral("credential_rejected"),
                    QStringLiteral("Rejected credentials: %1").arg(registrationPassword));
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);

        const quint64 login = fixture.session->login(QStringLiteral("user@example.com"), loginPassword);
        QVERIFY(login != 0);
        const auto loginResult = takeApiResult(finished, login);
        QVERIFY(loginResult.has_value());
        QVERIFY(!loginResult->ok);
        const bool loginErrorSafe = fixture.session->errorCode() == QStringLiteral("request_failed")
            && !fixture.session->errorMessage().contains(loginPassword)
            && !fixture.session->errorCode().contains(loginPassword);
        QVERIFY(!fixture.session->isBusy());

        const quint64 registration = fixture.session->registerAccount(
            QStringLiteral("user@example.com"), registrationPassword,
            QStringLiteral("Safe Name"), true);
        QVERIFY(registration != 0);
        const auto registrationResult = takeApiResult(finished, registration);
        QVERIFY(registrationResult.has_value());
        QVERIFY(!registrationResult->ok);
        const bool registrationErrorSafe = fixture.session->errorCode() == QStringLiteral("request_failed")
            && !fixture.session->errorMessage().contains(registrationPassword)
            && !fixture.session->errorCode().contains(registrationPassword);
        QVERIFY(!fixture.session->isBusy());

        QVERIFY(loginErrorSafe);
        QVERIFY(registrationErrorSafe);
    }

    void profileChangedShutdownCannotCommitCredential()
    {
        const QString access = opaqueToken(QStringLiteral("reentrant-shutdown-access"));
        const QString refresh = opaqueToken(QStringLiteral("reentrant-shutdown-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("shutdown-profile-user"),
                                             QStringLiteral("shutdown-profile@example.com"),
                                             QStringLiteral("Shutdown Profile"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        QSignalSpy signedIn(fixture.session.get(), &AuthSession::signedIn);
        QSignalSpy loginCompleted(fixture.session.get(), &AuthSession::loginCompleted);
        bool shutdownCalled = false;
        connect(fixture.session.get(), &AuthSession::profileChanged, fixture.session.get(), [&] {
            if (shutdownCalled || fixture.session->profile().isEmpty())
                return;
            shutdownCalled = true;
            fixture.session->shutdown();
        });
        const quint64 operation = fixture.session->login(QStringLiteral("shutdown-profile@example.com"),
                                                        QStringLiteral("correct-horse-42"));
        QVERIFY(operation != 0);
        const auto result = takeApiResult(finished, operation);
        QVERIFY(result.has_value());
        QVERIFY(result->ok);
        QVERIFY(shutdownCalled);
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        QVERIFY(fixture.session->tokenProvider()().isEmpty());
        QVERIFY(!fixture.api.hasBearerToken());
        QVERIFY(!fixture.session->hasStoredSession());
        QCOMPARE(signedIn.size(), 0);
        QCOMPARE(loginCompleted.size(), 0);
        QCOMPARE(fixture.server.requestCount(kMePath), 0);
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QTest::qWait(75);
        QVERIFY(fixture.session->accessToken().isEmpty());
        QVERIFY(storedRefreshToken().isEmpty());
        QCOMPARE(signedIn.size(), 0);
        QCOMPARE(loginCompleted.size(), 0);
    }

    void profileChangedLogoutSupersedesCredentialCommit()
    {
        const QString access = opaqueToken(QStringLiteral("reentrant-logout-access"));
        const QString refresh = opaqueToken(QStringLiteral("reentrant-logout-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("logout-profile-user"),
                                             QStringLiteral("logout-profile@example.com"),
                                             QStringLiteral("Logout Profile"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        QSignalSpy signedIn(fixture.session.get(), &AuthSession::signedIn);
        QSignalSpy loginCompleted(fixture.session.get(), &AuthSession::loginCompleted);
        QSignalSpy logoutCompleted(fixture.session.get(), &AuthSession::logoutCompleted);
        bool logoutCalled = false;
        connect(fixture.session.get(), &AuthSession::profileChanged, fixture.session.get(), [&] {
            if (logoutCalled || fixture.session->profile().isEmpty())
                return;
            logoutCalled = true;
            QCOMPARE(fixture.session->logout(), quint64{0});
        });
        const quint64 operation = fixture.session->login(QStringLiteral("logout-profile@example.com"),
                                                        QStringLiteral("correct-horse-42"));
        QVERIFY(operation != 0);
        const auto result = takeApiResult(finished, operation);
        QVERIFY(result.has_value());
        QVERIFY(result->ok);
        QVERIFY(logoutCalled);
        QCOMPARE(logoutCompleted.size(), 1);
        QVERIFY(!logoutCompleted.constFirst().constFirst().toBool());
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        QVERIFY(fixture.session->tokenProvider()().isEmpty());
        QVERIFY(!fixture.api.hasBearerToken());
        QCOMPARE(signedIn.size(), 0);
        QCOMPARE(loginCompleted.size(), 0);
        QCOMPARE(fixture.server.requestCount(kMePath), 0);
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QTest::qWait(75);
        QVERIFY(fixture.session->accessToken().isEmpty());
        QCOMPARE(signedIn.size(), 0);
        QCOMPARE(loginCompleted.size(), 0);
    }

    void profileChangedNewerLoginSupersedesOlderCredential()
    {
        const QString oldAccess = opaqueToken(QStringLiteral("reentrant-old-access"));
        const QString oldRefresh = opaqueToken(QStringLiteral("reentrant-old-refresh"));
        const QString newAccess = opaqueToken(QStringLiteral("reentrant-new-access"));
        const QString newRefresh = opaqueToken(QStringLiteral("reentrant-new-refresh"));
        const QJsonObject oldUser = profileJson(QStringLiteral("old-profile-user"),
                                                QStringLiteral("one@example.com"),
                                                QStringLiteral("Old Profile"));
        const QJsonObject newUser = profileJson(QStringLiteral("new-profile-user"),
                                                QStringLiteral("two@example.com"),
                                                QStringLiteral("New Profile"));
        int logins = 0;
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath) {
                ++logins;
                return AuthLoopbackResponse::json(logins == 1
                    ? authJson(oldAccess, oldRefresh, oldUser)
                    : authJson(newAccess, newRefresh, newUser));
            }
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(newUser);
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        QSignalSpy signedIn(fixture.session.get(), &AuthSession::signedIn);
        QSignalSpy loginCompleted(fixture.session.get(), &AuthSession::loginCompleted);
        bool newerLoginStarted = false;
        quint64 newerOperation = 0;
        connect(fixture.session.get(), &AuthSession::profileChanged, fixture.session.get(), [&] {
            if (newerLoginStarted || fixture.session->profile().isEmpty())
                return;
            newerLoginStarted = true;
            newerOperation = fixture.session->login(QStringLiteral("two@example.com"),
                                                    QStringLiteral("correct-horse-42"));
        });
        const quint64 olderOperation = fixture.session->login(QStringLiteral("one@example.com"),
                                                             QStringLiteral("correct-horse-42"));
        QVERIFY(olderOperation != 0);
        const auto oldResult = takeApiResult(finished, olderOperation);
        QVERIFY(oldResult.has_value());
        QVERIFY(oldResult->ok);
        QVERIFY(newerLoginStarted);
        QVERIFY(newerOperation != 0);
        QVERIFY(newerOperation != olderOperation);
        const auto newResult = takeApiResult(finished, newerOperation);
        QVERIFY(newResult.has_value());
        QVERIFY(newResult->ok);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kMePath), 1, 2000);
        QCOMPARE(logins, 2);
        QCOMPARE(signedIn.size(), 1);
        QCOMPARE(loginCompleted.size(), 1);
        QVERIFY(fixture.session->isAuthenticated());
        QCOMPARE(fixture.session->userId(), QStringLiteral("new-profile-user"));
        QCOMPARE(fixture.session->accessToken(), newAccess);
        QCOMPARE(fixture.session->tokenProvider()(), newAccess);
        QCOMPARE(storedRefreshToken(), newRefresh);
        const auto loginRequests = fixture.server.requests(kLoginPath);
        QCOMPARE(loginRequests.size(), 2);
        QCOMPARE(loginRequests.at(0).body.value(QStringLiteral("email")).toString(),
                 QStringLiteral("one@example.com"));
        QCOMPARE(loginRequests.at(1).body.value(QStringLiteral("email")).toString(),
                 QStringLiteral("two@example.com"));
        QTest::qWait(75);
        QCOMPARE(fixture.session->userId(), QStringLiteral("new-profile-user"));
        QCOMPARE(fixture.session->accessToken(), newAccess);
        QCOMPARE(storedRefreshToken(), newRefresh);
        QCOMPARE(signedIn.size(), 1);
        QCOMPARE(loginCompleted.size(), 1);
    }

    void shutdownIsIdempotentAndReleasesProtectedCalls()
    {
        const QString access = opaqueToken(QStringLiteral("shutdown-access"));
        const QString refresh = opaqueToken(QStringLiteral("shutdown-refresh"));
        const QString lateAccess = opaqueToken(QStringLiteral("late-access"));
        const QString lateRefresh = opaqueToken(QStringLiteral("late-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("shutdown-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Shutdown User"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            if (request.path == QStringLiteral("/api/v1/credits/balance")) {
                if (request.header("authorization") == QByteArray("Bearer ") + access.toUtf8())
                    return AuthLoopbackResponse::error(401, QStringLiteral("unauthorized"),
                                                       QStringLiteral("expired"));
                return AuthLoopbackResponse::json(QJsonObject{{QStringLiteral("credit_balance"), 7.0}});
            }
            if (request.path == kRefreshPath) {
                AuthLoopbackResponse response = AuthLoopbackResponse::json(
                    authJson(lateAccess, lateRefresh, user));
                response.delayMs = 1000;
                return response;
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        const quint64 balance = fixture.api.fetchCreditsBalance();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->refreshInFlight(), 2000);
        QVERIFY(fixture.api.refreshPending());
        fixture.session->shutdown();
        fixture.session->shutdown();
        QVERIFY(!fixture.session->isBusy());
        QVERIFY(!fixture.session->isRestoring());
        QVERIFY(!fixture.session->refreshInFlight());
        QVERIFY(!fixture.api.refreshPending());
        QVERIFY(!fixture.api.hasBearerToken());
        QVERIFY(fixture.session->accessToken().isEmpty());
        QVERIFY(fixture.session->tokenProvider()().isEmpty());
        QCOMPARE(storedRefreshToken(), lateRefresh);
        QVERIFY(!fixture.session->profile().isEmpty());
        const auto protectedResult = takeApiResult(finished, balance);
        QVERIFY(protectedResult.has_value());
        // The drained rotation can let the protected request settle inside the
        // drain window; what must never happen is a session resurrection.
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        QVERIFY(!fixture.api.hasBearerToken());

        QCOMPARE(fixture.session->login(QStringLiteral("user@example.com"),
                                        QStringLiteral("correct-horse-42")), quint64{0});
        QCOMPARE(fixture.session->refreshSession(), quint64{0});
        QCOMPARE(fixture.session->restoreSession(), quint64{0});
        QCOMPARE(fixture.session->logout(), quint64{0});
        QCOMPARE(fixture.session->logoutAll(), quint64{0});
        QCOMPARE(fixture.session->requestPasswordReset(QStringLiteral("user@example.com")), quint64{0});
        QTest::qWait(75);
        const int requestsAfterShutdown = fixture.server.requests().size();
        QTest::qWait(75);
        QCOMPARE(fixture.server.requests().size(), requestsAfterShutdown);
    }

    void shutdownRemovesStoredTokenWhenRefreshOutcomeIsUnknown()
    {
        const QString access = opaqueToken(QStringLiteral("hang-access"));
        const QString refresh = opaqueToken(QStringLiteral("hang-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("hang-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Hang User"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            if (request.path == QStringLiteral("/api/v1/credits/balance"))
                return AuthLoopbackResponse::error(401, QStringLiteral("unauthorized"),
                                                   QStringLiteral("expired"));
            if (request.path == kRefreshPath) {
                AuthLoopbackResponse response = AuthLoopbackResponse::json(
                    authJson(opaqueToken(QStringLiteral("hang-late-access")),
                             opaqueToken(QStringLiteral("hang-late-refresh")), user));
                response.delayMs = 30000;
                return response;
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);

        const quint64 balance = fixture.api.fetchCreditsBalance();
        QVERIFY(balance != 0);
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->refreshInFlight(), 2000);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kRefreshPath), 1, 2000);

        QElapsedTimer shutdownTimer;
        shutdownTimer.start();
        fixture.session->shutdown();
        QVERIFY(shutdownTimer.elapsed() < 6000);
        QVERIFY(!fixture.session->refreshInFlight());
        QVERIFY(!fixture.session->hasStoredSession());
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);

        fixture.session = std::make_unique<AuthSession>(&fixture.api);
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 3000);
        QVERIFY(!fixture.session->isAuthenticated());
        QTRY_COMPARE_WITH_TIMEOUT(fixture.server.requestCount(kRefreshPath), 1, 2000);
    }

    void restoreRefusesWhenSecureStorageIsNotOsBacked()
    {
        if (SecureStore::isOsBacked())
            QSKIP("OS-backed storage is compiled in; this case needs a store without it");

        const QString stored = opaqueToken(QStringLiteral("non-os-backed-refresh"));
        QVERIFY(SecureStore::write(kRefreshKey, stored));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([](const AuthLoopbackRequest &) {
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"),
                                               QStringLiteral("No loopback route"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(!fixture.session->hasStoredSession());
        QVERIFY(!fixture.session->isRestoring());
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("storage_not_os_backed"));
        QCOMPARE(fixture.server.requestCount(kRefreshPath), 0);
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QCOMPARE(fixture.session->restoreSession(), quint64{0});
        QTest::qWait(100);
        QCOMPARE(fixture.server.requestCount(kRefreshPath), 0);
        QVERIFY(!fixture.session->isAuthenticated());
    }

    void audienceMismatchRejectsSession()
    {
        const QString goodAccess = opaqueToken(QStringLiteral("audience-good-access"));
        const QString goodRefresh = opaqueToken(QStringLiteral("audience-good-refresh"));
        const QString foreignAccess = opaqueToken(QStringLiteral("audience-foreign-access"),
                                                 QStringLiteral("livemorph"));
        const QString refresh = opaqueToken(QStringLiteral("audience-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("audience-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Audience User"));
        int logins = 0;
        int refreshes = 0;
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath) {
                ++logins;
                return AuthLoopbackResponse::json(logins == 1
                    ? authJson(foreignAccess, refresh, user)
                    : authJson(goodAccess, goodRefresh, user));
            }
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            if (request.path == kRefreshPath) {
                ++refreshes;
                return AuthLoopbackResponse::json(refreshes == 1
                    ? authJson(foreignAccess, refresh, user)
                    : authJson(goodAccess, goodRefresh, user));
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        QSignalSpy signedIn(fixture.session.get(), &AuthSession::signedIn);
        const quint64 login = fixture.session->login(QStringLiteral("user@example.com"),
                                                     QStringLiteral("correct-horse-42"));
        QVERIFY(login != 0);
        const auto loginResult = takeApiResult(finished, login);
        QVERIFY(loginResult.has_value());
        QVERIFY(loginResult->ok);
        QVERIFY(!fixture.session->isAuthenticated());
        QCOMPARE(signedIn.size(), 0);
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("invalid_token_audience"));
        QCOMPARE(fixture.server.requestCount(kMePath), 0);
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QCOMPARE(fixture.session->refreshSession(), quint64{0});

        QVERIFY(signIn(fixture).ok);
        QVERIFY(fixture.session->isAuthenticated());
        QSignalSpy refreshed(fixture.session.get(), &AuthSession::refreshCompleted);
        QSignalSpy expired(fixture.session.get(), &AuthSession::sessionExpired);
        const quint64 operation = fixture.session->refreshSession();
        QVERIFY(operation != 0);
        QTRY_COMPARE_WITH_TIMEOUT(refreshed.size(), 1, 3000);
        QVERIFY(!refreshed.constFirst().constFirst().toBool());
        QCOMPARE(expired.size(), 1);
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(fixture.session->accessToken().isEmpty());
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("invalid_token_audience"));
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
    }

    void productMismatchRejectsSession()
    {
        const QString access = opaqueToken(QStringLiteral("product-access"));
        const QString refresh = opaqueToken(QStringLiteral("product-refresh"));
        const QJsonObject foreignUser = profileJson(QStringLiteral("product-user"),
                                                    QStringLiteral("user@example.com"),
                                                    QStringLiteral("Product User"));
        QJsonObject mismatchedUser = foreignUser;
        mismatchedUser.insert(QStringLiteral("product"), QStringLiteral("livemorph"));
        QJsonObject productlessUser = foreignUser;
        productlessUser.remove(QStringLiteral("product"));
        int logins = 0;
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath) {
                ++logins;
                return AuthLoopbackResponse::json(authJson(access, refresh,
                    logins == 1 ? mismatchedUser : productlessUser));
            }
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(productlessUser);
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);

        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);
        const quint64 login = fixture.session->login(QStringLiteral("user@example.com"),
                                                     QStringLiteral("correct-horse-42"));
        QVERIFY(login != 0);
        const auto loginResult = takeApiResult(finished, login);
        QVERIFY(loginResult.has_value());
        QVERIFY(loginResult->ok);
        QVERIFY(!fixture.session->isAuthenticated());
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("invalid_token_product"));
        QVERIFY(fixture.session->profile().isEmpty());
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        QCOMPARE(fixture.server.requestCount(kMePath), 0);

        QVERIFY(signIn(fixture).ok);
        QVERIFY(fixture.session->isAuthenticated());
        QCOMPARE(fixture.session->accessToken(), access);
        QCOMPARE(storedRefreshToken(), refresh);
    }

    void rejectTenantMismatchKeepsSessionReusable()
    {
        const QString access = opaqueToken(QStringLiteral("tenant-access"));
        const QString refresh = opaqueToken(QStringLiteral("tenant-refresh"));
        const QJsonObject user = profileJson(QStringLiteral("tenant-user"),
                                             QStringLiteral("user@example.com"),
                                             QStringLiteral("Tenant User"));
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == kLoginPath)
                return AuthLoopbackResponse::json(authJson(access, refresh, user));
            if (request.path == kMePath)
                return AuthLoopbackResponse::json(user);
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);
        QVERIFY(signIn(fixture).ok);

        QSignalSpy expired(fixture.session.get(), &AuthSession::sessionExpired);
        QSignalSpy signedOut(fixture.session.get(), &AuthSession::signedOut);
        const QString reason = QStringLiteral("This account belongs to another product.");
        fixture.session->rejectTenantMismatch(reason);
        QVERIFY(!fixture.session->isAuthenticated());
        QVERIFY(!fixture.session->hasStoredSession());
        QVERIFY(fixture.session->accessToken().isEmpty());
        QVERIFY(fixture.session->tokenProvider()().isEmpty());
        QVERIFY(!fixture.api.hasBearerToken());
        QVERIFY(fixture.session->profile().isEmpty());
        QVERIFY(fixture.session->userId().isEmpty());
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("tenant_mismatch"));
        QCOMPARE(fixture.session->errorMessage(), reason);
        QCOMPARE(expired.size(), 1);
        QCOMPARE(signedOut.size(), 0);
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(storedRefreshToken(&status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);

        QVERIFY(fixture.session->isReady());
        const ApiResult second = signIn(fixture);
        QVERIFY(second.ok);
        QVERIFY(fixture.session->isAuthenticated());
        QCOMPARE(fixture.session->accessToken(), access);
        QCOMPARE(storedRefreshToken(), refresh);
        QVERIFY(fixture.session->errorMessage().isEmpty());
        QCOMPARE(expired.size(), 1);
        QCOMPARE(signedOut.size(), 0);
    }

    void otpCodeRequestAndVerifySignsIn()
    {
        const QString accessOtp = opaqueToken(QStringLiteral("access-otp"));
        const QString refreshOtp = opaqueToken(QStringLiteral("refresh-otp"));
        QString issuedCode;
        bool secondRequestRejected = false;
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == QStringLiteral("/api/v1/auth/otp/request")) {
                if (issuedCode.isEmpty())
                    issuedCode = QStringLiteral("246810");
                else
                    secondRequestRejected = true;
                return AuthLoopbackResponse::json({{QStringLiteral("ok"), true},
                                                   {QStringLiteral("email"), QStringLiteral("user@example.com")},
                                                   {QStringLiteral("expires_in"), 600}});
            }
            if (request.path == QStringLiteral("/api/v1/auth/otp/verify")) {
                const QString submitted = request.body.value(QStringLiteral("code")).toString();
                if (submitted != QStringLiteral("246810") || secondRequestRejected)
                    return AuthLoopbackResponse::error(400, QStringLiteral("invalid_code"),
                                                       QStringLiteral("the code is wrong"));
                return AuthLoopbackResponse::json(authJson(accessOtp, refreshOtp,
                    profileJson(QStringLiteral("user-otp"), QStringLiteral("user@example.com"),
                                QStringLiteral("Code Name"), 18.0)));
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);

        QSignalSpy requested(fixture.session.get(), &AuthSession::otpCodeRequested);
        QSignalSpy verified(fixture.session.get(), &AuthSession::otpCodeVerified);
        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);

        // Validation happens before any request leaves the client.
        QCOMPARE(fixture.session->requestOtpCode(QStringLiteral("not-an-email")), 0ULL);
        QCOMPARE(requested.size(), 0);
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("invalid_email"));

        const quint64 request = fixture.session->requestOtpCode(QStringLiteral("User@Example.com"));
        QVERIFY(request != 0);

        // A single-flight guard collapses a duplicate while one is in flight.
        QSignalSpy requestedAgain(fixture.session.get(), &AuthSession::otpCodeRequested);
        QCOMPARE(fixture.session->requestOtpCode(QStringLiteral("user@example.com")), request);
        QCOMPARE(requestedAgain.size(), 0);

        QVERIFY(takeApiResult(finished, request).has_value());
        QCOMPARE(requested.size(), 1);
        QCOMPARE(requested.first().first().toString(), QStringLiteral("user@example.com"));
        QVERIFY(fixture.session->isOtpCodeSent());
        QCOMPARE(fixture.session->pendingOtpEmail(), QStringLiteral("user@example.com"));

        // A wrong code fails through the mapped error, not server text.
        QCOMPARE(fixture.session->verifyOtpCode(QStringLiteral(""), QStringLiteral("246810")), 0ULL);
        const quint64 wrong = fixture.session->verifyOtpCode(QStringLiteral("user@example.com"),
                                                             QStringLiteral("111111"));
        QVERIFY(wrong != 0);
        const auto wrongResult = takeApiResult(finished, wrong);
        QVERIFY(wrongResult.has_value());
        QVERIFY(!wrongResult->ok);
        QCOMPARE(fixture.session->errorCode(), QStringLiteral("invalid_code"));
        QVERIFY(!fixture.session->isAuthenticated());

        // The correct code signs in through the shared credential completion
        // path; pasted spacing is normalized client-side.
        const quint64 verify = fixture.session->verifyOtpCode(QStringLiteral("User@Example.com"),
                                                              QStringLiteral(" 246 810 "));
        QVERIFY(verify != 0);
        const auto verifyResult = takeApiResult(finished, verify);
        QVERIFY(verifyResult.has_value());
        QVERIFY(verifyResult->ok);
        QCOMPARE(verified.size(), 1);
        QVERIFY(fixture.session->isAuthenticated());
        QCOMPARE(fixture.session->accessToken(), accessOtp);
        QCOMPARE(storedRefreshToken(), refreshOtp);
        QVERIFY(!fixture.session->isOtpCodeSent());
        QVERIFY(fixture.session->pendingOtpEmail().isEmpty());
    }

    void googleAuthStatusStartPollAndExchange()
    {
        const QString accessGoogle = opaqueToken(QStringLiteral("access-google"));
        const QString refreshGoogle = opaqueToken(QStringLiteral("refresh-google"));
        int pollCount = 0;
        AuthFixture fixture;
        QVERIFY(fixture.server.listen());
        fixture.server.setHandler([&](const AuthLoopbackRequest &request) {
            if (request.path == QStringLiteral("/api/v1/auth/oauth/google/status"))
                return AuthLoopbackResponse::json({{QStringLiteral("enabled"), true},
                                                   {QStringLiteral("provider"), QStringLiteral("google")}});
            if (request.path == QStringLiteral("/api/v1/auth/oauth/google/start")) {
                QJsonObject start;
                start.insert(QStringLiteral("authorization_url"),
                             QStringLiteral("https://accounts.example.test/oauth"));
                start.insert(QStringLiteral("state"), QStringLiteral("state-123"));
                start.insert(QStringLiteral("code_verifier"), QStringLiteral("verifier-123"));
                start.insert(QStringLiteral("provider"), QStringLiteral("google"));
                return AuthLoopbackResponse::json(start);
            }
            if (request.path.startsWith(QStringLiteral("/api/v1/auth/oauth/google/poll"))) {
                ++pollCount;
                QJsonObject polled;
                polled.insert(QStringLiteral("ticket"),
                              pollCount < 2 ? QString() : QStringLiteral("ticket-123"));
                return AuthLoopbackResponse::json(polled);
            }
            if (request.path == QStringLiteral("/api/v1/auth/oauth/google/exchange")) {
                if (request.body.value(QStringLiteral("ticket")).toString() != QStringLiteral("ticket-123")
                    || request.body.value(QStringLiteral("verifier")).toString() != QStringLiteral("verifier-123"))
                    return AuthLoopbackResponse::error(400, QStringLiteral("bad_ticket"),
                                                       QStringLiteral("wrong"));
                return AuthLoopbackResponse::json(authJson(accessGoogle, refreshGoogle,
                    profileJson(QStringLiteral("user-google"), QStringLiteral("user@example.com"),
                                QStringLiteral("Google Name"), 22.0)));
            }
            return AuthLoopbackResponse::error(404, QStringLiteral("not_found"), QStringLiteral("missing"));
        });
        fixture.start();
        QTRY_VERIFY_WITH_TIMEOUT(fixture.session->isReady(), 2000);

        QSignalSpy availability(fixture.session.get(), &AuthSession::googleAuthAvailabilityChanged);
        QSignalSpy pending(fixture.session.get(), &AuthSession::googleAuthPendingChanged);
        QSignalSpy urlSpy(fixture.session.get(), &AuthSession::googleAuthUrlReceived);
        QSignalSpy signedIn(fixture.session.get(), &AuthSession::signedIn);
        QSignalSpy finished(&fixture.api, &ApiClient::requestFinished);

        const quint64 status = fixture.session->refreshGoogleAuthAvailability();
        QVERIFY(status != 0);
        QVERIFY(takeApiResult(finished, status).has_value());
        QCOMPARE(availability.size(), 1);
        QVERIFY(fixture.session->isGoogleAuthAvailable());

        const quint64 start = fixture.session->startGoogleAuth();
        QVERIFY(start != 0);
        QVERIFY(takeApiResult(finished, start).has_value());
        QCOMPARE(urlSpy.size(), 1);
        QCOMPARE(urlSpy.first().first().toUrl(), QUrl(QStringLiteral("https://accounts.example.test/oauth")));
        QVERIFY(fixture.session->isGoogleAuthPending());
        QCOMPARE(pending.size(), 1);

        // The client polls until the browser callback lands a ticket, then exchanges it.
        QTRY_VERIFY_WITH_TIMEOUT(pollCount >= 1, 4000);
        QTRY_VERIFY_WITH_TIMEOUT(!fixture.session->isGoogleAuthPending(), 8000);
        QVERIFY2(fixture.session->isAuthenticated(), qPrintable(fixture.session->errorMessage()));
        QCOMPARE(fixture.session->accessToken(), accessGoogle);
        QCOMPARE(storedRefreshToken(), refreshGoogle);
        QCOMPARE(signedIn.size(), 1);
        QCOMPARE(pending.size(), 2);
    }
};

} // namespace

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
    QCoreApplication::setApplicationName(QStringLiteral("OmegaMorphAuthIntegration"));
    QCoreApplication::setApplicationVersion(QStringLiteral("1.0.0-test"));
    qRegisterMetaType<ApiResult>();
    AuthSessionIntegrationTest test;
    return QTest::qExec(&test, argc, argv);
}

#include "auth_session_integration.moc"
