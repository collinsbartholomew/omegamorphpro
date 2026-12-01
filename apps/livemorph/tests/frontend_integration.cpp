#include <QtTest/QtTest>
#include <QGuiApplication>
#include <QClipboard>
#include <QTcpServer>
#include <QTcpSocket>
#include <QPointer>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>
#include <QUrlQuery>
#include <QCryptographicHash>
#include <QSettings>
#include <QStandardPaths>
#include <QFile>
#include <QFileInfo>
#include <QSemaphore>
#include <QScopeGuard>
#include <QElapsedTimer>
#include <QTemporaryDir>
#include <QThreadPool>
#include <QAbstractVideoBuffer>
#include <QVideoFrameFormat>
#include <vector>

#define private public
#include "services/BackendClient.h"
#include "core/SessionManager.h"
#undef private
#include "services/WebRtcSignalingClient.h"
#include "services/DecartLiveKitSession.h"
#include "services/DecartCppDriver.h"
#ifdef LIVEMORPH_WITH_DECART
#include <livekit/livekit.h>
#endif
#include "core/ConfigManager.h"
#include "core/SecureStore.h"
#include "core/AuthManager.h"
#include "core/AppController.h"
#include "core/RecordingManager.h"
#include "core/MorphRecorder.h"
#include "core/VirtualCameraHelper.h"
#define private public
#include "core/CameraManager.h"
#undef private
#include <QVideoFrameInput>
#include "models/CharacterCatalogModel.h"
#include "StreamServer.h"
#include "ThreadLifetime.h"
#include "loopback_api.h"

static QString testRealtimeUrl(const RecordedRequest &request)
{
    return QStringLiteral("ws://%1/api/v1/realtime")
        .arg(QString::fromLatin1(request.headers.value(QStringLiteral("host"))));
}

static QByteArray sessionStartResponse(const RecordedRequest &request, const QString &sessionId,
                                       const QString &model = QStringLiteral("lucy-2.6"),
                                       const QString &credential = QStringLiteral("fresh-credential"))
{
    const QJsonObject body{
        {QStringLiteral("session_id"), sessionId},
        {QStringLiteral("model"), model},
        {QStringLiteral("realtime_base_url"), testRealtimeUrl(request)},
        {QStringLiteral("api_key"), credential},
    };
    return QJsonDocument(body).toJson(QJsonDocument::Compact);
}

static QString testJwt(const QString &subject, qint64 expiry = 0)
{
    QJsonObject payload{{QStringLiteral("sub"), subject}};
    if (expiry > 0)
        payload.insert(QStringLiteral("exp"), expiry);
    return QStringLiteral("x.") + QString::fromLatin1(QJsonDocument(payload).toJson(QJsonDocument::Compact).toBase64(QByteArray::Base64UrlEncoding)) + QStringLiteral(".x");
}

// Most legacy session cases were written before admission became fail-closed
// on unknown rates. Give only those cases an authoritative non-zero test rate;
// the new unknown-rate regression deliberately leaves the defaults untouched.
static void primeTestRates(BackendClient &backend)
{
    if (backend.m_creditsPerSecond <= 0.0)
        backend.m_creditsPerSecond = 2.0;
    if (backend.m_hdMultiplier <= 0.0)
        backend.m_hdMultiplier = 1.0;
}

class TrackingVideoBuffer final : public QAbstractVideoBuffer
{
public:
    explicit TrackingVideoBuffer(const QVideoFrameFormat &format)
        : m_format(format)
        , m_pixels(static_cast<size_t>(format.frameWidth() * format.frameHeight() * 4))
    {
        for (size_t offset = 0; offset + 3 < m_pixels.size(); offset += 4) {
            m_pixels[offset] = 12;
            m_pixels[offset + 1] = 34;
            m_pixels[offset + 2] = 56;
            m_pixels[offset + 3] = 255;
        }
    }

    MapData map(QVideoFrame::MapMode) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_mapThread = QThread::currentThread();
            ++m_mapCount;
        }
        MapData data;
        data.planeCount = 1;
        data.bytesPerLine[0] = m_format.frameWidth() * 4;
        data.data[0] = m_pixels.data();
        data.dataSize[0] = static_cast<int>(m_pixels.size());
        return data;
    }

    QVideoFrameFormat format() const override
    {
        return m_format;
    }

    int mapCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_mapCount;
    }

    QThread *mapThread() const
    {
        std::lock_guard lock(m_mutex);
        return m_mapThread;
    }

private:
    QVideoFrameFormat m_format;
    std::vector<uchar> m_pixels;
    mutable std::mutex m_mutex;
    QThread *m_mapThread = nullptr;
    int m_mapCount = 0;
};

class FakeDecartDriver final : public DecartDriver {
public:
    DecartConnectConfig config;
    DecartDriverCallbacks callbacks;
    QStringList prompts;
    QStringList images;
    QList<QImage> capturedFrames;
    QList<QThread *> captureThreads;
    QThread *disconnectThread = nullptr;
    bool connected = false;
    std::mutex captureMutex;
    std::mutex promptMutex;
    std::condition_variable promptCondition;
    bool blockPrompt = false;
    int promptCalls = 0;
    int connectDelayMs = 0;
    bool autoConnect = true;
    int connectCalls = 0;
    QList<DecartConnectConfig> connectConfigs;

    int captureCount() {
        std::lock_guard lock(captureMutex);
        return capturedFrames.size();
    }

    QImage capturedAt(int index) {
        std::lock_guard lock(captureMutex);
        return capturedFrames.value(index);
    }

    QThread *firstCaptureThread() {
        std::lock_guard lock(captureMutex);
        return captureThreads.value(0);
    }

    int promptCallCount() {
        std::lock_guard lock(promptMutex);
        return promptCalls;
    }

    void connect(const DecartConnectConfig &nextConfig, const DecartDriverCallbacks &nextCallbacks) override {
        ++connectCalls;
        config = nextConfig;
        connectConfigs.append(nextConfig);
        callbacks = nextCallbacks;
        if (connectDelayMs > 0)
            QThread::msleep(static_cast<unsigned long>(connectDelayMs));
        connected = true;
        if (autoConnect) {
            if (callbacks.onSessionId)
                callbacks.onSessionId(QStringLiteral("livekit-session-1"));
            if (callbacks.onState)
                callbacks.onState(QStringLiteral("connected"));
        }
    }

    void disconnect() override {
        disconnectThread = QThread::currentThread();
        connected = false;
    }

    void setPrompt(const QString &prompt, bool) override {
        prompts.append(prompt);
        std::unique_lock lock(promptMutex);
        ++promptCalls;
        promptCondition.notify_all();
        if (blockPrompt)
            promptCondition.wait(lock, [this] { return !blockPrompt; });
    }

    void setImage(const QString &base64Image, const QString &prompt, bool) override {
        images.append(base64Image);
        prompts.append(prompt);
    }

    void clearImage() override {
        images.append(QString());
    }

    void captureFrame(const QImage &image) override {
        {
            std::lock_guard lock(captureMutex);
            capturedFrames.append(image);
            captureThreads.append(QThread::currentThread());
        }
        if (callbacks.onFrame)
            callbacks.onFrame(image);
    }
};

class FrontendIntegrationTest : public QObject {
    Q_OBJECT
private slots:
    void init() {
        QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph")).clear();
        SecureStore::remove(QStringLiteral("access"));
        SecureStore::remove(QStringLiteral("refresh"));
        SecureStore::remove(QStringLiteral("userId"));
        SecureStore::remove(QStringLiteral("email"));
        SecureStore::remove(QStringLiteral("decart/customApiKey"));
        qunsetenv("LIVEMORPH_API_URL");
    }

    void cleanup() {
        SecureStore::remove(QStringLiteral("decart/customApiKey"));
    }

    void reachability_failure_is_known() {
        QTcpServer closedPort;
        QVERIFY(closedPort.listen(QHostAddress::LocalHost, 0));
        const quint16 port = closedPort.serverPort();
        closedPort.close();
        BackendClient client;
        client.setBaseUrl(QStringLiteral("http://127.0.0.1:%1").arg(port));
        QTRY_VERIFY_WITH_TIMEOUT(client.reachableKnown(), 5000);
        QVERIFY(!client.reachable());
    }

    void malformed_json_is_not_a_successful_bootstrap() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/bootstrap"))
                return MockResponse{200, "not-json", 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        BackendClient client;
        client.setBaseUrl(api.baseUrl());
        QSignalSpy loaded(&client, &BackendClient::bootstrapLoaded);
        QSignalSpy failed(&client, &BackendClient::requestFailed);
        client.fetchBootstrap();
        QTRY_VERIFY_WITH_TIMEOUT(!failed.isEmpty(), 5000);
        QCOMPARE(loaded.count(), 0);
        QCOMPARE(failed.first().at(0).toString(), QStringLiteral("/api/v1/bootstrap"));
    }

    void stale_download_response_cannot_replace_newer_model() {
        LoopbackApi api;
        QVERIFY(api.start());
        int downloadRequests = 0;
        api.responder = [&downloadRequests](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/downloads/list")) {
                ++downloadRequests;
                if (downloadRequests == 1)
                    return MockResponse{200, R"({"downloads":[{"id":"old"}]})", 200};
                return MockResponse{200, R"({"downloads":[{"id":"new"}]})", 0};
            }
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        BackendClient client;
        client.setBaseUrl(api.baseUrl());
        client.fetchDownloads();
        client.fetchDownloads();
        QTRY_COMPARE_WITH_TIMEOUT(client.downloadsModel().size(), 1, 5000);
        QCOMPARE(client.downloadsModel().first().toMap().value(QStringLiteral("id")).toString(),
                 QStringLiteral("new"));
        QTest::qWait(300);
        QCOMPARE(client.downloadsModel().first().toMap().value(QStringLiteral("id")).toString(),
                 QStringLiteral("new"));
        QVERIFY(!client.downloadsLoading());
    }

