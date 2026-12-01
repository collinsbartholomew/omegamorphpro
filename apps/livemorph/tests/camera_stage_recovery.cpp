#include <QtTest/QtTest>
#include <QGuiApplication>
#include <QImage>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSettings>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QVideoFrameInput>
#include <memory>
#include <mutex>

#include "core/AppController.h"
#include "core/AuthManager.h"
#include "core/ConfigManager.h"
#include "core/SecureStore.h"
#include "core/SessionManager.h"
#include "services/BackendClient.h"
#include "services/DecartLiveKitSession.h"
#define private public
#include "core/CameraManager.h"
#undef private
#include "loopback_api.h"

class FakeCamera final : public CameraManager
{
public:
    int startCalls = 0;
    int stopCalls = 0;
    int timeoutMs = 5000;

    static QString chooseDevice(const QStringList &devices, const QString &current,
                                const QString &saved)
    {
        return preferredDeviceId(devices, current, saved);
    }

    void activate()
    {
        handleCameraActiveChanged(true);
    }

    void fail(const QString &message)
    {
        handleCameraError(message);
    }

protected:
    bool setupCamera() override { return true; }
    void startCapture() override { ++startCalls; }
    void stopCapture() override { ++stopCalls; }
    int startTimeoutMs() const override { return timeoutMs; }
};

class TestDecartDriver final : public DecartDriver
{
public:
    std::atomic<int> connectCalls{0};
    std::atomic_bool connected{false};

    void connect(const DecartConnectConfig &nextConfig,
                 const DecartDriverCallbacks &callbacks) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_config = nextConfig;
        }
        connectCalls.fetch_add(1, std::memory_order_release);
        connected.store(true, std::memory_order_release);
        if (callbacks.onSessionId)
            callbacks.onSessionId(QStringLiteral("direct-test-session"));
        if (callbacks.onState)
            callbacks.onState(QStringLiteral("connected"));
    }

    void disconnect() override { connected.store(false, std::memory_order_release); }
    void setPrompt(const QString &, bool) override {}
    void setImage(const QString &, const QString &, bool) override {}
    void clearImage() override {}
    void captureFrame(const QImage &) override {}

    DecartConnectConfig lastConfig() const
    {
        std::lock_guard lock(m_mutex);
        return m_config;
    }

private:
    mutable std::mutex m_mutex;
    DecartConnectConfig m_config;
};

struct ControllerFixture
{
    double bootstrapMinimum = 1.0;
    double profileCredits = 1000.0;
    bool streamingAvailable = true;
    LoopbackApi api;
    ConfigManager config;
    BackendClient backend;
    AuthManager auth;
    DecartLiveKitSession signaling;
    SessionManager session;
    FakeCamera camera;
    std::shared_ptr<TestDecartDriver> driver = std::make_shared<TestDecartDriver>();
    std::unique_ptr<AppController> controller;
    bool valid = false;