    void update_check_reports_client_version_and_platform() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, R"({"update_available":false,"latest_version":"1.8.0"})", 0};
        };
        BackendClient client;
        client.setBaseUrl(api.baseUrl());
        QSignalSpy result(&client, &BackendClient::updateCheckResult);
        client.checkUpdates();
        QTRY_COMPARE_WITH_TIMEOUT(result.count(), 1, 5000);
        const auto requests = api.requestsFor(QStringLiteral("/api/v1/update/check"));
        QCOMPARE(requests.size(), 1);
        const auto body = QJsonDocument::fromJson(requests.first().body).object();
        QCOMPARE(body.value(QStringLiteral("version")).toString(), DeviceIdentity::appVersion());
        QVERIFY(!body.value(QStringLiteral("platform")).toString().isEmpty());
    }

    void pending_payment_is_not_a_verified_success() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/payments/orders/verify"))
                return MockResponse{200, R"({"order_id":"order-1","status":"pending","crypto_status":"confirmed","in_flight":false})", 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        BackendClient client;
        client.setBaseUrl(api.baseUrl());
        QSignalSpy status(&client, &BackendClient::paymentOrderStatusReceived);
        QSignalSpy verified(&client, &BackendClient::paymentOrderVerified);
        client.verifyPaymentOrder(QStringLiteral("order-1"));
        QTRY_COMPARE_WITH_TIMEOUT(status.count(), 1, 5000);
        QTest::qWait(50);
        QCOMPARE(verified.count(), 0);
    }

    void provisioned_payment_emits_status_and_success() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/payments/orders/verify"))
                return MockResponse{200, R"({"order_id":"order-1","status":"provisioned","credits":100,"balance":{"credit_balance":100,"bonus_balance":0}})", 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        BackendClient client;
        client.setBaseUrl(api.baseUrl());
        QSignalSpy status(&client, &BackendClient::paymentOrderStatusReceived);
        QSignalSpy verified(&client, &BackendClient::paymentOrderVerified);
        client.verifyPaymentOrder(QStringLiteral("order-1"));
        QTRY_COMPARE_WITH_TIMEOUT(status.count(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(verified.count(), 1, 5000);
    }

    void controller_enums_are_validated() {
        ConfigManager config;
        BackendClient backend;
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        SessionManager session(&auth, &config, &backend, &signaling);
        AppController controller(&auth, &session, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        controller.setSwapMode(QStringLiteral("invalid"));
        QCOMPARE(controller.swapMode(), QStringLiteral("character"));
        controller.setSwapMode(QStringLiteral("scene"));
        QCOMPARE(controller.swapMode(), QStringLiteral("scene"));
        controller.setRealtimeProvider(QStringLiteral("fal"));
        QCOMPARE(controller.realtimeProvider(), QStringLiteral("decart"));
        controller.setSwapTier(QStringLiteral("invalid"));
        QCOMPARE(controller.swapTier(), QStringLiteral("standard"));
        controller.setHdAvailable(true);
        controller.setSwapTier(QStringLiteral("hd"));
        QCOMPARE(controller.swapTier(), QStringLiteral("hd"));
        QVERIFY(session.hdActive());
    }

    void platform_capacity_lock_does_not_use_security_or_credit_locks() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        SessionManager session(&auth, &config, &backend, &signaling);
        AppController controller(&auth, &session, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        QWebSocket *socket = auth.findChild<QWebSocket *>();
        QVERIFY(socket);
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::ConnectedState, 5000);
        api.sendJson(QStringLiteral("/api/v1/ws"), {
            {QStringLiteral("type"), QStringLiteral("force_disconnect")},
            {QStringLiteral("reason"), QStringLiteral("platform_budget_exhausted")},
        });
        QTRY_COMPARE_WITH_TIMEOUT(controller.lockReason(), AppController::LockReason::Capacity, 5000);
        QVERIFY(controller.lockReason() != AppController::LockReason::Credits);
        QVERIFY(controller.lockReason() != AppController::LockReason::Security);
        QVERIFY(controller.showLockScreen());
        controller.dismissLockScreen();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 2, 5000);
        controller.dismissLockScreen();
        QTest::qWait(100);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 2);
        auth.disconnectBalanceSocket();
    }

    void restored_hd_is_downgraded_when_not_entitled() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("free-hd-restore")), 0};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"))
            .setValue(QStringLiteral("session/swapTier"), QStringLiteral("hd"));
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        SessionManager session(&auth, &config, &backend, &signaling);
        AppController controller(&auth, &session, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        QCOMPARE(controller.swapTier(), QStringLiteral("hd"));
        QVERIFY(!session.hdActive());
        QCOMPARE(QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"))
                     .value(QStringLiteral("session/swapTier")).toString(), QStringLiteral("hd"));
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        primeTestRates(backend); auth.applyBalance(1000, 0);
        controller.startSwap();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1, 5000);
        const auto body = QJsonDocument::fromJson(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).first().body).object();
        QCOMPARE(body.value(QStringLiteral("tier")).toString(), QStringLiteral("standard"));
        QCOMPARE(controller.swapTier(), QStringLiteral("standard"));
        session.stopSession();
    }

    void pro_user_can_select_hd_when_server_allows_it() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/bootstrap"))
                return MockResponse{200, R"({"endpoints":{},"credits":{"credits_per_second":2.0,"hd_multiplier":1.5}})", 0};
            if (request.path == QLatin1String("/api/v1/auth/me"))
                return MockResponse{200, R"({"id":"user-1","email":"user@example.com","credit_balance":1000,"bonus_balance":0,"tier":"free","plan":"starter"})", 0};
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("pro-hd"), QStringLiteral("lucy-2.5")), 0};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"))
            .setValue(QStringLiteral("session/swapTier"), QStringLiteral("hd"));
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        SessionManager session(&auth, &config, &backend, &signaling);
        AppController controller(&auth, &session, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        QCOMPARE(controller.swapTier(), QStringLiteral("hd"));
        QVERIFY(!session.hdActive());
        QCOMPARE(session.creditsPerSecond(), 0.0);
        backend.fetchBootstrap();
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        auth.refreshProfile();
        QTRY_COMPARE_WITH_TIMEOUT(backend.hdMultiplier(), 1.5, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(auth.tier(), QStringLiteral("free"), 5000);
        QTRY_COMPARE_WITH_TIMEOUT(auth.plan(), QStringLiteral("starter"), 5000);
        QVERIFY(auth.hdEntitled());
        QTRY_VERIFY_WITH_TIMEOUT(controller.hdAvailable(), 5000);
        QTRY_VERIFY_WITH_TIMEOUT(session.hdActive(), 5000);
        QCOMPARE(controller.swapTier(), QStringLiteral("hd"));
        QCOMPARE(session.creditsPerSecond(), 3.0);
        QCOMPARE(QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"))
                     .value(QStringLiteral("session/swapTier")).toString(), QStringLiteral("hd"));
        session.setActiveCharacter(QStringLiteral("character-1"));
        primeTestRates(backend); auth.applyBalance(1000, 0);
        controller.startSwap();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1, 5000);
        const auto body = QJsonDocument::fromJson(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).first().body).object();
        QCOMPARE(body.value(QStringLiteral("tier")).toString(), QStringLiteral("hd"));
        session.stopSession();
    }

    void persisted_and_server_models_are_validated() {
        ConfigManager config;
        config.setValue(QStringLiteral("decart/model"), QStringLiteral("not a model"));
        QCOMPARE(config.defaultModel(), QStringLiteral("lucy-2.6"));
        config.setServerDefaultModel(QStringLiteral("also not a model"));
        QCOMPARE(config.defaultModel(), QStringLiteral("lucy-2.6"));
        config.setValue(QStringLiteral("decart/model"), QStringLiteral("lucy-2.1"));
        QCOMPARE(config.defaultModel(), QStringLiteral("lucy-2.1"));
        config.setServerDefaultModel(QStringLiteral("lucy-2.5"));
        config.setValue(QStringLiteral("decart/model"), QString());
        QCOMPARE(config.defaultModel(), QStringLiteral("lucy-2.5"));
    }

    void secure_store_roundtrip_and_tamper_rejection() {
        const QString secret = QStringLiteral("audit-secret-token");
        QVERIFY(!SecureStore::write(QString(), secret));
        QVERIFY(SecureStore::write(QStringLiteral("integration"), secret));
        QCOMPARE(SecureStore::read(QStringLiteral("integration")), secret);
        const QString path = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)
                             + QStringLiteral("/secure/")
                             + QString::fromLatin1(QCryptographicHash::hash("integration", QCryptographicHash::Sha256).toHex());
        QFile file(path);
        QVERIFY(file.open(QIODevice::ReadOnly));
        QByteArray blob = file.readAll();
        file.close();
        QVERIFY(!blob.contains(secret.toUtf8()));
#ifdef LIVEMORPH_HAVE_OPENSSL
        blob[blob.size() - 1] = blob.at(blob.size() - 1) ^ 0x01;
        QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::Truncate));
        QCOMPARE(file.write(blob), blob.size());
        file.close();
        QVERIFY(SecureStore::read(QStringLiteral("integration")).isEmpty());
#endif
        SecureStore::remove(QStringLiteral("integration"));
        QVERIFY(SecureStore::read(QStringLiteral("integration")).isEmpty());
    }

    void custom_decart_key_is_secure_opt_in_and_qml_masked() {
        const QString key = QStringLiteral("test-only-custom-decart-credential");
        ConfigManager config;
        QVERIFY(!config.directDecartMode());
        QVERIFY(!config.hasCustomDecartKey());
        QVERIFY(!config.setDirectDecartMode(true));
        QVERIFY(!config.saveCustomDecartKey(QStringLiteral(" \t ")));
        QVERIFY(config.saveCustomDecartKey(key));
        QVERIFY(SecureStore::read(QStringLiteral("decart/customApiKey")) == key);
        QVERIFY(!config.directDecartMode()); // saving never opts in implicitly
        QVERIFY(config.hasCustomDecartKey());
        QVERIFY(config.customDecartKeyStatus().contains(QStringLiteral("••••••••")));
        QVERIFY(!config.customDecartKeyStatus().contains(key));

        QSettings settings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
        const QStringList settingKeys = settings.allKeys();
        for (const QString &settingKey : settingKeys)
            QVERIFY(!settings.value(settingKey).toString().contains(key));
        config.setValue(QStringLiteral("decart/customApiKey"), key);
        QCOMPARE(config.value(QStringLiteral("decart/customApiKey"), QStringLiteral("blocked")).toString(),
                 QStringLiteral("blocked"));
        QVERIFY(!settings.value(QStringLiteral("decart/customApiKey")).toString().contains(key));

        const QString vaultPath = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)
            + QStringLiteral("/secure/")
            + QString::fromLatin1(QCryptographicHash::hash("decart/customApiKey", QCryptographicHash::Sha256).toHex());
        QFile vault(vaultPath);
        QVERIFY(vault.open(QIODevice::ReadOnly));
        QVERIFY(!vault.readAll().contains(key.toUtf8()));
        vault.close();

        QVERIFY(config.setDirectDecartMode(true));
        ConfigManager persisted;
        QVERIFY(persisted.directDecartMode());
        QVERIFY(!persisted.identityLockDefault());
        QVERIFY(persisted.metaObject()->indexOfProperty("customDecartKeyForSession") == -1);
        QVERIFY(persisted.metaObject()->indexOfProperty("customDecartApiKey") == -1);
        QVERIFY(persisted.clearCustomDecartKey());
        QVERIFY(!persisted.directDecartMode());
        QVERIFY(!persisted.hasCustomDecartKey());
        QVERIFY(SecureStore::read(QStringLiteral("decart/customApiKey")).isEmpty());

        QFile qmlFile(QStringLiteral(QT_TESTCASE_SOURCEDIR) + QStringLiteral("/qml/components/SettingsDrawer.qml"));
        QVERIFY(qmlFile.open(QIODevice::ReadOnly | QIODevice::Text));
        const QString source = QString::fromUtf8(qmlFile.readAll());
        QVERIFY(source.contains(QStringLiteral("echoMode: TextInput.Password")));
        QVERIFY(source.contains(QStringLiteral("decartKeyField.text = \"\"")));
        QVERIFY(source.contains(QStringLiteral("Config.saveCustomDecartKey(candidate)")));
        QVERIFY(source.contains(QStringLiteral("Config.customDecartKeyStatus")));
        QVERIFY(!source.contains(QStringLiteral("Config.customDecartKeyForSession")));
        QVERIFY(!source.contains(QStringLiteral("Config.decartApiKey")));
    }

    void normal_start_refuses_unknown_bootstrap_rates() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("rated-session")), 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        auth.applyBalance(1000, 0); // deliberately no primeTestRates()
        QSignalSpy errors(&session, &SessionManager::error);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QVERIFY(!session.isActive());
        QCOMPARE(session.statusEnum(), SessionManager::Status::Error);
        QCOMPARE(errors.count(), 1);
        QVERIFY(errors.first().first().toString().contains(QStringLiteral("rates")));
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 0);
        QCOMPARE(fake->connectCalls, 0);

        primeTestRates(backend);
        backend.m_minCreditsToStart = 1.0;
        session.updateRates();
        QCOMPARE(session.minCreditsToStart(), 2.0); // first whole-second charge wins
        backend.m_minCreditsToStart = 5.0;
        session.updateRates();
        QCOMPARE(session.minCreditsToStart(), 5.0); // authoritative bootstrap minimum wins
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);
        QVERIFY(session.minCreditsToStart() >= session.creditsPerSecond());
        session.stopSession();
    }

    void credit_depletion_retains_normal_lock_stop_and_rest_cleanup() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("normal-credit-intent")), 0};
            if (request.path == QLatin1String("/api/v1/auth/me"))
                return MockResponse{200, R"({"id":"user-1","email":"user@example.com","credit_balance":1000,"bonus_balance":0})", 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        AppController controller(&auth, &session, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        primeTestRates(backend);
        auth.applyBalance(1000, 0);
        QWebSocket *balanceSocket = auth.findChild<QWebSocket *>();
        QVERIFY(balanceSocket);
        QTRY_COMPARE_WITH_TIMEOUT(balanceSocket->state(), QAbstractSocket::ConnectedState, 5000);
        controller.startSwap();
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected && session.isActive(), 5000);
        QCOMPARE(fake->config.intentId, QStringLiteral("normal-credit-intent"));

        api.sendJson(QStringLiteral("/api/v1/ws"), {
            {QStringLiteral("type"), QStringLiteral("force_disconnect")},
            {QStringLiteral("reason"), QStringLiteral("credits_depleted")},
        });
        QTRY_VERIFY_WITH_TIMEOUT(!session.isActive(), 5000);
        QTRY_VERIFY_WITH_TIMEOUT(controller.showLockScreen(), 5000);
        QCOMPARE(controller.lockReason(), AppController::LockReason::Credits);
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/end")).size(), 1, 5000);
        const auto endBody = QJsonDocument::fromJson(
            api.requestsFor(QStringLiteral("/api/v1/streaming/end")).first().body).object();
        QCOMPARE(endBody.value(QStringLiteral("session_id")).toString(), QStringLiteral("normal-credit-intent"));
        QCOMPARE(endBody.value(QStringLiteral("reason")).toString(), QStringLiteral("client"));
        auth.disconnectBalanceSocket();
    }

    void direct_decart_driver_reconnects_and_stops_without_rest_or_secret_errors() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        const QString key = QStringLiteral("test-only-direct-decart-credential");
        ConfigManager config;
        QVERIFY(config.saveCustomDecartKey(key));
        BackendClient backend; // rates remain unknown: direct mode must not consult them
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        AppController controller(&auth, &session, nullptr, nullptr, &config, nullptr, nullptr, &backend);
        controller.showLockWithReason(QStringLiteral("Credits depleted"), QStringLiteral("normal-mode lock"),
                                      AppController::LockReason::Credits, false);
        QVERIFY(controller.showLockScreen());
        QVERIFY(config.setDirectDecartMode(true));
        QVERIFY(!controller.showLockScreen()); // the old billing gate cannot follow a direct session
        session.setActiveCharacter(QStringLiteral("character-1"), QStringLiteral("Character"), {}, QStringLiteral("prompt"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        auth.applyBalance(0, 0);
        QWebSocket *balanceSocket = auth.findChild<QWebSocket *>();
        QVERIFY(balanceSocket);
        QTRY_COMPARE_WITH_TIMEOUT(balanceSocket->state(), QAbstractSocket::ConnectedState, 5000);
        QSignalSpy errors(&session, &SessionManager::error);
        controller.startSwap(); // AppController must also admit a zero-balance direct session
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(fake->connectCalls, 1, 5000);
        QCOMPARE(fake->config.baseUrl, QStringLiteral("wss://api.decart.ai"));
        QVERIFY(fake->config.credential == key);
        QVERIFY(fake->config.intentId.isEmpty());
        QCOMPARE(session.creditsPerSecond(), 0.0);
        QCOMPARE(session.minCreditsToStart(), 0.0);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 0);

        fake->callbacks.onError(QStringLiteral("temporary socket failure wss://api.decart.ai/v1/stream?api_key=") + key,
                                QStringLiteral("connection_failed"));
        QTRY_COMPARE_WITH_TIMEOUT(session.statusEnum(), SessionManager::Status::Connecting, 5000);
        QVERIFY(session.isActive());
        QTRY_VERIFY_WITH_TIMEOUT(session.isReconnecting(), 5000);
        QVERIFY(!session.statusText().contains(key));
        for (const auto &entry : errors)
            QVERIFY(!entry.first().toString().contains(key));
        QTRY_COMPARE_WITH_TIMEOUT(fake->connectCalls, 2, 10000);
        QCOMPARE(fake->connectConfigs.at(1).baseUrl, QStringLiteral("wss://api.decart.ai"));
        QVERIFY(fake->connectConfigs.at(1).credential == key);
        QCOMPARE(fake->connectConfigs.at(1).prompt, QStringLiteral("prompt")); // retained only in-session
        QTRY_COMPARE_WITH_TIMEOUT(session.statusEnum(), SessionManager::Status::Connected, 5000);
        QVERIFY(!session.isReconnecting());

        // The production force-disconnect handler lives in SessionManager.
        // A real balance-socket credit event must neither lock nor stop this
        // valid custom-key session, and must not create backend billing state.
        api.sendJson(QStringLiteral("/api/v1/ws"), {
            {QStringLiteral("type"), QStringLiteral("force_disconnect")},
            {QStringLiteral("reason"), QStringLiteral("credits_depleted")},
        });
        QTRY_COMPARE_WITH_TIMEOUT(auth.lastForceDisconnectCode(), QStringLiteral("credits_depleted"), 5000);
        QTest::qWait(100);
        QVERIFY(session.isActive());
        QVERIFY(fake->connected);
        QVERIFY(!controller.showLockScreen());
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 0);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/end")).size(), 0);

        auth.signOut();
        QTRY_VERIFY_WITH_TIMEOUT(!session.isActive(), 5000);
        QVERIFY(!session.isReconnecting());
        QTest::qWait(150);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 0);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/end")).size(), 0);
        for (const auto &request : api.m_requests) {
            QVERIFY(!request.target.contains(key));
            QVERIFY(!request.body.contains(key.toUtf8()));
            for (const QByteArray &header : request.headers)
                QVERIFY(!header.contains(key.toUtf8()));
        }
    }

    void build_env_url_wins_over_legacy_setting() {
        QSettings settings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
        settings.setValue(QStringLiteral("api/baseUrl"), QStringLiteral("http://127.0.0.1:3874"));
        ConfigManager config;
        QCOMPARE(config.apiBaseUrl(), QStringLiteral(LIVEMORPH_API_BASE_URL));
    }

    void api_url_rejects_credentials_query_and_fragment() {
        ConfigManager config;
        config.setApiBaseUrl(QStringLiteral("https://user:pass@example.com/api?x=1#fragment"));
        QCOMPARE(config.apiBaseUrl(), QStringLiteral(LIVEMORPH_API_BASE_URL));
        config.setApiBaseUrl(QStringLiteral("http://example.com"));
        QCOMPARE(config.apiBaseUrl(), QStringLiteral("https://example.com"));
        config.setApiBaseUrl(QStringLiteral("http://127.0.0.1:9000"));
        QCOMPARE(config.apiBaseUrl(), QStringLiteral("http://127.0.0.1:9000"));
        ConfigManager persisted;
        QCOMPARE(persisted.apiBaseUrl(), QStringLiteral("http://127.0.0.1:9000"));
    }

    void signaling_uses_backend_contract() {
        LoopbackApi api;
        QVERIFY(api.start());
        WebRtcSignalingClient client;
        QSignalSpy sessionChanged(&client, &WebRtcSignalingClient::sessionIdChanged);
        QSignalSpy tick(&client, &WebRtcSignalingClient::generationTick);
        QSignalSpy error(&client, &WebRtcSignalingClient::errorOccurred);
        client.connectToProxy(api.baseUrl(), QStringLiteral("access-token"),
                              QStringLiteral("lucy-2.6"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(!api.requestsFor(QStringLiteral("/api/v1/realtime")).isEmpty(), 5000);
        const auto request = api.requestsFor(QStringLiteral("/api/v1/realtime")).first();
        QCOMPARE(request.headers.value(QStringLiteral("authorization")), QByteArray("Bearer access-token"));
        const QUrlQuery query(QUrl(request.target));
        QCOMPARE(query.queryItemValue(QStringLiteral("product")), QStringLiteral("livemorph"));
        QCOMPARE(query.queryItemValue(QStringLiteral("frontend_id")), QStringLiteral("livemorph"));
        QCOMPARE(query.queryItemValue(QStringLiteral("model")), QStringLiteral("lucy-2.6"));
        QCOMPARE(query.queryItemValue(QStringLiteral("tier")), QStringLiteral("standard"));
        QVERIFY(!query.hasQueryItem(QStringLiteral("token")));

        api.sendJson(QStringLiteral("/api/v1/realtime"), {
            {QStringLiteral("type"), QStringLiteral("session_id")},
            {QStringLiteral("session_id"), QStringLiteral("session-1")},
        });
        QTRY_COMPARE_WITH_TIMEOUT(client.sessionId(), QStringLiteral("session-1"), 5000);
        QVERIFY(sessionChanged.count() >= 1);
        api.sendJson(QStringLiteral("/api/v1/realtime"), {
            {QStringLiteral("type"), QStringLiteral("generation_tick")},
            {QStringLiteral("seconds"), 4.5},
        });
        QTRY_COMPARE_WITH_TIMEOUT(tick.count(), 1, 5000);
        QCOMPARE(tick.first().at(0).toDouble(), 4.5);

        client.sendPrompt(QStringLiteral("test prompt"), false);
        QTest::qWait(50);
        QCOMPARE(api.m_textMessages.size(), 0);
        api.sendJson(QStringLiteral("/api/v1/realtime"), {
            {QStringLiteral("type"), QStringLiteral("answer")},
            {QStringLiteral("sdp"), QString()},
        });
        QTRY_COMPARE_WITH_TIMEOUT(api.m_textMessages.size(), 1, 5000);
        const auto prompt = api.m_textMessages.last().second;
        QCOMPARE(prompt.value(QStringLiteral("type")).toString(), QStringLiteral("prompt"));
        QCOMPARE(prompt.value(QStringLiteral("prompt")).toString(), QStringLiteral("test prompt"));
        QCOMPARE(prompt.value(QStringLiteral("enhance_prompt")).toBool(), false);

        client.sendSetImage(QStringLiteral("data:image/jpeg;base64,YWJj"), QStringLiteral("image prompt"));
        QTRY_COMPARE_WITH_TIMEOUT(api.m_textMessages.size(), 2, 5000);
        const auto image = api.m_textMessages.last().second;
        QCOMPARE(image.value(QStringLiteral("type")).toString(), QStringLiteral("set_image"));
        QCOMPARE(image.value(QStringLiteral("image_data")).toString(), QStringLiteral("YWJj"));

        api.sendJson(QStringLiteral("/api/v1/realtime"), {
            {QStringLiteral("type"), QStringLiteral("error")},
            {QStringLiteral("error"), QStringLiteral("insufficient_credits")},
            {QStringLiteral("code"), QStringLiteral("insufficient_credits")},
        });
        QTRY_COMPARE_WITH_TIMEOUT(error.count(), 1, 5000);
        QCOMPARE(error.first().at(1).toString(), QStringLiteral("insufficient_credits"));
        client.disconnectFromProxy();
    }

    void session_manager_uses_livekit_handshake_and_ends_intent() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("rest-session-1"), QStringLiteral("lucy-2.6"), QStringLiteral("one-time-credential")), 100};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            if (request.path == QLatin1String("/api/v1/auth/me"))
                return MockResponse{200, R"({"id":"user-1","email":"user@example.com","credit_balance":1000,"bonus_balance":0,"tier":"free"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() {
            return fake;
        });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"), QStringLiteral("Character"), {}, QStringLiteral("prompt"));
        auth.applyOAuthTokens(QStringLiteral("access-token"), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        primeTestRates(backend); auth.applyBalance(1000, 0);
        QSignalSpy started(&session, &SessionManager::sessionStarted);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1, 5000);
        const auto startRequest = api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).first();
        const auto startBody = QJsonDocument::fromJson(startRequest.body).object();
        QCOMPARE(startBody.value(QStringLiteral("model")).toString(), QStringLiteral("lucy-2.6"));
        QCOMPARE(startBody.value(QStringLiteral("character_id")).toString(), QStringLiteral("character-1"));
        QCOMPARE(startBody.value(QStringLiteral("tier")).toString(), QStringLiteral("standard"));
        QCOMPARE(startRequest.headers.value(QStringLiteral("authorization")), QByteArray("Bearer access-token"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(started.count(), 1, 5000);
        QCOMPARE(fake->config.baseUrl, testRealtimeUrl(startRequest));
        QCOMPARE(fake->config.credential, QStringLiteral("one-time-credential"));
        QCOMPARE(fake->config.intentId, QStringLiteral("rest-session-1"));
        QCOMPARE(fake->config.model, QStringLiteral("lucy-2.6"));
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/realtime")).size(), 0);
        auto lastPrompt = [&fake]() {
            return fake->prompts.isEmpty() ? QString() : fake->prompts.last();
        };
        session.setIdentityLockEnabled(false);
        session.setActivePrompt(QStringLiteral("base"));
        session.setScenePrompt(QStringLiteral("space station"));
        session.setSceneEnabled(true);
        QTRY_VERIFY_WITH_TIMEOUT(lastPrompt().contains(QStringLiteral("set in space station")), 5000);
        session.setSceneEnabled(false);
        QTRY_COMPARE_WITH_TIMEOUT(lastPrompt(), QStringLiteral("base"), 5000);
        session.setIdentityLockEnabled(true);
        QTRY_VERIFY_WITH_TIMEOUT(lastPrompt().contains(QStringLiteral("real face, identity")), 5000);
        session.setHdActive(true);
        QVERIFY(!session.hdActive());
        session.stopSession();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/end")).size(), 1, 5000);
        const auto endBody = QJsonDocument::fromJson(api.requestsFor(QStringLiteral("/api/v1/streaming/end")).first().body).object();
        QCOMPARE(endBody.value(QStringLiteral("session_id")).toString(), QStringLiteral("rest-session-1"));
        QCOMPARE(endBody.value(QStringLiteral("reason")).toString(), QStringLiteral("client"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->disconnectThread != nullptr, 5000);
        QVERIFY(!session.isActive());
    }

    void fresh_defaults_transform_face_and_body() {
        ConfigManager config;
        QVERIFY(!config.identityLockDefault());
        AuthManager auth(&config, nullptr);
        DecartLiveKitSession signaling;
        SessionManager session(&auth, &config, nullptr, &signaling);
        QVERIFY(!session.identityLockEnabled());

        QFile promptFile(QStringLiteral(QT_TESTCASE_SOURCEDIR) + QStringLiteral("/qml/dashboard/CustomizeForm.qml"));
        QVERIFY(promptFile.open(QIODevice::ReadOnly | QIODevice::Text));
        const QString source = QString::fromUtf8(promptFile.readAll());
        QVERIFY(source.contains(QStringLiteral("Substitute the person in the video with the character shown in the reference image, replacing their entire appearance, including face and body.")));
        QVERIFY(source.contains(QStringLiteral("Restyle the entire scene, including the person's face and body")));
        QVERIFY(!source.contains(QStringLiteral("preserving their identity and facial features")));
    }

    void canceled_image_encode_job_cannot_deliver_or_crash() {
        QThreadPool *pool = QThreadPool::globalInstance();
        const int previousMaxThreadCount = pool->maxThreadCount();
        QSemaphore blockerStarted;
        QSemaphore unblock;
        pool->setMaxThreadCount(1);
        auto restorePool = qScopeGuard([&]() {
            unblock.release();
            pool->waitForDone(5000);
            pool->setMaxThreadCount(previousMaxThreadCount);
        });
        pool->start([&]() {
            blockerStarted.release();
            unblock.acquire();
        });
        QVERIFY(blockerStarted.tryAcquire(1, 5000));

        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        const QString firstPath = directory.filePath(QStringLiteral("first.png"));
        const QString secondPath = directory.filePath(QStringLiteral("second.png"));
        QImage firstImage(8, 8, QImage::Format_RGBA8888);
        firstImage.fill(Qt::red);
        QImage secondImage(8, 8, QImage::Format_RGBA8888);
        secondImage.fill(Qt::blue);
        QVERIFY(firstImage.save(firstPath));
        QVERIFY(secondImage.save(secondPath));

        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("cancel-image-job")), 0};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() {
            return fake;
        });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-0"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);

        session.setActiveCharacter(QStringLiteral("character-a"), QStringLiteral("A"), firstPath,
                                   QStringLiteral("first"));
        session.setActiveCharacter(QStringLiteral("character-b"), QStringLiteral("B"), secondPath,
                                   QStringLiteral("second"));
        QTest::qWait(100);
        QCOMPARE(fake->images.size(), 0);
        unblock.release();
        QTRY_COMPARE_WITH_TIMEOUT(fake->images.size(), 1, 5000);
        QVERIFY(!fake->prompts.isEmpty());
        QVERIFY(fake->prompts.last().contains(QStringLiteral("second")));
        QVERIFY(!fake->prompts.join(QLatin1Char('\n')).contains(QStringLiteral("first")));
        QVERIFY(pool->waitForDone(5000));
        pool->setMaxThreadCount(previousMaxThreadCount);
        session.stopSession();
    }


    void livekit_handshake_sets_model_dimensions_and_credential() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("livekit-rest-session"), QStringLiteral("lucy-2.1")), 0};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() {
            return fake;
        });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(QStringLiteral("access-token"), QStringLiteral("refresh-token"), 900);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);
        QCOMPARE(fake->config.credential, QStringLiteral("fresh-credential"));
        QCOMPARE(fake->config.model, QStringLiteral("lucy-2.1"));
        QCOMPARE(fake->config.width, 1088);
        QCOMPARE(fake->config.height, 624);
        QCOMPARE(fake->config.fps, 30);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/webrtc/ice-servers")).size(), 0);
        session.stopSession();
    }