    explicit ControllerFixture(double minimum = 1.0)
        : bootstrapMinimum(minimum)
        , auth(&config, &backend)
        , session(&auth, &config, &backend, &signaling)
    {
        valid = api.start();
        if (!valid)
            return;
        api.responder = [this](const RecordedRequest &request) {
            if (request.path == QLatin1String("/api/v1/streaming/session-start")) {
                // Keep transport construction out of these controller tests.
                // SessionManager is active while this REST admission is pending.
                return MockResponse{200, QByteArrayLiteral("{}"), 10000};
            }
            if (request.path == QLatin1String("/api/v1/bootstrap")) {
                const QJsonObject payload{
                    {QStringLiteral("endpoints"), QJsonObject{}},
                    {QStringLiteral("credits"), QJsonObject{
                        {QStringLiteral("credits_per_second"), 2.0},
                        {QStringLiteral("hd_multiplier"), 1.5},
                        {QStringLiteral("min_credits_to_start"), bootstrapMinimum},
                    }},
                };
                return MockResponse{200, QJsonDocument(payload).toJson(QJsonDocument::Compact), 0};
            }
            if (request.path == QLatin1String("/api/v1/settings/streaming-availability")) {
                const QJsonObject payload{{QStringLiteral("available"), streamingAvailable}};
                return MockResponse{200, QJsonDocument(payload).toJson(QJsonDocument::Compact), 0};
            }
            if (request.path == QLatin1String("/api/v1/auth/me")) {
                const QJsonObject payload{
                    {QStringLiteral("id"), QStringLiteral("camera-test")},
                    {QStringLiteral("email"), QStringLiteral("camera@example.com")},
                    {QStringLiteral("credit_balance"), profileCredits},
                    {QStringLiteral("bonus_balance"), 0.0},
                    {QStringLiteral("tier"), QStringLiteral("free")},
                    {QStringLiteral("plan"), QStringLiteral("free")},
                };
                return MockResponse{200, QJsonDocument(payload).toJson(QJsonDocument::Compact), 0};
            }
            return MockResponse{200, QByteArrayLiteral(R"({"version":"1.8.0"})"), 0};
        };
        config.setStartWithCamera(false);
        backend.setBaseUrl(api.baseUrl());
        backend.fetchBootstrap();
        signaling.setDriverFactory([this]() { return driver; });
        session.setCameraManager(&camera);
        session.setActiveCharacter(QStringLiteral("camera-test-character"));
        controller = std::make_unique<AppController>(&auth, &session, &camera, nullptr,
                                                     &config, nullptr, nullptr, &backend);
        auth.applyOAuthTokens(QStringLiteral("camera-test-access"),
                              QStringLiteral("camera-test-refresh"), 900,
                              QStringLiteral("camera@example.com"));
        auth.applyBalance(1000, 0);
    }

    ~ControllerFixture()
    {
        auth.disconnectBalanceSocket();
        if (controller)
            controller->stopSwap();
        camera.stop();
    }

    int sessionStartRequests() const
    {
        return api.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).size();
    }
};

class CameraStageRecoveryTest : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase()
    {
        QCoreApplication::setOrganizationName(QStringLiteral("LiveMorphCameraTest"));
        QCoreApplication::setApplicationName(QStringLiteral("LiveMorphCameraTest"));
        QStandardPaths::setTestModeEnabled(true);
    }

    void init()
    {
        QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph")).clear();
        SecureStore::remove(QStringLiteral("access"));
        SecureStore::remove(QStringLiteral("refresh"));
        SecureStore::remove(QStringLiteral("userId"));
        SecureStore::remove(QStringLiteral("email"));
        SecureStore::remove(QStringLiteral("decart/customApiKey"));
        qunsetenv("LIVEMORPH_API_URL");
    }

    void cleanup()
    {
        QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph")).clear();
        SecureStore::remove(QStringLiteral("access"));
        SecureStore::remove(QStringLiteral("refresh"));
        SecureStore::remove(QStringLiteral("userId"));
        SecureStore::remove(QStringLiteral("email"));
        SecureStore::remove(QStringLiteral("decart/customApiKey"));
    }

    void saved_device_wins_over_first_device_fallback()
    {
        const QStringList devices{QStringLiteral("first"), QStringLiteral("saved")};
        QCOMPARE(FakeCamera::chooseDevice(devices, QString(), QStringLiteral("saved")),
                 QStringLiteral("saved"));
        QCOMPARE(FakeCamera::chooseDevice(devices, QStringLiteral("missing"),
                                          QStringLiteral("saved")),
                 QStringLiteral("saved"));
        QCOMPARE(FakeCamera::chooseDevice(devices, QStringLiteral("first"),
                                          QStringLiteral("saved")),
                 QStringLiteral("first"));
        QCOMPARE(FakeCamera::chooseDevice(devices, QStringLiteral("missing"),
                                          QStringLiteral("also-missing")),
                 QStringLiteral("first"));
        QVERIFY(FakeCamera::chooseDevice({}, QString(), QStringLiteral("saved")).isEmpty());
    }

    void explicit_selection_starts_once_and_restarts_on_change()
    {
        FakeCamera camera;
        camera.selectDevice(QStringLiteral("camera-a"));
        QCOMPARE(camera.startCalls, 1);
        QVERIFY(camera.isStarting());
        QVERIFY(!camera.isActive());
        QCOMPARE(camera.currentDeviceId(), QStringLiteral("camera-a"));

        camera.selectDevice(QStringLiteral("camera-a"));
        QCOMPARE(camera.startCalls, 1);
        camera.activate();
        camera.selectDevice(QStringLiteral("camera-a"));
        QCOMPARE(camera.startCalls, 1);
        QVERIFY(camera.isActive());

        camera.selectDevice(QStringLiteral("camera-b"));
        QCOMPARE(camera.stopCalls, 1);
        QCOMPARE(camera.startCalls, 2);
        QVERIFY(camera.isStarting());
        QCOMPARE(camera.currentDeviceId(), QStringLiteral("camera-b"));
        QCOMPARE(camera.m_frameConsumers.load(), 0);
    }

    void start_request_is_not_activation()
    {
        FakeCamera camera;
        QSignalSpy activeChanged(&camera, &CameraManager::isActiveChanged);
        camera.start();
        QVERIFY(!camera.isActive());
        QVERIFY(camera.isStarting());
        QCOMPARE(activeChanged.count(), 0);

        camera.activate();
        QVERIFY(camera.isActive());
        QVERIFY(!camera.isStarting());
        QCOMPARE(activeChanged.count(), 1);
        camera.stop();
        QVERIFY(!camera.isActive());
    }

    void valid_frame_can_complete_readiness()
    {
        FakeCamera camera;
        QVideoFrameInput input;
        camera.m_session.setVideoFrameInput(&input);
        QSignalSpy activeChanged(&camera, &CameraManager::isActiveChanged);
        QImage stale(16, 16, QImage::Format_RGBA8888);
        stale.fill(QColor(1, 2, 3, 255));
        input.sendVideoFrame(QVideoFrame(stale));
        QTRY_VERIFY_WITH_TIMEOUT(camera.m_sink->videoFrame().isValid(), 1000);
        camera.start();
        QVERIFY(!camera.isActive());
        QVERIFY(!camera.m_sink->videoFrame().isValid());

        QImage image(16, 16, QImage::Format_RGBA8888);
        image.fill(QColor(20, 40, 60, 255));
        input.sendVideoFrame(QVideoFrame(image));
        QTRY_VERIFY_WITH_TIMEOUT(camera.isActive(), 1000);
        QVERIFY(!camera.isStarting());
        QCOMPARE(activeChanged.count(), 1);
    }

    void readiness_timeout_is_bounded_and_retryable()
    {
        FakeCamera camera;
        camera.timeoutMs = 20;
        QSignalSpy errors(&camera, &CameraManager::captureError);
        camera.start();
        QTRY_COMPARE_WITH_TIMEOUT(errors.count(), 1, 1000);
        QVERIFY(!camera.isActive());
        QVERIFY(!camera.isStarting());
        QCOMPARE(camera.lastError(), QStringLiteral("Camera not active"));

        camera.start();
        QCOMPARE(camera.startCalls, 2);
        camera.activate();
        QVERIFY(camera.isActive());
        QCOMPARE(errors.count(), 1);
        QVERIFY(camera.lastError().isEmpty());
    }

    void enabling_camera_preference_starts_authenticated_camera_once()
    {
        ControllerFixture f;
        QVERIFY(f.valid);
        QCOMPARE(f.camera.startCalls, 0);
        f.config.setStartWithCamera(true);
        QCOMPARE(f.camera.startCalls, 1);
        QVERIFY(f.camera.isStarting());
        f.config.setStartWithCamera(true);
        QCOMPARE(f.camera.startCalls, 1);
        f.camera.activate();
        f.config.setStartWithCamera(false);
        f.config.setStartWithCamera(true);
        QCOMPARE(f.camera.startCalls, 1);
        QCOMPARE(f.sessionStartRequests(), 0);
    }

    void swap_waits_for_real_activation_and_starts_one_rtc()
    {
        ControllerFixture f;
        QVERIFY(f.valid);
        QTRY_VERIFY_WITH_TIMEOUT(f.backend.creditsPerSecond() > 0.0, 1000);
        f.controller->startSwap();
        QCOMPARE(f.camera.startCalls, 1);
        QVERIFY(f.controller->swapStartPending());
        QVERIFY(!f.session.isActive());
        QCOMPARE(f.sessionStartRequests(), 0);

        f.controller->startSwap();
        QCOMPARE(f.camera.startCalls, 1);
        QTest::qWait(30);
        QCOMPARE(f.sessionStartRequests(), 0);

        f.camera.activate();
        QTRY_VERIFY_WITH_TIMEOUT(f.session.isActive(), 1000);
        QTRY_COMPARE_WITH_TIMEOUT(f.sessionStartRequests(), 1, 1000);
        QVERIFY(!f.controller->swapStartPending());
        QTest::qWait(30);
        QCOMPARE(f.sessionStartRequests(), 1);
    }

    void pending_camera_failure_never_starts_rtc()
    {
        ControllerFixture f;
        QVERIFY(f.valid);
        QSignalSpy errors(f.controller.get(), &AppController::errorOccurred);
        f.controller->startSwap();
        f.camera.fail(QStringLiteral("Camera busy"));
        QVERIFY(!f.controller->swapStartPending());
        QVERIFY(!f.session.isActive());
        QVERIFY(!f.camera.isStarting());
        QCOMPARE(f.sessionStartRequests(), 0);
        QCOMPARE(errors.count(), 1);
        QCOMPARE(errors.first().at(1).toString(), QStringLiteral("Camera busy"));
        QCOMPARE(f.camera.lastError(), QStringLiteral("Camera busy"));
    }

    void readiness_timeout_cancels_pending_swap()
    {
        ControllerFixture f;
        QVERIFY(f.valid);
        f.camera.timeoutMs = 20;
        QSignalSpy errors(f.controller.get(), &AppController::errorOccurred);
        f.controller->startSwap();
        QTRY_COMPARE_WITH_TIMEOUT(errors.count(), 1, 1000);
        QVERIFY(!f.controller->swapStartPending());
        QVERIFY(!f.session.isActive());
        QCOMPARE(f.sessionStartRequests(), 0);
        QVERIFY(!f.camera.isStarting());
    }

    void active_camera_failure_stops_and_surfaces_rtc()
    {
        ControllerFixture f;
        QVERIFY(f.valid);
        QTRY_VERIFY_WITH_TIMEOUT(f.backend.creditsPerSecond() > 0.0, 1000);
        f.controller->startSwap();
        f.camera.activate();
        QTRY_VERIFY_WITH_TIMEOUT(f.session.isActive(), 1000);
        QTRY_COMPARE_WITH_TIMEOUT(f.sessionStartRequests(), 1, 1000);
        QSignalSpy stopped(&f.session, &SessionManager::sessionStopped);
        QSignalSpy notifications(f.controller.get(), &AppController::notification);

        f.camera.fail(QStringLiteral("Camera disconnected"));
        QCOMPARE(stopped.count(), 1);
        QVERIFY(!f.session.isActive());
        QVERIFY(f.session.statusEnum() == SessionManager::Status::Error);
        QVERIFY(!f.camera.isActive());
        QTRY_COMPARE_WITH_TIMEOUT(notifications.count(), 1, 1000);
        QCOMPARE(notifications.last().at(0).toString(), QStringLiteral("Camera disconnected"));
        QCOMPARE(notifications.last().at(1).toString(), QStringLiteral("error"));
    }

    void normal_credit_threshold_uses_configured_minimum_or_one_second_charge()
    {
        {
            ControllerFixture f(1.0);
            QVERIFY(f.valid);
            QTRY_COMPARE_WITH_TIMEOUT(f.controller->creditUnlockThreshold(), 2.0, 1000);
            QCOMPARE(f.session.minCreditsToStart(), 2.0);
        }
        {
            ControllerFixture f(500.0);
            QVERIFY(f.valid);
            QTRY_COMPARE_WITH_TIMEOUT(f.controller->creditUnlockThreshold(), 500.0, 1000);
            QCOMPARE(f.session.minCreditsToStart(), 500.0);
        }
    }

    void normal_backend_balance_and_hd_gates_remain()
    {
        ControllerFixture f(500.0);
        QVERIFY(f.valid);
        QTRY_COMPARE_WITH_TIMEOUT(f.controller->creditUnlockThreshold(), 500.0, 1000);
        f.camera.activate();
        f.controller->setSwapTier(QStringLiteral("hd"));
        QCOMPARE(f.controller->swapTier(), QStringLiteral("standard"));
        QVERIFY(!f.controller->hdAvailable());

        f.streamingAvailable = false;
        f.backend.fetchStreamingAvailability();
        QTRY_VERIFY_WITH_TIMEOUT(f.backend.streamingUnavailable(), 1000);
        QSignalSpy errors(f.controller.get(), &AppController::errorOccurred);
        f.controller->startSwap();
        QCOMPARE(errors.count(), 1);
        QCOMPARE(errors.last().at(0).toString(), QStringLiteral("Streaming unavailable"));
        QVERIFY(!f.session.isActive());

        f.streamingAvailable = true;
        f.backend.fetchStreamingAvailability();
        QTRY_VERIFY_WITH_TIMEOUT(!f.backend.streamingUnavailable(), 1000);
        f.profileCredits = 0.0;
        f.auth.applyBalance(0, 0);
        f.controller->startSwap();
        QCOMPARE(errors.count(), 2);
        QCOMPARE(errors.last().at(0).toString(), QStringLiteral("Insufficient credits"));
        QVERIFY(f.controller->showBuyCredits());
        QVERIFY(!f.session.isActive());
        QCOMPARE(f.driver->connectCalls.load(), 0);
    }

    void direct_mode_bypasses_backend_gates_but_not_camera_readiness()
    {
        ControllerFixture f(1000000.0);
        QVERIFY(f.valid);
        QTRY_VERIFY_WITH_TIMEOUT(f.backend.creditsPerSecond() > 0.0, 1000);
        f.streamingAvailable = false;
        f.backend.fetchStreamingAvailability();
        QTRY_VERIFY_WITH_TIMEOUT(f.backend.streamingUnavailable(), 1000);
        f.profileCredits = 0.0;
        f.auth.applyBalance(0, 0);
        const QString key = QStringLiteral("controller-test-direct-key");
        QVERIFY(!f.controller->hdAvailable());
        QVERIFY(f.config.saveCustomDecartKey(key));
        QVERIFY(f.config.setDirectDecartMode(true));
        QCOMPARE(f.controller->creditUnlockThreshold(), 0.0);
        QVERIFY(f.controller->hdAvailable());
        f.controller->setSwapTier(QStringLiteral("hd"));
        QCOMPARE(f.controller->swapTier(), QStringLiteral("hd"));
        QVERIFY(f.session.hdActive());

        QSignalSpy errors(f.controller.get(), &AppController::errorOccurred);
        f.controller->startSwap();
        QVERIFY(f.controller->swapStartPending());
        QVERIFY(f.camera.isStarting());
        QVERIFY(!f.session.isActive());
        QCOMPARE(f.driver->connectCalls.load(), 0);
        QCOMPARE(f.sessionStartRequests(), 0);
        QCOMPARE(errors.count(), 0);
        QVERIFY(!f.controller->showBuyCredits());

        f.camera.activate();
        QTRY_VERIFY_WITH_TIMEOUT(f.session.isActive(), 1000);
        QTRY_VERIFY_WITH_TIMEOUT(f.driver->connected.load(), 1000);
        QTRY_COMPARE_WITH_TIMEOUT(f.driver->connectCalls.load(), 1, 1000);
        QTRY_COMPARE_WITH_TIMEOUT(f.camera.m_frameConsumers.load(), 1, 1000);
        QCOMPARE(f.driver->lastConfig().tier, QStringLiteral("hd"));
        QCOMPARE(f.driver->lastConfig().baseUrl, QStringLiteral("wss://api.decart.ai"));
        QCOMPARE(f.driver->lastConfig().credential, key);
        QCOMPARE(f.sessionStartRequests(), 0);
        QCOMPARE(errors.count(), 0);
        QVERIFY(!f.controller->showBuyCredits());

        f.controller->stopSwap();
        QVERIFY(f.config.setDirectDecartMode(false));
        QVERIFY(!f.controller->hdAvailable());
        QVERIFY(!f.session.hdActive());
    }
};

QTEST_MAIN(CameraStageRecoveryTest)
#include "camera_stage_recovery.moc"