void untrusted_realtime_endpoint_is_rejected() {
        for (int testCase = 0; testCase < 2; ++testCase) {
            LoopbackApi api;
            QVERIFY(api.start());
            const quint16 wrongPort = api.port() == 65535 ? 1 : api.port() + 1;
            const QString endpoint = testCase == 0
                ? QStringLiteral("ws://attacker.example/api/v1/realtime")
                : QStringLiteral("ws://127.0.0.1:%1/api/v1/realtime").arg(wrongPort);
            api.responder = [&endpoint](const RecordedRequest &request) {
                if (request.path == QLatin1String("/api/v1/streaming/session-start")) {
                    const QJsonObject body{
                        {QStringLiteral("session_id"), QStringLiteral("hostile-realtime")},
                        {QStringLiteral("model"), QStringLiteral("lucy-2.6")},
                        {QStringLiteral("realtime_base_url"), endpoint},
                        {QStringLiteral("api_key"), QStringLiteral("stolen-credential")},
                    };
                    return MockResponse{200, QJsonDocument(body).toJson(QJsonDocument::Compact), 0};
                }
                if (request.path == QLatin1String("/api/v1/health"))
                    return MockResponse{200, R"({"version":"1.8.0"})", 0};
                return MockResponse{};
            };
            ConfigManager config;
            BackendClient backend;
            backend.setBaseUrl(api.baseUrl());
            AuthManager auth(&config, &backend);
            DecartLiveKitSession signaling;
            auto fake = std::make_shared<FakeDecartDriver>();
            signaling.setDriverFactory([&fake]() {
                return fake;
            });
            SessionManager session(&auth, &config, &backend, &signaling);
            session.setActiveCharacter(QStringLiteral("character-1"));
            auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                                  QStringLiteral("user@example.com"));
            primeTestRates(backend); auth.applyBalance(1000, 0);
            session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
            QTRY_COMPARE_WITH_TIMEOUT(session.statusEnum(), SessionManager::Status::Error, 5000);
            QVERIFY(!fake->connected);
            QCOMPARE(session.errorKind(), SessionManager::ErrorKind::Connection);
        }
    }

    void rejected_session_start_never_opens_realtime() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{402, R"({"error":"insufficient_credits","message":"insufficient credits"})", 0};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(QStringLiteral("access-token"), QStringLiteral("refresh-token"), 900);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        QSignalSpy error(&session, &SessionManager::error);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(!session.isActive(), 5000);
        QTRY_COMPARE_WITH_TIMEOUT(error.count(), 1, 5000);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/realtime")).size(), 0);
        QCOMPARE(session.statusEnum(), SessionManager::Status::InsufficientCredits);
        QCOMPARE(session.errorKind(), SessionManager::ErrorKind::Credits);
    }

    void cancelled_session_start_fences_late_success() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, R"({"session_id":"late-rest-session","model":"lucy-2.6"})", 200};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(QStringLiteral("access-token"), QStringLiteral("refresh-token"), 900);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1, 5000);
        session.stopSession();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/end")).size(), 1, 5000);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/realtime")).size(), 0);
        const auto endBody = QJsonDocument::fromJson(api.requestsFor(QStringLiteral("/api/v1/streaming/end")).first().body).object();
        QCOMPARE(endBody.value(QStringLiteral("session_id")).toString(), QStringLiteral("late-rest-session"));
        QCOMPARE(endBody.value(QStringLiteral("reason")).toString(), QStringLiteral("superseded"));
    }

    void late_normal_start_is_ended_after_switch_to_direct_mode() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("late-normal-intent")), 400};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        const QString key = QStringLiteral("test-only-late-normal-direct-key");
        ConfigManager config;
        QVERIFY(config.saveCustomDecartKey(key));
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        primeTestRates(backend);
        auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1, 5000);
        QCOMPARE(fake->connectCalls, 0);

        // Switching modes fences the old request and starts a real direct
        // session before its delayed normal-mode REST response arrives.
        QVERIFY(config.setDirectDecartMode(true));
        session.applyCooldown(0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected && session.isActive(), 5000);
        QVERIFY(session.m_directSession);
        QCOMPARE(fake->config.credential, key);
        QVERIFY(fake->config.intentId.isEmpty());
        QCOMPARE(fake->connectCalls, 1);

        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/end")).size(), 1, 5000);
        const auto endBody = QJsonDocument::fromJson(
            api.requestsFor(QStringLiteral("/api/v1/streaming/end")).first().body).object();
        QCOMPARE(endBody.value(QStringLiteral("session_id")).toString(), QStringLiteral("late-normal-intent"));
        QCOMPARE(endBody.value(QStringLiteral("reason")).toString(), QStringLiteral("superseded"));
        QCOMPARE(fake->connectCalls, 1); // stale REST credentials never dialed
        QVERIFY(session.isActive());
        QVERIFY(fake->connected);
        session.stopSession();
        QTest::qWait(75);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/end")).size(), 1);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1);
    }

    void balance_socket_sends_keepalive() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        auth.applyOAuthTokens(QStringLiteral("access-token"), QStringLiteral("refresh-token"), 900);
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 1, 5000);
        QWebSocket *socket = auth.findChild<QWebSocket *>();
        QVERIFY(socket);
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::ConnectedState, 5000);
        QTRY_VERIFY_WITH_TIMEOUT([&api]() {
            return std::any_of(api.m_textMessages.cbegin(), api.m_textMessages.cend(), [](const auto &message) {
                return message.first == QLatin1String("/api/v1/ws")
                       && message.second.value(QStringLiteral("type")).toString() == QLatin1String("ping");
            });
        }(), 35000);
        auth.disconnectBalanceSocket();
    }

    void balance_reprobe_recovers_after_credit_replenishment() {
        LoopbackApi api;
        QVERIFY(api.start());
        int profileCalls = 0;
        api.responder = [&profileCalls](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/bootstrap"))
                return MockResponse{200, R"({"endpoints":{},"credits":{"min_credits_to_start":5.0}})", 0};
            if (request.path == QLatin1String("/api/v1/auth/me")) {
                ++profileCalls;
                return MockResponse{200, R"({"id":"user-1","email":"user@example.com","credit_balance":1000,"bonus_balance":0,"tier":"pro"})", 0};
            }
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        backend.fetchBootstrap();
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 1, 5000);
        QWebSocket *socket = auth.findChild<QWebSocket *>();
        QVERIFY(socket);
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::ConnectedState, 5000);
        api.sendJson(QStringLiteral("/api/v1/ws"), {
            {QStringLiteral("type"), QStringLiteral("force_disconnect")},
            {QStringLiteral("reason"), QStringLiteral("credits_depleted")},
        });
        api.closeWebSockets(QStringLiteral("/api/v1/ws"));
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::UnconnectedState, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/ws")).size() >= 2, 20000);
        QVERIFY(profileCalls > 0);
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::ConnectedState, 5000);
        auth.disconnectBalanceSocket();
    }

    void stream_url_masks_qml_secret_but_copy_preserves_function() {
        QTcpServer reservation;
        QVERIFY(reservation.listen(QHostAddress::LocalHost, 0));
        const quint16 port = reservation.serverPort();
        reservation.close();
        StreamServer server;
        server.setPort(port);
        const QUrl preStartUrl(server.url());
        const QString preStartToken = QUrlQuery(preStartUrl).queryItemValue(QStringLiteral("token"));
        QVERIFY(preStartToken.size() >= 16);
        server.copyStreamUrl();
        QCOMPARE(QGuiApplication::clipboard()->text(), preStartUrl.toString());
        QSignalSpy urlChanged(&server, &StreamServer::urlChanged);
        server.start();
        QVERIFY(server.running());
        QCOMPARE(urlChanged.count(), 1);
        const QUrl full(server.url());
        QCOMPARE(full, preStartUrl);
        const QString token = QUrlQuery(full).queryItemValue(QStringLiteral("token"));
        QCOMPARE(token, preStartToken);
        VirtualCameraHelper helper(&server);
        QCOMPARE(helper.obsBrowserSourceUrl(), server.urlDisplay());
        QVERIFY(!helper.obsBrowserSourceUrl().contains(token));
        helper.copyObsUrl();
        QCOMPARE(QGuiApplication::clipboard()->text(), server.url());

        QTcpSocket unauthorized;
        unauthorized.connectToHost(QHostAddress::LocalHost, port);
        QVERIFY(unauthorized.waitForConnected(1000));
        unauthorized.write("GET /stream HTTP/1.0\r\n\r\n");
        QTRY_VERIFY_WITH_TIMEOUT(unauthorized.bytesAvailable() > 0, 3000);
        QVERIFY(unauthorized.readAll().startsWith("HTTP/1.1 401"));
        unauthorized.disconnectFromHost();

        QTcpSocket authorized;
        authorized.connectToHost(QHostAddress::LocalHost, port);
        QVERIFY(authorized.waitForConnected(1000));
        const QByteArray target = full.path().toUtf8() + "?" + full.query().toUtf8();
        authorized.write("GET " + target + " HTTP/1.0\r\n\r\n");
        QTRY_VERIFY_WITH_TIMEOUT(authorized.bytesAvailable() > 0, 3000);
        QVERIFY(authorized.readAll().startsWith("HTTP/1.0 200"));
        authorized.disconnectFromHost();
        server.stop();
    }

    void orphan_recovery_never_clobbers_existing_recording() {
        ConfigManager config;
        BackendClient backend;
        RecordingManager manager(&config, &backend);
        const QString root = QStandardPaths::writableLocation(QStandardPaths::MoviesLocation)
                             + QStringLiteral("/LiveMorphAuditOrphan");
        struct Cleanup {
            QString path;
            ~Cleanup() { QDir(path).removeRecursively(); }
        } cleanup{root};
        QVERIFY(QDir().mkpath(root));
        manager.setOutputDirectory(root);
        const QString finalPath = root + QStringLiteral("/LiveMorph_existing.mp4");
        const QString partPath = finalPath + QStringLiteral(".part");
        auto write = [](const QString &path, const QByteArray &contents) {
            QFile file(path);
            if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate))
                return false;
            return file.write(contents) == contents.size();
        };
        auto read = [](const QString &path) {
            QFile file(path);
            if (!file.open(QIODevice::ReadOnly))
                return QByteArray();
            return file.readAll();
        };
        QVERIFY(write(finalPath, "original"));
        QVERIFY(write(partPath, "orphan"));
        manager.recoverOrphan(partPath);
        QCOMPARE(read(finalPath), QByteArray("original"));
        QVERIFY(!manager.lastRecordingPath().isEmpty());
        QVERIFY(manager.lastRecordingPath() != finalPath);
        QCOMPARE(read(manager.lastRecordingPath()), QByteArray("orphan"));
    }

    void user_character_crud_stays_synchronized() {
        CharacterCatalogModel model;
        model.load();
        QVariantMap server{
            {QStringLiteral("id"), QStringLiteral("server-1")},
            {QStringLiteral("name"), QStringLiteral("Local")},
            {QStringLiteral("prompt"), QStringLiteral("hello")},
            {QStringLiteral("image_url"), QString()},
            {QStringLiteral("is_favorite"), false},
        };
        model.mergeUserCharacters({server});
        const int serverIndex = model.indexOfId(QStringLiteral("server-1"));
        QVERIFY(serverIndex >= 0);
        QVERIFY(model.get(serverIndex).value(QStringLiteral("isUserOwned")).toBool());
        QSignalSpy create(&model, &CharacterCatalogModel::characterCreateRequested);
        const QString localId = model.addUserCharacter(QStringLiteral("Local"), {}, QStringLiteral("hello"));
        QVERIFY(localId.startsWith(QStringLiteral("preset-")));
        QCOMPARE(create.count(), 1);
        model.upsertUserCharacter(server);
        QCOMPARE(model.indexOfId(localId), -1);
        QVERIFY(model.indexOfId(QStringLiteral("server-1")) >= 0);
        QSignalSpy update(&model, &CharacterCatalogModel::characterUpdateRequested);
        model.renameCharacter(QStringLiteral("server-1"), QStringLiteral("Renamed"));
        QCOMPARE(update.count(), 1);
        QCOMPARE(update.first().at(0).toString(), QStringLiteral("server-1"));
        QCOMPARE(update.first().at(1).toString(), QStringLiteral("Renamed"));
        model.loadFromBackend({QVariantMap{
            {QStringLiteral("id"), QStringLiteral("global-1")},
            {QStringLiteral("name"), QStringLiteral("Global")},
            {QStringLiteral("prompt"), QStringLiteral("global prompt")},
            {QStringLiteral("category"), QStringLiteral("Fantasy")},
        }});
        QVERIFY(model.indexOfId(QStringLiteral("server-1")) >= 0);
        CharacterCatalogModel restored;
        restored.load();
        QVERIFY(restored.indexOfId(QStringLiteral("server-1")) >= 0);
        QSignalSpy deleted(&model, &CharacterCatalogModel::characterDeleteRequested);
        model.deleteCharacter(QStringLiteral("server-1"));
        QCOMPARE(deleted.count(), 1);
        const QString localOnly = model.addUserCharacter(QStringLiteral("Offline"), {}, QStringLiteral("offline prompt"));
        model.deleteCharacter(localOnly);
        QCOMPARE(deleted.count(), 1);
    }

    void stale_refresh_cannot_rearm_a_new_refresh() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/auth/refresh")) {
                const auto body = QJsonDocument::fromJson(request.body).object();
                const QString token = body.value(QStringLiteral("refresh_token")).toString();
                if (token == QLatin1String("old-refresh"))
                    return MockResponse{200, R"({"access_token":"old-access","refresh_token":"old-refresh-2","expires_in":900,"user":{"id":"old-user","credit_balance":1000,"bonus_balance":0}})", 100};
                return MockResponse{200, R"({"access_token":"new-access","refresh_token":"new-refresh-2","expires_in":900,"user":{"id":"new-user","credit_balance":1000,"bonus_balance":0}})", 2000};
            }
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        auth.applyOAuthTokens(QStringLiteral("old-access"), QStringLiteral("old-refresh"), 900);
        auth.refreshTokens();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/auth/refresh")).size(), 1, 5000);
        auth.signOut();
        auth.applyOAuthTokens(QStringLiteral("new-access"), QStringLiteral("new-refresh"), 900);
        auth.refreshTokens();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/auth/refresh")).size(), 2, 5000);
        for (int attempt = 0; attempt < 10 && api.requestsFor(QStringLiteral("/api/v1/auth/refresh")).size() == 2; ++attempt) {
            QTest::qWait(100);
            auth.refreshTokens();
        }
        QTest::qWait(2100);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/refresh")).size(), 2);
        QCOMPARE(auth.accessToken(), QStringLiteral("new-access"));
    }

    void oauth_state_survives_until_exchange_completes() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/auth/oauth/google/start")
                || request.path == QLatin1String("/api/v1/auth/oauth/google/status")
                || request.path == QLatin1String("/api/v1/health")
                || request.path == QLatin1String("/api/v1/auth/oauth/google/poll")
                || request.path == QLatin1String("/api/v1/auth/oauth/google/exchange")) {
                if (request.path == QLatin1String("/api/v1/auth/oauth/google/status"))
                    return MockResponse{200, R"({"enabled":true})", 0};
                if (request.path == QLatin1String("/api/v1/health"))
                    return MockResponse{200, R"({"version":"1.8.0"})", 0};
                if (request.path == QLatin1String("/api/v1/auth/oauth/google/start"))
                    return MockResponse{200, "{\"authorization_url\":\"https://127.0.0.1/oauth\",\"state\":\"state-1\",\"code_verifier\":\"verifier-1\"}", 0};
                if (request.path == QLatin1String("/api/v1/auth/oauth/google/poll"))
                    return MockResponse{200, R"({"ticket":"ticket-1"})", 1000};
                return MockResponse{200, R"({"access_token":"oauth-access","refresh_token":"oauth-refresh","expires_in":900,"user":{"id":"oauth-user","email":"oauth@example.com","credit_balance":1000,"bonus_balance":0}})", 300};
            }
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        backend.ping();
        QTRY_VERIFY_WITH_TIMEOUT(backend.reachable(), 5000);
        auth.signInWithGoogle();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/auth/oauth/google/poll")).size(), 1, 5000);
        QVERIFY(auth.verifyGoogleState(QStringLiteral("state-1")));
        auth.exchangeOAuthTicket(QStringLiteral("ticket-1"));
        QTRY_VERIFY_WITH_TIMEOUT(auth.isAuthenticated(), 5000);
        QVERIFY(!auth.verifyGoogleState(QStringLiteral("state-1")));
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/oauth/google/exchange")).size(), 1);
    }

    void timed_out_worker_thread_is_detached_and_reaped() {
        QObject owner;
        QThread *raw = new QThread(&owner);
        QPointer<QThread> thread(raw);
        QThread *closing = raw;
        QSemaphore entered;
        QSemaphore release;
        QObject worker;
        worker.moveToThread(raw);
        auto cleanup = qScopeGuard([&]() {
            release.release();
            LiveMorphThreading::stopThread(closing, 1000);
        });
        QMetaObject::invokeMethod(&worker, [&]() {
            entered.release();
            release.acquire();
        }, Qt::QueuedConnection);
        raw->start();
        QVERIFY(entered.tryAcquire(1, 5000));
        QElapsedTimer elapsed;
        elapsed.start();
        QVERIFY(!LiveMorphThreading::stopThread(closing, 20));
        QVERIFY(closing == nullptr);
        QVERIFY(elapsed.elapsed() < 5000);
        QVERIFY(thread);
        QVERIFY(thread->parent() == nullptr);
        release.release();
        QTRY_VERIFY_WITH_TIMEOUT(thread.isNull(), 5000);
        cleanup.dismiss();
    }

    void ice_urls_arrays_are_preserved_and_sanitized() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, QStringLiteral("{\"iceServers\":[{\"urls\":[\"stun:127.0.0.1:3478\",\"turn://user:pass@127.0.0.1:3478?transport=udp\"],\"username\":\"user\",\"credential\":\"pass\"},{\"urls\":\"stun:backup.example.com:3478\"}]}").toUtf8(), 0};
        };
        BackendClient client;
        client.setBaseUrl(api.baseUrl());
        client.fetchIceServers();
        QTRY_COMPARE_WITH_TIMEOUT(client.iceServerUrls().size(), 3, 5000);
        QCOMPARE(client.iceServerUrls().at(0), QStringLiteral("stun:127.0.0.1:3478"));
        QCOMPARE(client.iceServerUrls().at(1), QStringLiteral("turn://127.0.0.1:3478?transport=udp"));
        QCOMPARE(client.iceServerUrls().at(2), QStringLiteral("stun:backup.example.com:3478"));
        QCOMPARE(client.turnUser(), QStringLiteral("user"));
        QCOMPARE(client.turnCredential(), QStringLiteral("pass"));
    }

    void account_switch_fences_stale_responses_and_retries() {
        LoopbackApi api;
        QVERIFY(api.start());
        const QString tokenA = testJwt(QStringLiteral("account-a"));
        const QString tokenB = testJwt(QStringLiteral("account-b"));
        api.responder = [tokenA, tokenB](const RecordedRequest &request) {
            const QByteArray authorization = request.headers.value(QStringLiteral("authorization"));
            if (request.path == QLatin1String("/api/v1/credits/balance")) {
                if (authorization == QByteArray("Bearer ") + tokenA.toUtf8())
                    return MockResponse{200, R"({"credit_balance":1,"bonus_balance":0,"total":1})", 300};
                return MockResponse{200, R"({"credit_balance":2,"bonus_balance":0,"total":2})", 0};
            }
            if (request.path == QLatin1String("/api/v1/characters/mine" ) && request.method == QLatin1String("POST")) {
                if (authorization == QByteArray("Bearer ") + tokenA.toUtf8())
                    return MockResponse{401, R"({"error":"unauthorized"})", 0};
                return MockResponse{201, R"({"character":{"id":"b-character"}})", 0};
            }
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        BackendClient client;
        client.setBaseUrl(api.baseUrl());
        client.setAccessToken(tokenA);
        QSignalSpy balances(&client, &BackendClient::creditsBalanceReceived);
        client.fetchCreditsBalance();
        client.setAccessToken(tokenB);
        client.fetchCreditsBalance();
        QTRY_COMPARE_WITH_TIMEOUT(balances.count(), 1, 5000);
        QTest::qWait(400);
        QCOMPARE(balances.count(), 1);
        QCOMPARE(balances.first().first().toMap().value(QStringLiteral("total")).toInt(), 2);

        client.createUserCharacter(QStringLiteral("from-a"), QStringLiteral("prompt"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/characters/mine")).size(), 1, 5000);
        client.setAccessToken(tokenA);
        QTest::qWait(100);
        client.setAccessToken(tokenB);
        QTest::qWait(500);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/characters/mine")).size(), 1);
    }

    void settings_url_change_repoints_backend_and_bootstrap_does_not_revert() {
        LoopbackApi first;
        LoopbackApi second;
        QVERIFY(first.start());
        QVERIFY(second.start());
        second.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/bootstrap"))
                return MockResponse{200, QStringLiteral("{\"endpoints\":{\"api_base\":\"https://api.example.com\"},\"credits\":{},\"ui\":{}}").toUtf8(), 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        first.responder = second.responder;
        ConfigManager config;
        BackendClient client;
        QObject::connect(&config, &ConfigManager::apiBaseUrlChanged, &client, [&client, &config]() {
            client.setBaseUrl(config.apiBaseUrl());
        });
        client.setBaseUrl(first.baseUrl());
        config.setApiBaseUrl(second.baseUrl());
        QCOMPARE(client.baseUrl(), second.baseUrl());
        client.fetchBootstrap();
        QTRY_VERIFY_WITH_TIMEOUT(!client.lastBootstrap().isEmpty(), 5000);
        QCOMPARE(client.baseUrl(), second.baseUrl());

        QSettings settings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
        settings.remove(QStringLiteral("api/baseUrl"));
        settings.remove(QStringLiteral("api/baseUrlUserSet"));
        BackendClient adopted;
        adopted.setBaseUrl(first.baseUrl());
        adopted.fetchBootstrap();
        QTRY_VERIFY_WITH_TIMEOUT(!adopted.lastBootstrap().isEmpty(), 5000);
        QCOMPARE(adopted.baseUrl(), QStringLiteral("https://api.example.com"));
    }

    void signout_does_not_revoke_other_devices() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, R"({"ok":true})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        auth.applyOAuthTokens(testJwt(QStringLiteral("account-a")), QStringLiteral("refresh-a"), 900);
        auth.signOut();
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/auth/logout")).size(), 1, 5000);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/clear")).size(), 0);
    }

    void restored_jwt_uses_exp_for_refresh() {
        QSettings settings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
        settings.setValue(QStringLiteral("auth/authenticated"), true);
        settings.setValue(QStringLiteral("auth/userId"), QStringLiteral("user"));
        settings.setValue(QStringLiteral("auth/email"), QStringLiteral("user@example.com"));
        const qint64 nearExpiry = QDateTime::currentSecsSinceEpoch() + 45;
        SecureStore::write(QStringLiteral("access"), testJwt(QStringLiteral("user"), nearExpiry).toUtf8());
        SecureStore::write(QStringLiteral("refresh"), QByteArrayLiteral("refresh-token"));
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, R"({"version":"1.8.0"})", 5000};
        };
        ConfigManager nearConfig;
        BackendClient nearBackend;
        nearBackend.setBaseUrl(api.baseUrl());
        AuthManager nearAuth(&nearConfig, &nearBackend);
        QCOMPARE(nearAuth.refreshIntervalMs(), 0);

        const qint64 farExpiry = QDateTime::currentSecsSinceEpoch() + 3600;
        SecureStore::write(QStringLiteral("access"), testJwt(QStringLiteral("user"), farExpiry).toUtf8());
        ConfigManager farConfig;
        BackendClient farBackend;
        AuthManager farAuth(&farConfig, &farBackend);
        QVERIFY(qAbs(farAuth.refreshIntervalMs() - 3540000) < 3000);
    }

    void credit_depletion_stops_balance_reconnect_until_topup() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        auth.applyOAuthTokens(testJwt(QStringLiteral("account-a")), QStringLiteral("refresh-a"), 900);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 1, 5000);
        api.sendJson(QStringLiteral("/api/v1/ws"), {
            {QStringLiteral("type"), QStringLiteral("force_disconnect")},
            {QStringLiteral("reason"), QStringLiteral("credits_depleted")},
        });
        api.closeWebSockets(QStringLiteral("/api/v1/ws"));
        QTest::qWait(2500);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 1);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 2, 5000);
    }

    void non_credit_force_disconnect_does_not_reprobe_or_reconnect() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        auth.applyOAuthTokens(testJwt(QStringLiteral("account-a")), QStringLiteral("refresh-a"), 900);
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 1, 5000);
        QWebSocket *socket = auth.findChild<QWebSocket *>();
        QVERIFY(socket);
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::ConnectedState, 5000);
        api.sendJson(QStringLiteral("/api/v1/ws"), {
            {QStringLiteral("type"), QStringLiteral("force_disconnect")},
            {QStringLiteral("reason"), QStringLiteral("admin")},
        });
        api.closeWebSockets(QStringLiteral("/api/v1/ws"));
        QTRY_COMPARE_WITH_TIMEOUT(socket->state(), QAbstractSocket::UnconnectedState, 5000);
        const int profileRequests = api.requestsFor(QStringLiteral("/api/v1/auth/me")).size();
        QTest::qWait(10500);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/auth/me")).size(), profileRequests);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        QTest::qWait(2500);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/ws")).size(), 1);
        auth.disconnectBalanceSocket();
    }


    void reconnect_preserves_rest_intent() {
        LoopbackApi api;
        QVERIFY(api.start());
        WebRtcSignalingClient client;
        client.setAutoReconnect(true);
        client.connectToProxy(api.baseUrl(), QStringLiteral("access-token"),
                              QStringLiteral("lucy-2.1"), QStringLiteral("standard"), QStringLiteral("rest-intent-1"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/realtime")).size(), 1, 5000);
        api.closeWebSockets(QStringLiteral("/api/v1/realtime"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/realtime")).size(), 2, 5000);
        const auto requests = api.requestsFor(QStringLiteral("/api/v1/realtime"));
        const QUrlQuery query(QUrl(requests.last().target));
        QCOMPARE(query.queryItemValue(QStringLiteral("session_id")), QStringLiteral("rest-intent-1"));
        client.disconnectFromProxy();
    }

    void recording_directory_resolves_relative_to_movies() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/recordings/directory"))
                return MockResponse{200, R"({"directory":"Videos/LiveMorph"})", 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        RecordingManager manager(&config, &backend);
        backend.getRecordingsDirectory();
        QTRY_VERIFY_WITH_TIMEOUT(!manager.outputDirectory().isEmpty(), 5000);
        QVERIFY(QDir(manager.outputDirectory()).isAbsolute());
        QVERIFY(manager.outputDirectory().endsWith(QStringLiteral("/Videos/LiveMorph")));
    }

    void livekit_start_uses_rest_credential_without_ice_prefetch() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("automatic-livekit-session"), QStringLiteral("lucy-2.6"), QStringLiteral("fresh-livekit-credential")), 0};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() {
            return fake;
        });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/webrtc/ice-servers")).size(), 0);
        QCOMPARE(fake->config.credential, QStringLiteral("fresh-livekit-credential"));
        QCOMPARE(fake->config.model, QStringLiteral("lucy-2.6"));
        session.stopSession();
    }


    void stale_session_start_failure_cannot_cancel_newer_request() {
        LoopbackApi api;
        QVERIFY(api.start());
        int startRequests = 0;
        api.responder = [&startRequests](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start")) {
                ++startRequests;
                if (startRequests == 1)
                    return MockResponse{500, R"({"error":"internal","message":"old failure"})", 250};
                return MockResponse{200, R"({"session_id":"new-session","model":"lucy-2.6"})", 50};
            }
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        backend.setAccessToken(testJwt(QStringLiteral("user-1")));
        QSignalSpy started(&backend, &BackendClient::streamingSessionStarted);
        QSignalSpy failed(&backend, &BackendClient::streamingSessionStartFailed);
        const quint64 firstId = backend.startStreamingSession(QStringLiteral("lucy-2.6"), QString(), QStringLiteral("standard"));
        const quint64 secondId = backend.startStreamingSession(QStringLiteral("lucy-2.6"), QString(), QStringLiteral("standard"));
        QVERIFY(secondId > firstId);
        QTRY_COMPARE_WITH_TIMEOUT(started.count(), 1, 5000);
        QCOMPARE(started.first().at(0).toULongLong(), secondId);
        QTest::qWait(400);
        QCOMPARE(failed.count(), 0);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 2);
    }

    void local_rate_limit_completes_matching_session_start_as_failed() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &) {
            return MockResponse{200, R"({"session_id":"rate-session","model":"lucy-2.6"})", 0};
        };
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        QSignalSpy failed(&backend, &BackendClient::streamingSessionStartFailed);
        quint64 lastId = 0;
        for (int index = 0; index < 31; ++index)
            lastId = backend.startStreamingSession(QStringLiteral("lucy-2.6"), QString(), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(failed.count(), 1, 5000);
        QCOMPARE(failed.first().at(0).toULongLong(), lastId);
        QTRY_VERIFY_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size()
                                 + api.requestsFor(QStringLiteral("/api/v1/health")).size() == 30, 5000);
        const auto sessionRequests = api.requestsFor(QStringLiteral("/api/v1/streaming/session-start"));
        QVERIFY(!sessionRequests.isEmpty());
        QVERIFY(sessionRequests.size() < 30);
    }

    void failed_token_rotation_completes_matching_session_start_as_failed() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{401, R"({"error":"unauthorized"})", 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        backend.setAccessToken(testJwt(QStringLiteral("user-1")));
        QSignalSpy failed(&backend, &BackendClient::streamingSessionStartFailed);
        const quint64 requestId = backend.startStreamingSession(QStringLiteral("lucy-2.6"), QString(), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(failed.count(), 1, 15000);
        QCOMPARE(failed.first().at(0).toULongLong(), requestId);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1);
    }

    void pre_answer_latest_target_wins() {
        LoopbackApi api;
        QVERIFY(api.start());
        {
            WebRtcSignalingClient client;
            client.connectToProxy(api.baseUrl(), QStringLiteral("access-token"), QStringLiteral("lucy-2.6"));
            QTRY_VERIFY_WITH_TIMEOUT(client.isConnected(), 5000);
            client.sendSetImage(QStringLiteral("b2xk"), QStringLiteral("old image prompt"));
            client.sendPrompt(QStringLiteral("latest prompt"), false);
            api.sendJson(QStringLiteral("/api/v1/realtime"), {
                {QStringLiteral("type"), QStringLiteral("answer")},
                {QStringLiteral("sdp"), QString()},
            });
            QTRY_COMPARE_WITH_TIMEOUT(api.m_textMessages.size(), 1, 5000);
            const QJsonObject message = api.m_textMessages.first().second;
            QCOMPARE(message.value(QStringLiteral("type")).toString(), QStringLiteral("prompt"));
            QCOMPARE(message.value(QStringLiteral("prompt")).toString(), QStringLiteral("latest prompt"));
            QCOMPARE(message.value(QStringLiteral("enhance_prompt")).toBool(), false);
            client.disconnectFromProxy();
        }
        api.closeWebSockets(QStringLiteral("/api/v1/realtime"));
        api.m_textMessages.clear();
        {
            WebRtcSignalingClient client;
            client.connectToProxy(api.baseUrl(), QStringLiteral("access-token"), QStringLiteral("lucy-2.6"));
            QTRY_VERIFY_WITH_TIMEOUT(client.isConnected(), 5000);
            client.sendSetImage(QStringLiteral("Zmlyc3Q="), QStringLiteral("old prompt"));
            client.sendSetImage(QStringLiteral("c2Vjb25k"), QStringLiteral("latest image prompt"), false);
            api.sendJson(QStringLiteral("/api/v1/realtime"), {
                {QStringLiteral("type"), QStringLiteral("answer")},
                {QStringLiteral("sdp"), QString()},
            });
            QTRY_COMPARE_WITH_TIMEOUT(api.m_textMessages.size(), 1, 5000);
            const QJsonObject message = api.m_textMessages.first().second;
            QCOMPARE(message.value(QStringLiteral("type")).toString(), QStringLiteral("set_image"));
            QCOMPARE(message.value(QStringLiteral("image_data")).toString(), QStringLiteral("c2Vjb25k"));
            QCOMPARE(message.value(QStringLiteral("prompt")).toString(), QStringLiteral("latest image prompt"));
            QCOMPARE(message.value(QStringLiteral("enhance_prompt")).toBool(), false);
            client.disconnectFromProxy();
        }
    }

    void outgoing_signaling_cap_reports_backpressure_without_sending() {
        LoopbackApi api;
        QVERIFY(api.start());
        WebRtcSignalingClient client;
        client.connectToProxy(api.baseUrl(), QStringLiteral("access-token"), QStringLiteral("lucy-2.6"));
        QTRY_VERIFY_WITH_TIMEOUT(client.isConnected(), 5000);
        QSignalSpy errors(&client, &WebRtcSignalingClient::errorOccurred);
        client.sendOffer(QString(9 * 1024 * 1024, QLatin1Char('x')));
        QTRY_COMPARE_WITH_TIMEOUT(errors.count(), 1, 5000);
        QCOMPARE(errors.first().at(1).toString(), QStringLiteral("outbound_backpressure"));
        QTest::qWait(100);
        QVERIFY(api.m_textMessages.isEmpty());
        client.disconnectFromProxy();
    }

    void revoked_sessions_and_intents_are_terminal_without_reconnect() {
        const QStringList codes{QStringLiteral("session_revoked"), QStringLiteral("intent_ended")};
        for (const QString &code : codes) {
            LoopbackApi api;
            QVERIFY(api.start());
            api.responder = [](const RecordedRequest &request) {
                if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                    return MockResponse{200, sessionStartResponse(request, QStringLiteral("terminal-session")), 0};
                if (request.path == QLatin1String("/api/v1/health"))
                    return MockResponse{200, R"({"version":"1.8.0"})", 0};
                return MockResponse{};
            };
            ConfigManager config;
            BackendClient backend;
            backend.setBaseUrl(api.baseUrl());
            AuthManager auth(&config, &backend);
            DecartLiveKitSession signaling;
            auto fake = std::make_shared<FakeDecartDriver>();
            signaling.setDriverFactory([&fake]() {
                return fake;
            });
            SessionManager session(&auth, &config, &backend, &signaling);
            auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                                  QStringLiteral("user@example.com"));
            primeTestRates(backend); auth.applyBalance(1000, 0);
            session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
            QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);
            fake->callbacks.onError(code, code);
            QTRY_VERIFY_WITH_TIMEOUT(!session.isActive(), 5000);
            QTest::qWait(3500);
            QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1);
        }
    }


    void platform_budget_error_does_not_enter_credit_purchase_state() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("budget-session")), 0};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() {
            return fake;
        });
        SessionManager session(&auth, &config, &backend, &signaling);
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        primeTestRates(backend); auth.applyBalance(1000000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);
        fake->callbacks.onError(QStringLiteral("platform_budget_exhausted"), QStringLiteral("platform_budget_exhausted"));
        QTRY_VERIFY_WITH_TIMEOUT(!session.isActive(), 5000);
        QCOMPARE(session.statusEnum(), SessionManager::Status::Error);
        QVERIFY(session.errorKind() != SessionManager::ErrorKind::Credits);
        QCOMPARE(auth.creditBalance(), 1000000.0);
        QTest::qWait(3500);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1);
    }

    void malformed_profile_response_preserves_valid_profile_and_balance() {
        LoopbackApi api;
        QVERIFY(api.start());
        int profileRequests = 0;
        api.responder = [&profileRequests](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/auth/me")) {
                ++profileRequests;
                if (profileRequests == 1)
                    return MockResponse{200, R"({"id":"account-a","email":"user@example.com","display_name":"Valid Name","credit_balance":123.5,"bonus_balance":45.5,"tier":"pro"})", 0};
                if (profileRequests == 2)
                    return MockResponse{200, R"({"id":"account-a","email":"user@example.com","credit_balance":"invalid","bonus_balance":-10})", 0};
                if (profileRequests == 3)
                    return MockResponse{200, R"({"credit_balance":0,"bonus_balance":0})", 0};
                if (profileRequests == 4)
                    return MockResponse{200, R"({"id":"account-a","email":"user@example.com","display_name":"Updated Name","credit_balance":123.5,"bonus_balance":45.5,"tier":"pro"})", 0};
                return MockResponse{200, R"({"id":"account-a","email":"updated@example.com","display_name":"Updated Name","credit_balance":123.5,"bonus_balance":45.5,"tier":"pro"})", 0};
            }
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        auth.applyOAuthTokens(testJwt(QStringLiteral("account-a")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        QSignalSpy profileChanged(&auth, &AuthManager::profileChanged);
        QTRY_COMPARE_WITH_TIMEOUT(auth.displayName(), QStringLiteral("Valid Name"), 5000);
        QCOMPARE(auth.creditBalance(), 123.5);
        QCOMPARE(auth.bonusBalance(), 45.5);
        QCOMPARE(auth.tier(), QStringLiteral("pro"));
        auth.refreshProfile();
        QTRY_COMPARE_WITH_TIMEOUT(profileRequests, 2, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(profileChanged.count(), 2, 5000);
        QCOMPARE(auth.displayName(), QStringLiteral("Valid Name"));
        QCOMPARE(auth.creditBalance(), 123.5);
        QCOMPARE(auth.bonusBalance(), 45.5);
        QCOMPARE(auth.tier(), QStringLiteral("pro"));
        auth.refreshProfile();
        QTRY_COMPARE_WITH_TIMEOUT(profileRequests, 3, 5000);
        QTest::qWait(100);
        QCOMPARE(auth.displayName(), QStringLiteral("Valid Name"));
        QCOMPARE(auth.creditBalance(), 123.5);
        QCOMPARE(auth.bonusBalance(), 45.5);
        QCOMPARE(auth.tier(), QStringLiteral("pro"));
        QCOMPARE(profileChanged.count(), 2);
        auth.refreshProfile();
        QTRY_COMPARE_WITH_TIMEOUT(profileRequests, 4, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(auth.displayName(), QStringLiteral("Updated Name"), 5000);
        QTRY_COMPARE_WITH_TIMEOUT(profileChanged.count(), 3, 5000);
        auth.refreshProfile();
        QTRY_COMPARE_WITH_TIMEOUT(profileRequests, 5, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(auth.email(), QStringLiteral("updated@example.com"), 5000);
        QTRY_COMPARE_WITH_TIMEOUT(profileChanged.count(), 4, 5000);
        QCOMPARE(auth.creditBalance(), 123.5);
        QCOMPARE(auth.bonusBalance(), 45.5);
        QCOMPARE(auth.tier(), QStringLiteral("pro"));
    }

    void livekit_disconnect_runs_on_driver_worker_thread() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("teardown-session")), 0};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() {
            return fake;
        });
        SessionManager session(&auth, &config, &backend, &signaling);
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);
        QThread *guiThread = QThread::currentThread();
        session.stopSession();
        QTRY_VERIFY_WITH_TIMEOUT(fake->disconnectThread != nullptr, 10000);
        QVERIFY(fake->disconnectThread != guiThread);
    }


    void recorder_close_timeout_detaches_without_expired_stack_captures() {
        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        const QString output = directory.filePath(QStringLiteral("bounded-close.webm"));
        MorphRecorder recorder;
        QString error;
        if (!recorder.open(output, 30, 1000, &error))
            QSKIP(qPrintable(QStringLiteral("No recorder encoder available: %1").arg(error)));
        QImage frame(32, 32, QImage::Format_RGB888);
        frame.fill(Qt::black);
        recorder.appendFrame(frame);
        QTest::qWait(100);
        QThread *workerThread = recorder.findChild<QThread *>();
        QVERIFY(workerThread != nullptr);
        QPointer<QThread> threadGuard(workerThread);
        QObject *blocker = new QObject;
        blocker->moveToThread(workerThread);
        QObject::connect(workerThread, &QThread::finished, blocker, &QObject::deleteLater);
        QSemaphore entered;
        QSemaphore release;
        QMetaObject::invokeMethod(blocker, [&entered, &release]() {
            entered.release();
            release.acquire();
        }, Qt::QueuedConnection);
        QVERIFY(entered.tryAcquire(1, 5000));
        QElapsedTimer elapsed;
        elapsed.start();
        QVERIFY(!recorder.close(&error));
        QVERIFY(elapsed.elapsed() >= 2500);
        QVERIFY(elapsed.elapsed() < 10000);
        QVERIFY(!recorder.active());
        release.release();
        QTRY_VERIFY_WITH_TIMEOUT(threadGuard.isNull(), 10000);
        QVERIFY(QFileInfo::exists(output + QStringLiteral(".part")));
    }

    void camera_preview_binding_preserves_morph_frame_delivery() {
        CameraManager manager;
        manager.addFrameConsumer();
        manager.m_frameThrottle.invalidate();
        QVideoFrameInput input;
        manager.m_session.setVideoFrameInput(&input);
        QVideoSink preview;
        manager.bindVideoOutput(&preview);
        QSignalSpy frames(&manager, &CameraManager::frameReady);
        QImage image(64, 64, QImage::Format_RGBA8888);
        image.fill(QColor(12, 34, 56, 255));
        input.sendVideoFrame(QVideoFrame(image));
        QTRY_COMPARE_WITH_TIMEOUT(frames.count(), 1, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(preview.videoFrame().isValid(), 5000);
        QVERIFY(manager.m_session.videoSink() == manager.videoSink());
        QCOMPARE(preview.videoFrame().toImage().pixelColor(0, 0), QColor(12, 34, 56, 255));
    }

    void livekit_adapter_forwards_state_frames_and_disconnect() {
        DecartLiveKitSession session;
        auto fake = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([&fake]() {
            return fake;
        });
        session.sendPrompt(QStringLiteral("initial"), false);
        session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                               QStringLiteral("credential"), QStringLiteral("lucy-2.6"),
                               QStringLiteral("standard"), QStringLiteral("intent-1"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), 5000);
        QCOMPARE(fake->config.prompt, QStringLiteral("initial"));
        QCOMPARE(fake->config.enhance, false);
        session.sendPrompt(QStringLiteral("next"), true);
        QTRY_VERIFY_WITH_TIMEOUT(fake->prompts.contains(QStringLiteral("next")), 5000);
        QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
        QImage image(4, 4, QImage::Format_RGBA8888);
        image.fill(QColor(12, 34, 56, 255));
        session.pushFrame(QVideoFrame(image));
        QTRY_VERIFY_WITH_TIMEOUT(fake->captureCount() > 0, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(frames.count() > 0, 5000);
        QCOMPARE(fake->capturedAt(0).pixelColor(0, 0), QColor(12, 34, 56, 255));
        QVideoSink aux;
        session.addAuxSink(&aux);
        session.pushFrame(QVideoFrame(image));
        QTRY_VERIFY_WITH_TIMEOUT(aux.videoFrame().isValid(), 5000);
        session.stop();
        QTRY_VERIFY_WITH_TIMEOUT(fake->disconnectThread != nullptr, 5000);
        QVERIFY(!session.isRunning());
    }


    void livekit_capture_conversion_runs_off_gui_thread() {
        DecartLiveKitSession session;
        auto fake = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([&fake]() {
            return fake;
        });
        session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                               QStringLiteral("credential"), QStringLiteral("lucy-2.6"),
                               QStringLiteral("standard"), QStringLiteral("intent-1"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), 5000);
        const QVideoFrameFormat format(QSize(4, 4), QVideoFrameFormat::Format_RGBA8888);
        auto buffer = std::make_unique<TrackingVideoBuffer>(format);
        auto *tracking = buffer.get();
        session.pushFrame(QVideoFrame(std::move(buffer)));
        QTRY_VERIFY_WITH_TIMEOUT(fake->captureCount() > 0, 5000);
        QVERIFY(tracking->mapCount() > 0);
        QVERIFY(tracking->mapThread() != nullptr);
        QVERIFY(tracking->mapThread() != QThread::currentThread());
        QVERIFY(fake->firstCaptureThread() != nullptr);
        QVERIFY(fake->firstCaptureThread() != QThread::currentThread());
        QCOMPARE(fake->capturedAt(0).pixelColor(0, 0), QColor(12, 34, 56, 255));
        session.stop();
    }

    void reconnects_preserve_single_camera_consumer() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("reconnect-consumer")), 0};
            if (request.path == QLatin1String("/api/v1/health"))
                return MockResponse{200, R"({"version":"1.8.0"})", 0};
            return MockResponse{};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        CameraManager camera;
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() {
            return fake;
        });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setCameraManager(&camera);
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900,
                              QStringLiteral("user@example.com"));
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->connected, 5000);
        for (int index = 0; index < 3; ++index)
            fake->callbacks.onState(QStringLiteral("connected"));
        QTRY_COMPARE_WITH_TIMEOUT(camera.m_frameConsumers.load(), 1, 5000);
        session.stopSession();
        QTRY_COMPARE_WITH_TIMEOUT(camera.m_frameConsumers.load(), 0, 5000);
    }

    void livekit_capture_continues_while_prompt_blocks() {
        DecartLiveKitSession session;
        auto fake = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([&fake]() {
            return fake;
        });
        session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                               QStringLiteral("credential"), QStringLiteral("lucy-2.6"),
                               QStringLiteral("standard"), QStringLiteral("intent-1"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), 5000);
        {
            std::lock_guard lock(fake->promptMutex);
            fake->blockPrompt = true;
        }
        QScopeGuard cleanup([&]() {
            {
                std::lock_guard lock(fake->promptMutex);
                fake->blockPrompt = false;
                fake->promptCondition.notify_all();
            }
            session.stop();
        });
        session.sendPrompt(QStringLiteral("blocking"), false);
        QTRY_VERIFY_WITH_TIMEOUT(fake->promptCallCount() > 0, 5000);
        for (int index = 0; index < 3; ++index) {
            QImage image(4, 4, QImage::Format_RGBA8888);
            image.fill(QColor(20 + index * 40, 30, 60, 255));
            session.pushFrame(QVideoFrame(image));
            QThread::msleep(40);
        }
        QTRY_VERIFY_WITH_TIMEOUT(fake->captureCount() >= 3, 5000);
        QCOMPARE(fake->capturedAt(fake->captureCount() - 1).pixelColor(0, 0), QColor(100, 30, 60, 255));
    }

#ifdef LIVEMORPH_WITH_DECART
    void livekit_rgba_normalization_preserves_geometry_and_pixels() {
        QImage input(2, 4, QImage::Format_RGBA8888);
        input.fill(QColor(10, 20, 30, 255));
        const QImage normalized = DecartCppDriver::normalizeFrame(input, 4, 4);
        QCOMPARE(normalized.width(), 4);
        QCOMPARE(normalized.height(), 4);
        QCOMPARE(normalized.format(), QImage::Format_RGBA8888);
        QCOMPARE(normalized.pixelColor(1, 1), QColor(10, 20, 30, 255));
    }

#endif

    void slow_sdk_handshake_is_not_superseded_at_fifteen_seconds() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("slow-handshake")), 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        fake->connectDelayMs = 16000;
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(fake->connectCalls, 1, 5000);
        QTest::qWait(15500);
        QVERIFY(session.isActive());
        QVERIFY(!session.m_reconnectTimer.isActive());
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1);
        QTRY_VERIFY_WITH_TIMEOUT(session.signalingConnected(), 5000);
        QCOMPARE(fake->connectCalls, 1);
        QCOMPARE(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 1);
        session.stopSession();
    }

    void queue_progress_extends_sdk_handshake_deadline() {
        LoopbackApi api;
        QVERIFY(api.start());
        api.responder = [](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start"))
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("queued-handshake")), 0};
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        fake->autoConnect = false;
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(fake->connectCalls, 1, 5000);
        session.m_connectWatchdog.start(100);
        fake->callbacks.onQueuePosition(4, 9);
        QTRY_COMPARE_WITH_TIMEOUT(session.queuePosition(), 4, 5000);
        QCOMPARE(session.queueSize(), 9);
        QVERIFY(session.m_connectWatchdog.remainingTime() > 50000);
        QVERIFY(!session.m_reconnectTimer.isActive());
        QCOMPARE(session.statusEnum(), SessionManager::Status::Connecting);
        fake->callbacks.onState(QStringLiteral("connected"));
        QTRY_VERIFY_WITH_TIMEOUT(session.signalingConnected(), 5000);
        session.stopSession();
    }

    void generating_state_does_not_reinitialize_connection_or_frames() {
        const QString key = QStringLiteral("test-only-generating-decart-credential");
        ConfigManager config;
        QVERIFY(config.saveCustomDecartKey(key));
        QVERIFY(config.setDirectDecartMode(true));
        BackendClient backend;
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"), QStringLiteral("Character"), {}, QStringLiteral("prompt"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        QSignalSpy started(&session, &SessionManager::sessionStarted);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(session.signalingConnected(), 5000);
        QImage image(4, 4, QImage::Format_RGBA8888);
        image.fill(Qt::red);
        signaling.pushFrame(QVideoFrame(image));
        QTRY_VERIFY_WITH_TIMEOUT(session.framesProcessed() > 0, 5000);
        const int frames = session.framesProcessed();
        const int promptCalls = fake->promptCallCount();
        fake->callbacks.onState(QStringLiteral("generating"));
        QTRY_COMPARE_WITH_TIMEOUT(session.statusEnum(), SessionManager::Status::Generating, 5000);
        QVERIFY(session.framesProcessed() >= frames);
        QCOMPARE(fake->promptCallCount(), promptCalls);
        QCOMPARE(started.count(), 1);
        fake->callbacks.onState(QStringLiteral("connected"));
        QTRY_COMPARE_WITH_TIMEOUT(session.statusEnum(), SessionManager::Status::Connected, 5000);
        QVERIFY(session.framesProcessed() >= frames);
        QCOMPARE(fake->promptCallCount(), promptCalls);
        QCOMPARE(started.count(), 1);
        session.stopSession();
    }

    void explicit_stop_clears_pending_target_before_fresh_direct_session() {
        const QString key = QStringLiteral("test-only-fresh-decart-credential");
        const QString oldPrompt = QStringLiteral("fresh-old-person");
        const QString newPrompt = QStringLiteral("fresh-new-person");
        ConfigManager config;
        QVERIFY(config.saveCustomDecartKey(key));
        QVERIFY(config.setDirectDecartMode(true));
        BackendClient backend;
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        session.setActiveCharacter(QStringLiteral("old"), QStringLiteral("Old"), {}, oldPrompt);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->prompts.contains(oldPrompt), 5000);
        session.stopSession();
        const int oldPromptCount = fake->prompts.count(oldPrompt);
        session.setActiveCharacter(QStringLiteral("new"), QStringLiteral("New"), {}, newPrompt);
        session.applyCooldown(0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(fake->connectCalls, 2, 5000);
        QVERIFY(fake->connectConfigs.at(1).prompt.isEmpty());
        QVERIFY(fake->connectConfigs.at(1).image.isEmpty());
        QTRY_VERIFY_WITH_TIMEOUT(fake->prompts.contains(newPrompt), 5000);
        QCOMPARE(fake->prompts.count(oldPrompt), oldPromptCount);
        session.stopSession();
    }

    void late_rotation_does_not_replace_recovered_dial_and_reuses_intent_model() {
        LoopbackApi api;
        QVERIFY(api.start());
        int startRequests = 0;
        api.responder = [&startRequests](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start")) {
                ++startRequests;
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("model-bound-intent"), QStringLiteral("lucy-2.1")),
                                    startRequests == 1 ? 0 : 500};
            }
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        config.setDefaultModel(QStringLiteral("lucy-2.1"));
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(session.signalingConnected(), 5000);
        config.setDefaultModel(QStringLiteral("lucy-2.6"));
        fake->callbacks.onState(QStringLiteral("disconnected"));
        QTRY_COMPARE_WITH_TIMEOUT(session.statusEnum(), SessionManager::Status::Connecting, 5000);
        QVERIFY(session.isActive());
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 2, 10000);
        const auto rotation = api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).at(1);
        const QJsonObject rotationBody = QJsonDocument::fromJson(rotation.body).object();
        QCOMPARE(rotationBody.value(QStringLiteral("model")).toString(), QStringLiteral("lucy-2.1"));
        QCOMPARE(rotationBody.value(QStringLiteral("session_id")).toString(), QStringLiteral("model-bound-intent"));
        QTest::qWait(200);
        fake->callbacks.onState(QStringLiteral("connected"));
        QTRY_VERIFY_WITH_TIMEOUT(session.signalingConnected(), 5000);
        QTest::qWait(450);
        QCOMPARE(fake->connectCalls, 1); // late REST success did not re-dial
        QVERIFY(session.isActive());
        session.stopSession();
    }

    void transient_rotation_failure_uses_bounded_reconnect_ladder() {
        LoopbackApi api;
        QVERIFY(api.start());
        int startRequests = 0;
        api.responder = [&startRequests](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start")) {
                ++startRequests;
                if (startRequests == 2)
                    return MockResponse{500, R"({"error":"internal","message":"temporary"})", 0};
                return MockResponse{200, sessionStartResponse(request, QStringLiteral("retry-intent")), 0};
            }
            return MockResponse{200, R"({"version":"1.8.0"})", 0};
        };
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(api.baseUrl());
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        primeTestRates(backend); auth.applyBalance(1000, 0);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_VERIFY_WITH_TIMEOUT(session.signalingConnected(), 5000);
        fake->callbacks.onError(QStringLiteral("temporary connection failure"), QStringLiteral("connection_failed"));
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 2, 10000);
        QTRY_VERIFY_WITH_TIMEOUT(!session.m_sessionStartPending, 5000);
        QVERIFY(session.isActive());
        QCOMPARE(session.statusEnum(), SessionManager::Status::Connecting);
        QTRY_COMPARE_WITH_TIMEOUT(api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size(), 3, 10000);
        QTRY_COMPARE_WITH_TIMEOUT(fake->connectCalls, 2, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(session.statusEnum(), SessionManager::Status::Connected, 5000);
        QVERIFY(session.m_sessionReconnects <= SessionManager::kMaxReconnectAttempts);
        session.stopSession();
    }

    void sdk_unavailable_is_terminal_without_reconnect() {
        const QString key = QStringLiteral("test-only-unavailable-decart-credential");
        ConfigManager config;
        QVERIFY(config.saveCustomDecartKey(key));
        QVERIFY(config.setDirectDecartMode(true));
        BackendClient backend;
        AuthManager auth(&config, &backend);
        DecartLiveKitSession signaling;
        auto fake = std::make_shared<FakeDecartDriver>();
        fake->autoConnect = false;
        signaling.setDriverFactory([&fake]() { return fake; });
        SessionManager session(&auth, &config, &backend, &signaling);
        session.setActiveCharacter(QStringLiteral("character-1"));
        auth.applyOAuthTokens(testJwt(QStringLiteral("user-1")), QStringLiteral("refresh-token"), 900);
        QSignalSpy errors(&session, &SessionManager::error);
        session.startSession(QStringLiteral("decart"), QStringLiteral("standard"));
        QTRY_COMPARE_WITH_TIMEOUT(fake->connectCalls, 1, 5000);
        fake->callbacks.onError(QStringLiteral("decart_sdk_unavailable"),
                                QStringLiteral("Decart C++ SDK support is not built"));
        QTRY_VERIFY_WITH_TIMEOUT(!session.isActive(), 5000);
        QCOMPARE(session.statusEnum(), SessionManager::Status::Error);
        QCOMPARE(errors.count(), 1);
        QVERIFY(!session.isReconnecting());
        QTest::qWait(3500);
        QCOMPARE(fake->connectCalls, 1);
    }

    void qobject_child_destruction_order_is_safe() {
        auto *root = new QObject;
        auto *signaling = new DecartLiveKitSession(root);
        auto *session = new SessionManager(nullptr, nullptr, nullptr, signaling, root);
        QPointer<DecartLiveKitSession> signalingGuard(signaling);
        QPointer<SessionManager> sessionGuard(session);
        delete root;
        QVERIFY(signalingGuard.isNull());
        QVERIFY(sessionGuard.isNull());
    }

    void offline_auth_never_uses_debug_bypass() {
        qputenv("LIVEMORPH_DEV_AUTH", "1");
        QTcpServer closedPort;
        QVERIFY(closedPort.listen(QHostAddress::LocalHost, 0));
        const quint16 port = closedPort.serverPort();
        closedPort.close();
        ConfigManager config;
        BackendClient backend;
        backend.setBaseUrl(QStringLiteral("http://127.0.0.1:%1").arg(port));
        AuthManager auth(&config, &backend);
        auth.requestOtp(QStringLiteral("user@example.com"));
        QTRY_VERIFY_WITH_TIMEOUT(!auth.errorMessage().isEmpty(), 5000);
        QVERIFY(!auth.otpSent());
        auth.verifyOtp(QStringLiteral("user@example.com"), QStringLiteral("12345678"));
        QTRY_VERIFY_WITH_TIMEOUT(!auth.errorMessage().isEmpty(), 5000);
        QVERIFY(!auth.isAuthenticated());
        QVERIFY(auth.accessToken().isEmpty());
        qunsetenv("LIVEMORPH_DEV_AUTH");
    }
};

int main(int argc, char **argv) {
    qputenv("QT_QPA_PLATFORM", "offscreen");
#ifdef LIVEMORPH_WITH_DECART
    livekit::initialize(livekit::LogLevel::Warn);
#endif
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("LiveMorphAudit"));
    QCoreApplication::setApplicationName(QStringLiteral("LiveMorphAudit"));
    QStandardPaths::setTestModeEnabled(true);
    int result = 0;
    {
        FrontendIntegrationTest test;
        result = QTest::qExec(&test, argc, argv);
    }
#ifdef LIVEMORPH_WITH_DECART
    livekit::shutdown();
#endif
    return result;
}

#include "frontend_integration.moc"
