#include "core/MediaController.h"
#include "core/SessionController.h"
#include "services/ApiClient.h"

#include <QUrl>
#include "services/DecartLiveKitSession.h"
#include "services/RealtimeSignaling.h"

#include <QtTest/QtTest>

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QImage>
#include <QPointer>
#include <QScopeGuard>
#include <QSignalSpy>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

namespace {

class StressFakeDriver final : public DecartDriver
{
public:
    StressFakeDriver()
    {
        ++s_liveCount;
        ++s_constructedCount;
    }

    ~StressFakeDriver() override
    {
        releasePrompt();
        --s_liveCount;
        ++s_destroyedCount;
    }

    static int liveCount() { return s_liveCount.load(); }
    static int constructedCount() { return s_constructedCount.load(); }
    static int destroyedCount() { return s_destroyedCount.load(); }

    void connect(const DecartConnectConfig &config, const DecartDriverCallbacks &callbacks) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_configs.append(config);
            m_callbacks = callbacks;
            ++m_connectCount;
        }
        if (callbacks.onSessionId)
            callbacks.onSessionId(QStringLiteral("stress-runtime-session"));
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
        std::unique_lock lock(m_mutex);
        m_prompts.append(prompt);
        if (!m_gateNextPrompt)
            return;
        m_gateNextPrompt = false;
        m_promptWaiting = true;
        m_commandCondition.notify_all();
        m_commandCondition.wait(lock, [this] { return m_releasePrompt; });
    }

    void setImage(const QString &image, const QString &prompt, bool) override
    {
        std::lock_guard lock(m_mutex);
        m_images.append(image);
        m_imagePrompts.append(prompt);
    }

    void clearImage() override
    {
        std::lock_guard lock(m_mutex);
        ++m_clearCount;
    }

    void captureFrame(const QImage &) override {}

    void blockNextPrompt()
    {
        std::lock_guard lock(m_mutex);
        m_gateNextPrompt = true;
        m_promptWaiting = false;
        m_releasePrompt = false;
    }

    bool promptIsWaiting() const
    {
        std::lock_guard lock(m_mutex);
        return m_promptWaiting;
    }

    void releasePrompt()
    {
        {
            std::lock_guard lock(m_mutex);
            m_releasePrompt = true;
            m_promptWaiting = false;
        }
        m_commandCondition.notify_all();
    }

    void emitState(const QString &state)
    {
        DecartDriverCallbacks callbacks;
        {
            std::lock_guard lock(m_mutex);
            callbacks = m_callbacks;
        }
        if (callbacks.onState)
            callbacks.onState(state);
    }

    void emitError(const QString &message, const QString &code)
    {
        DecartDriverCallbacks callbacks;
        {
            std::lock_guard lock(m_mutex);
            callbacks = m_callbacks;
        }
        if (callbacks.onError)
            callbacks.onError(message, code);
    }

    void emitSessionId(const QString &sessionId)
    {
        DecartDriverCallbacks callbacks;
        {
            std::lock_guard lock(m_mutex);
            callbacks = m_callbacks;
        }
        if (callbacks.onSessionId)
            callbacks.onSessionId(sessionId);
    }

    void emitFrame(const QImage &image)
    {
        DecartDriverCallbacks callbacks;
        {
            std::lock_guard lock(m_mutex);
            callbacks = m_callbacks;
        }
        if (callbacks.onFrame)
            callbacks.onFrame(image);
    }

    DecartDriverCallbacks callbacks() const
    {
        std::lock_guard lock(m_mutex);
        return m_callbacks;
    }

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

    QStringList images() const
    {
        std::lock_guard lock(m_mutex);
        return m_images;
    }

    QStringList imagePrompts() const
    {
        std::lock_guard lock(m_mutex);
        return m_imagePrompts;
    }

    int clearCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_clearCount;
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
    inline static std::atomic<int> s_liveCount{0};
    inline static std::atomic<int> s_constructedCount{0};
    inline static std::atomic<int> s_destroyedCount{0};

    mutable std::mutex m_mutex;
    std::condition_variable m_commandCondition;
    QList<DecartConnectConfig> m_configs;
    DecartDriverCallbacks m_callbacks;
    QStringList m_prompts;
    QStringList m_images;
    QStringList m_imagePrompts;
    int m_clearCount = 0;
    int m_connectCount = 0;
    int m_disconnectCount = 0;
    bool m_gateNextPrompt = false;
    bool m_promptWaiting = false;
    bool m_releasePrompt = false;
};

void finishOperation(ApiClient *api, quint64 operationId, const ApiResult &result)
{
    QMetaObject::invokeMethod(api, "requestFinished", Qt::DirectConnection,
                              Q_ARG(quint64, operationId), Q_ARG(ApiResult, result));
}

QString sameOriginRealtimeUrl(const ApiClient &api)
{
    QUrl url(api.baseUrl());
    if (!url.isValid() || url.host().isEmpty())
        return {};
    url.setScheme(url.scheme() == QLatin1String("https") ? QStringLiteral("wss")
                                                         : QStringLiteral("ws"));
    url.setPath(QStringLiteral("/api/v1/realtime"));
    url.setQuery(QString());
    url.setFragment(QString());
    return url.toString();
}

QVariantMap sessionData(const QString &intent, const QString &credential,
                        const QString &realtimeUrl)
{
    return {
        {QStringLiteral("session_id"), intent},
        {QStringLiteral("realtime_base_url"), realtimeUrl},
        {QStringLiteral("api_key"), credential},
        {QStringLiteral("model"), QStringLiteral("lucy-2.6")},
        {QStringLiteral("credits_per_second"), 2.0},
        {QStringLiteral("credits"), QVariantMap{{QStringLiteral("total"), 100.0}}}
    };
}

QImage frame()
{
    QImage image(4, 4, QImage::Format_RGB32);
    image.fill(Qt::blue);
    return image;
}

struct ProcessResources {
    int threads = -1;
    qint64 rssKiB = -1;
};

#ifdef Q_OS_LINUX
constexpr bool addressSanitizerBuild()
{
#if defined(__SANITIZE_ADDRESS__)
    return true;
#elif defined(__clang__)
#if __has_feature(address_sanitizer)
    return true;
#else
    return false;
#endif
#else
    return false;
#endif
}

constexpr bool threadSanitizerBuild()
{
#if defined(__SANITIZE_THREAD__)
    return true;
#elif defined(__clang__)
#if __has_feature(thread_sanitizer)
    return true;
#else
    return false;
#endif
#else
    return false;
#endif
}

// Replacing a queued latest-wins QString releases its old allocation. ASan's
// default quarantine intentionally retains those released payloads for a
// while, so its budget includes one flood generation of quarantined data. TSan
// receives the same allocator-retention headroom. The normal 8 MiB bound is
// below the roughly 32 MiB retained by an unbounded 256-image UTF-16 flood;
// the instrumented bound still rejects an additional live unbounded queue
// rather than treating quarantine growth as an application leak. Session churn
// uses the same 16 MiB ceiling in every mode.
constexpr bool quarantiningSanitizerBuild()
{
    return addressSanitizerBuild() || threadSanitizerBuild();
}
constexpr qint64 kOutboundFloodRssGrowthBudgetKiB = quarantiningSanitizerBuild()
    ? 64 * 1024 : 8 * 1024;
constexpr qint64 kSessionChurnRssGrowthBudgetKiB = 16 * 1024;
#endif

ProcessResources processResources()
{
    ProcessResources resources;
#ifdef Q_OS_LINUX
    resources.threads = QDir(QStringLiteral("/proc/self/task"))
        .entryList(QDir::Dirs | QDir::NoDotAndDotDot).size();
    QFile status(QStringLiteral("/proc/self/status"));
    if (status.open(QIODevice::ReadOnly | QIODevice::Text)) {
        const QList<QByteArray> lines = status.readAll().split('\n');
        for (const QByteArray &line : lines) {
            if (!line.startsWith("VmRSS:"))
                continue;
            resources.rssKiB = line.mid(6).trimmed().split(' ').value(0).toLongLong();
            break;
        }
    }
#endif
    return resources;
}

QStringList processThreadNames()
{
    QStringList names;
#ifdef Q_OS_LINUX
    const auto taskDirs = QDir(QStringLiteral("/proc/self/task")).entryInfoList(QDir::Dirs | QDir::NoDotAndDotDot);
    for (const QFileInfo &taskDir : taskDirs) {
        QFile comm(taskDir.absoluteFilePath() + QStringLiteral("/comm"));
        if (comm.open(QIODevice::ReadOnly | QIODevice::Text))
            names.append(QString::fromUtf8(comm.readAll().trimmed()));
    }
#endif
    names.sort();
    return names;
}

bool startFakeSession(DecartLiveKitSession &session, const std::shared_ptr<StressFakeDriver> &driver)
{
    session.setDriverFactory([driver]() { return driver; });
    session.connectToProxy(QStringLiteral("wss://backend.test/api/v1/realtime"),
                           QStringLiteral("stress-credential"), QStringLiteral("lucy-2.6"),
                           QStringLiteral("standard"), QStringLiteral("stress-intent"));
    if (!QTest::qWaitFor([&driver] { return driver->connectCount() == 1; }, 5000))
        return false;
    return QTest::qWaitFor([&session] { return session.isRunning() && session.isConnected(); }, 5000);
}

}

class MemoryStressIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void sessionStartStopChurn();
    void reusedControllerStartStopChurnIsBounded();
    void mediaExternalSessionDestructionChurn();
    void controllerCredentialRotationChurn();
    void reconnectDriverChurnFencesLateCallbacks();
    void lateDriverCallbacksAreSuppressed();
    void queuedCommandsShutdownCleanly();
    void outboundQueueCoalescingIsBounded();
    void blockedOutboundWorkerDestruction();
    void sessionDestructionChurnBoundsResources();
    void concurrentCallbacksDuringDestruction();
    void cleanupTestCase();
};

void MemoryStressIntegrationTest::sessionStartStopChurn()
{
    for (int iteration = 0; iteration < 8; ++iteration) {
        ApiClient api(QStringLiteral("secondary"));
        api.setBaseUrl(QStringLiteral("http://127.0.0.1:3783"));
        api.setDeviceId(QStringLiteral("stress-device"));
        api.setBearerToken(QStringLiteral("stress-jwt"));
        RealtimeSignaling signaling(QStringLiteral("secondary"), QStringLiteral("stress-device"));
        MediaController media;
        SessionController controller(&api, &signaling, &media);
        controller.setAccessToken(QStringLiteral("stress-jwt"));
        const auto driver = std::make_shared<StressFakeDriver>();
        signaling.setDriverFactory([driver]() { return driver; });
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);

        const QString intent = QStringLiteral("stress-intent-%1").arg(iteration);
        const QString credential = QStringLiteral("stress-credential-%1").arg(iteration);
        QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {}, QStringLiteral("standard")));
        const quint64 operation = controller.m_startOperation;
        QVERIFY(operation > 0);
        ApiResult result;
        result.ok = true;
        result.operationId = operation;
        result.path = QStringLiteral("/api/v1/streaming/session-start");
        result.data = sessionData(intent, credential, sameOriginRealtimeUrl(api));
        finishOperation(&api, operation, result);
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QCOMPARE(controller.state(), SessionController::State::Connected);
        QCOMPARE(controller.sessionId(), intent);
        QTRY_COMPARE_WITH_TIMEOUT(driver->connectCount(), 1, 5000);
        const QList<DecartConnectConfig> configs = driver->configs();
        QCOMPARE(configs.size(), 1);
        QCOMPARE(configs.constFirst().intentId, intent);
        QCOMPARE(configs.constFirst().credential, credential);
        QVERIFY(configs.constFirst().credential != QStringLiteral("stress-jwt"));
        QVERIFY(controller.m_realtimeCredential.isEmpty());

        controller.stopSession(QStringLiteral("stress"));
        controller.stopSession(QStringLiteral("stress-duplicate"));
        QTRY_COMPARE_WITH_TIMEOUT(stoppedSpy.count(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, 5000);
        QCOMPARE(controller.state(), SessionController::State::Idle);
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        media.shutdown();
        media.shutdown();
        api.cancelAll();
        api.cancelAll();
    }
}

void MemoryStressIntegrationTest::reusedControllerStartStopChurnIsBounded()
{
    constexpr int iterations = 40;
    ApiClient api(QStringLiteral("secondary"));
    api.setBaseUrl(QStringLiteral("http://127.0.0.1:3783"));
    api.setDeviceId(QStringLiteral("stress-device"));
    api.setBearerToken(QStringLiteral("stress-jwt"));
    RealtimeSignaling signaling(QStringLiteral("secondary"), QStringLiteral("stress-device"));
    MediaController media;
    SessionController controller(&api, &signaling, &media);
    controller.setAccessToken(QStringLiteral("stress-jwt"));
    const auto driver = std::make_shared<StressFakeDriver>();
    signaling.setDriverFactory([driver]() { return driver; });
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);

    for (int iteration = 0; iteration < iterations; ++iteration) {
        const QString intent = QStringLiteral("reused-intent-%1").arg(iteration);
        const QString credential = QStringLiteral("reused-credential-%1").arg(iteration);
        QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {}, QStringLiteral("standard")));
        const quint64 operation = controller.m_startOperation;
        QVERIFY(operation > 0);
        ApiResult result;
        result.ok = true;
        result.operationId = operation;
        result.path = QStringLiteral("/api/v1/streaming/session-start");
        result.data = sessionData(intent, credential, sameOriginRealtimeUrl(api));
        finishOperation(&api, operation, result);

        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), iteration + 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(driver->connectCount(), iteration + 1, 5000);
        QCOMPARE(controller.state(), SessionController::State::Connected);
        QCOMPARE(controller.sessionId(), intent);
        const QList<DecartConnectConfig> configs = driver->configs();
        QCOMPARE(configs.size(), iteration + 1);
        QCOMPARE(configs.constLast().intentId, intent);
        QCOMPARE(configs.constLast().credential, credential);
        QVERIFY(controller.m_realtimeCredential.isEmpty());

        controller.stopSession(QStringLiteral("bounded-churn"));
        controller.stopSession(QStringLiteral("bounded-churn-duplicate"));
        QTRY_COMPARE_WITH_TIMEOUT(stoppedSpy.count(), iteration + 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), iteration + 1, 5000);
        QCOMPARE(controller.state(), SessionController::State::Idle);
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        QCOMPARE(controller.m_endedIntentIds.size(), qMin(iteration + 1, 32));
    }

    QCOMPARE(driver->connectCount(), iterations);
    QCOMPARE(driver->disconnectCount(), iterations);
    QCOMPARE(controller.m_endedIntentIds.size(), 32);
    QVERIFY(controller.m_endedIntentIds.contains(QStringLiteral("reused-intent-39")));
    media.shutdown();
    media.shutdown();
    api.cancelAll();
    api.cancelAll();
}

void MemoryStressIntegrationTest::mediaExternalSessionDestructionChurn()
{
    for (int iteration = 0; iteration < 12; ++iteration) {
        auto *session = new DecartLiveKitSession;
        QPointer<DecartLiveKitSession> sessionGuard(session);
        auto driver = std::make_shared<StressFakeDriver>();
        std::weak_ptr<StressFakeDriver> driverObserver = driver;
        QVERIFY(startFakeSession(*session, driver));
        MediaController media;
        media.setRealtimeSession(session);
        QVERIFY(media.startPeer());
        QSignalSpy remoteFrameSpy(&media, &MediaController::remoteFrameReady);
        QSignalSpy peerErrorSpy(&media, &MediaController::peerErrorOccurred);
        driver->emitFrame(frame());
        QTRY_COMPARE_WITH_TIMEOUT(remoteFrameSpy.count(), 1, 5000);

        delete session;
        QCoreApplication::processEvents();
        QVERIFY(sessionGuard.isNull());
        QVERIFY(media.peer() == nullptr);
        QVERIFY(!media.isPeerRunning());
        QCOMPARE(media.connectionState(), QStringLiteral("new"));
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, 5000);

        // A native reader can retain its callbacks beyond QObject destruction.
        // None of them may reactivate media or deliver a late frame/error.
        for (int callback = 0; callback < 20; ++callback) {
            driver->emitState(QStringLiteral("connected"));
            driver->emitSessionId(QStringLiteral("stale-external-room"));
            driver->emitError(QStringLiteral("stale external failure"), QStringLiteral("stale_error"));
            driver->emitFrame(frame());
        }
        QCoreApplication::processEvents();
        QTest::qWait(25);
        QCoreApplication::processEvents();
        QCOMPARE(remoteFrameSpy.count(), 1);
        QCOMPARE(peerErrorSpy.count(), 0);
        QVERIFY(media.peer() == nullptr);
        QVERIFY(!media.isPeerRunning());
        QCOMPARE(media.connectionState(), QStringLiteral("new"));

        media.stopPeer();
        media.destroyPeer();
        media.shutdown();
        media.shutdown();
        QCOMPARE(driver->disconnectCount(), 1);
        driver.reset();
        QTRY_VERIFY_WITH_TIMEOUT(driverObserver.expired(), 5000);
    }
}

void MemoryStressIntegrationTest::controllerCredentialRotationChurn()
{
    constexpr int rotations = 6;
    ApiClient api(QStringLiteral("secondary"));
    api.setBaseUrl(QStringLiteral("http://127.0.0.1:3783"));
    api.setDeviceId(QStringLiteral("stress-device"));
    api.setBearerToken(QStringLiteral("stress-jwt"));
    RealtimeSignaling signaling(QStringLiteral("secondary"), QStringLiteral("stress-device"));
    MediaController media;
    SessionController controller(&api, &signaling, &media);
    controller.setAccessToken(QStringLiteral("stress-jwt"));

    QList<std::shared_ptr<StressFakeDriver>> drivers;
    for (int index = 0; index < rotations + 1; ++index)
        drivers.append(std::make_shared<StressFakeDriver>());
    std::atomic<int> nextDriver = 0;
    signaling.setDriverFactory([&drivers, &nextDriver]() -> std::shared_ptr<DecartDriver> {
        const int index = nextDriver.fetch_add(1);
        return index < drivers.size() ? drivers.at(index) : nullptr;
    });

    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
    QSignalSpy controllerErrorSpy(&controller, &SessionController::errorOccurred);
    QSignalSpy signalingStateSpy(&signaling, &DecartLiveKitSession::connectionStateChanged);
    QSignalSpy signalingErrorSpy(&signaling, &DecartLiveKitSession::errorOccurred);
    QSignalSpy remoteFrameSpy(&media, &MediaController::remoteFrameReady);

    const QString intent = QStringLiteral("rotation-stable-intent");
    QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {}, QStringLiteral("standard")));
    quint64 operation = controller.m_startOperation;
    QVERIFY(operation > 0);
    ApiResult initialResult;
    initialResult.ok = true;
    initialResult.operationId = operation;
    initialResult.path = QStringLiteral("/api/v1/streaming/session-start");
    initialResult.data = sessionData(intent, QStringLiteral("rotation-credential-initial"),
                                     sameOriginRealtimeUrl(api));
    finishOperation(&api, operation, initialResult);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(drivers.constFirst()->connectCount(), 1, 5000);
    QCOMPARE(startedSpy.count(), 1);

    for (int rotation = 0; rotation < rotations; ++rotation) {
        const auto oldDriver = drivers.at(rotation);
        const auto currentDriver = drivers.at(rotation + 1);
        const QString credential = QStringLiteral("rotation-credential-%1").arg(rotation);
        const int oldReadyCount = readySpy.count();
        const int oldRemoteFrameCount = remoteFrameSpy.count();

        // The first call arms backoff; the second activates that pending retry
        // and performs an immediate same-intent, single-use credential rotation.
        controller.reconnect();
        controller.reconnect();
        operation = controller.m_startOperation;
        QVERIFY(operation > 0);
        QVERIFY(controller.m_startPending);
        ApiResult rotationResult;
        rotationResult.ok = true;
        rotationResult.operationId = operation;
        rotationResult.path = QStringLiteral("/api/v1/streaming/session-start");
        rotationResult.data = sessionData(intent, credential, sameOriginRealtimeUrl(api));
        finishOperation(&api, operation, rotationResult);

        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), oldReadyCount + 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(currentDriver->connectCount(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(oldDriver->disconnectCount(), 1, 5000);
        QCOMPARE(currentDriver->configs().size(), 1);
        QCOMPARE(currentDriver->configs().constFirst().intentId, intent);
        QCOMPARE(currentDriver->configs().constFirst().credential, credential);
        QVERIFY(currentDriver->configs().constFirst().credential != QStringLiteral("stress-jwt"));
        QCOMPARE(controller.sessionId(), intent);
        QCOMPARE(controller.state(), SessionController::State::Connected);
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        QCOMPARE(startedSpy.count(), 1);
        QCOMPARE(nextDriver.load(), rotation + 2);

        const int oldSignalingStateCount = signalingStateSpy.count();
        const QString connectedRoomId = signaling.sessionId();
        for (int callback = 0; callback < 25; ++callback) {
            oldDriver->emitState(QStringLiteral("disconnected"));
            oldDriver->emitSessionId(QStringLiteral("stale-rotation-room"));
            oldDriver->emitError(QStringLiteral("stale rotation failure"), QStringLiteral("stale_error"));
            oldDriver->emitFrame(frame());
        }
        QCoreApplication::processEvents();
        QTest::qWait(25);
        QCoreApplication::processEvents();
        QCOMPARE(signalingStateSpy.count(), oldSignalingStateCount);
        QCOMPARE(signalingErrorSpy.count(), 0);
        QCOMPARE(controllerErrorSpy.count(), 0);
        QCOMPARE(remoteFrameSpy.count(), oldRemoteFrameCount);
        QCOMPARE(signaling.sessionId(), connectedRoomId);
        QVERIFY(signaling.isRunning());
        QVERIFY(signaling.isConnected());
        QVERIFY(signaling.lastError().isEmpty());
        QCOMPARE(oldDriver->disconnectCount(), 1);

        currentDriver->emitFrame(frame());
        QTRY_COMPARE_WITH_TIMEOUT(remoteFrameSpy.count(), oldRemoteFrameCount + 1, 5000);
        QCOMPARE(signalingErrorSpy.count(), 0);
        QCOMPARE(controllerErrorSpy.count(), 0);
    }

    controller.stopSession(QStringLiteral("rotation-churn-complete"));
    controller.stopSession(QStringLiteral("rotation-churn-duplicate"));
    QTRY_COMPARE_WITH_TIMEOUT(stoppedSpy.count(), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(drivers.constLast()->disconnectCount(), 1, 5000);
    for (const auto &driver : drivers)
        QCOMPARE(driver->disconnectCount(), 1);
    QCOMPARE(nextDriver.load(), static_cast<int>(drivers.size()));
    QCOMPARE(readySpy.count(), rotations + 1);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(controllerErrorSpy.count(), 0);
    QCOMPARE(controller.m_endedIntentIds.size(), 1);
    QCOMPARE(controller.state(), SessionController::State::Idle);
    QVERIFY(controller.m_realtimeCredential.isEmpty());
    media.shutdown();
    media.shutdown();
    api.cancelAll();
    api.cancelAll();
}

void MemoryStressIntegrationTest::reconnectDriverChurnFencesLateCallbacks()
{
    DecartLiveKitSession session;
    QList<std::shared_ptr<StressFakeDriver>> drivers;
    for (int index = 0; index < 8; ++index)
        drivers.append(std::make_shared<StressFakeDriver>());
    std::atomic<int> nextDriver = 0;
    session.setDriverFactory([&drivers, &nextDriver]() -> std::shared_ptr<DecartDriver> {
        const int index = nextDriver.fetch_add(1);
        return index < drivers.size() ? drivers.at(index) : nullptr;
    });

    for (int iteration = 0; iteration < 4; ++iteration) {
        const auto oldDriver = drivers.at(iteration * 2);
        const auto currentDriver = drivers.at(iteration * 2 + 1);
        const QString intent = QStringLiteral("stable-direct-intent-%1").arg(iteration);
        const QString oldCredential = QStringLiteral("old-credential-%1").arg(iteration);
        const QString currentCredential = QStringLiteral("current-credential-%1").arg(iteration);
        session.connectToProxy(QStringLiteral("wss://backend.test/api/v1/realtime"), oldCredential,
                               QStringLiteral("lucy-2.6"), QStringLiteral("standard"), intent);
        QTRY_COMPARE_WITH_TIMEOUT(oldDriver->connectCount(), 1, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(session.isRunning() && session.isConnected(), 5000);
        QCOMPARE(oldDriver->configs().constFirst().intentId, intent);
        QCOMPARE(oldDriver->configs().constFirst().credential, oldCredential);

        session.connectToProxy(QStringLiteral("wss://backend.test/api/v1/realtime"), currentCredential,
                               QStringLiteral("lucy-2.6"), QStringLiteral("standard"), intent);
        QTRY_COMPARE_WITH_TIMEOUT(currentDriver->connectCount(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(oldDriver->disconnectCount(), 1, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(session.isRunning() && session.isConnected(), 5000);
        QCOMPARE(currentDriver->configs().size(), 1);
        QCOMPARE(currentDriver->configs().constFirst().intentId, intent);
        QCOMPARE(currentDriver->configs().constFirst().credential, currentCredential);
        QCoreApplication::processEvents();

        QSignalSpy stateSpy(&session, &DecartLiveKitSession::connectionStateChanged);
        QSignalSpy errorSpy(&session, &DecartLiveKitSession::errorOccurred);
        QSignalSpy frameSpy(&session, &DecartLiveKitSession::frameReady);
        const QString connectedRoomId = session.sessionId();
        for (int callback = 0; callback < 20; ++callback) {
            oldDriver->emitState(QStringLiteral("disconnected"));
            oldDriver->emitSessionId(QStringLiteral("stale-direct-room"));
            oldDriver->emitError(QStringLiteral("stale reconnect failure"), QStringLiteral("stale_error"));
            oldDriver->emitFrame(frame());
        }
        QCoreApplication::processEvents();
        QTest::qWait(25);
        QCoreApplication::processEvents();
        QCOMPARE(stateSpy.count(), 0);
        QCOMPARE(errorSpy.count(), 0);
        QCOMPARE(frameSpy.count(), 0);
        QVERIFY(session.isRunning());
        QVERIFY(session.isConnected());
        QVERIFY(session.lastError().isEmpty());
        QCOMPARE(session.sessionId(), connectedRoomId);
        QCOMPARE(oldDriver->disconnectCount(), 1);

        currentDriver->emitFrame(frame());
        QTRY_COMPARE_WITH_TIMEOUT(frameSpy.count(), 1, 5000);
        session.stop();
        QTRY_COMPARE_WITH_TIMEOUT(currentDriver->disconnectCount(), 1, 5000);
        QCoreApplication::processEvents();
        const int stoppedStateSignals = stateSpy.count();
        for (int callback = 0; callback < 20; ++callback) {
            currentDriver->emitState(QStringLiteral("connected"));
            currentDriver->emitSessionId(QStringLiteral("late-direct-room"));
            currentDriver->emitError(QStringLiteral("late reconnect failure"), QStringLiteral("late_error"));
            currentDriver->emitFrame(frame());
        }
        QCoreApplication::processEvents();
        QTest::qWait(25);
        QCoreApplication::processEvents();
        QCOMPARE(stateSpy.count(), stoppedStateSignals);
        QCOMPARE(errorSpy.count(), 0);
        QCOMPARE(frameSpy.count(), 1);
        QVERIFY(!session.isRunning());
        QVERIFY(!session.isConnected());
        QVERIFY(session.lastError().isEmpty());
        QCOMPARE(session.sessionId(), connectedRoomId);
        QCOMPARE(currentDriver->disconnectCount(), 1);
    }
    QCOMPARE(nextDriver.load(), 8);
}

void MemoryStressIntegrationTest::lateDriverCallbacksAreSuppressed()
{
    DecartLiveKitSession session;
    const auto driver = std::make_shared<StressFakeDriver>();
    QVERIFY(startFakeSession(session, driver));
    QSignalSpy stateSpy(&session, &DecartLiveKitSession::connectionStateChanged);
    QSignalSpy errorSpy(&session, &DecartLiveKitSession::errorOccurred);
    QSignalSpy frameSpy(&session, &DecartLiveKitSession::frameReady);
    QSignalSpy sessionIdSpy(&session, &DecartLiveKitSession::sessionIdChanged);
    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, 5000);
    QCoreApplication::processEvents();
    const int stoppedStateSignals = stateSpy.count();
    const int stoppedSessionIdSignals = sessionIdSpy.count();
    const QString stoppedRoomId = session.sessionId();

    for (int iteration = 0; iteration < 50; ++iteration) {
        driver->emitState(QStringLiteral("connected"));
        driver->emitSessionId(QStringLiteral("late-room-session"));
        driver->emitError(QStringLiteral("late failure"), QStringLiteral("late_error"));
        driver->emitFrame(frame());
    }
    QCoreApplication::processEvents();
    QTest::qWait(25);
    QCoreApplication::processEvents();
    QVERIFY(!session.isRunning());
    QVERIFY(!session.isConnected());
    QCOMPARE(session.connectionState(), QStringLiteral("disconnected"));
    QVERIFY(session.lastError().isEmpty());
    QCOMPARE(stateSpy.count(), stoppedStateSignals);
    QCOMPARE(errorSpy.count(), 0);
    QCOMPARE(frameSpy.count(), 0);
    QCOMPARE(sessionIdSpy.count(), stoppedSessionIdSignals);
    QCOMPARE(session.sessionId(), stoppedRoomId);
    QCOMPARE(driver->disconnectCount(), 1);
}

void MemoryStressIntegrationTest::queuedCommandsShutdownCleanly()
{
    for (int iteration = 0; iteration < 3; ++iteration) {
        DecartLiveKitSession session;
        const auto driver = std::make_shared<StressFakeDriver>();
        QVERIFY(startFakeSession(session, driver));
        driver->blockNextPrompt();
        const auto releasePrompt = qScopeGuard([&driver] { driver->releasePrompt(); });
        QSignalSpy promptAckSpy(&session, &DecartLiveKitSession::promptAck);
        QSignalSpy imageAckSpy(&session, &DecartLiveKitSession::setImageAck);

        // Hold the first outbound call on the worker so every later command is
        // deterministically still queued when stop invalidates the generation.
        session.sendPrompt(QStringLiteral("prompt-0"), false);
        QTRY_VERIFY_WITH_TIMEOUT(driver->promptIsWaiting(), 5000);
        for (int command = 1; command < 50; ++command) {
            session.sendPrompt(QStringLiteral("prompt-%1").arg(command), false);
            session.sendSetImage(QStringLiteral("data:image/png;base64,AQID"),
                                 QStringLiteral("image-prompt-%1").arg(command), false);
        }
        session.sendClearImage();
        session.stop();
        session.stop();
        QCOMPARE(driver->prompts(), QStringList{QStringLiteral("prompt-0")});
        QVERIFY(driver->images().isEmpty());
        QVERIFY(driver->imagePrompts().isEmpty());
        QCOMPARE(driver->clearCount(), 0);

        driver->releasePrompt();
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, 5000);
        QCoreApplication::processEvents();
        QTest::qWait(25);
        QCoreApplication::processEvents();
        QCOMPARE(driver->prompts(), QStringList{QStringLiteral("prompt-0")});
        QVERIFY(driver->images().isEmpty());
        QVERIFY(driver->imagePrompts().isEmpty());
        QCOMPARE(driver->clearCount(), 0);
        QCOMPARE(promptAckSpy.count(), 0);
        QCOMPARE(imageAckSpy.count(), 0);
        QVERIFY(!session.isRunning());
        QVERIFY(!session.isConnected());
        QVERIFY(session.lastError().isEmpty());
    }
}

void MemoryStressIntegrationTest::outboundQueueCoalescingIsBounded()
{
    for (int iteration = 0; iteration < 3; ++iteration) {
        DecartLiveKitSession session;
        const auto driver = std::make_shared<StressFakeDriver>();
        QVERIFY(startFakeSession(session, driver));
        QSignalSpy promptAckSpy(&session, &DecartLiveKitSession::promptAck);
        QSignalSpy imageAckSpy(&session, &DecartLiveKitSession::setImageAck);
        const auto releasePrompt = qScopeGuard([&driver] { driver->releasePrompt(); });
        const QString payload(64 * 1024, QLatin1Char('A'));
        const auto imageFor = [&payload](int command) {
            return QStringLiteral("image-%1-%2").arg(command).arg(payload);
        };

        driver->blockNextPrompt();
        session.sendPrompt(QStringLiteral("prompt-0"), false);
        QTRY_VERIFY_WITH_TIMEOUT(driver->promptIsWaiting(), 5000);
        const ProcessResources beforeFlood = processResources();
        for (int command = 1; command <= 256; ++command) {
            session.sendPrompt(QStringLiteral("prompt-%1").arg(command), false);
            session.sendSetImage(imageFor(command), QStringLiteral("image-prompt-%1").arg(command), false);
        }
        const ProcessResources queuedFlood = processResources();
        QCOMPARE(driver->prompts(), QStringList{QStringLiteral("prompt-0")});
        QVERIFY(driver->images().isEmpty());

        // With the worker held, only the newest prompt and newest image remain
        // deliverable. This is public-behavior evidence of the two-slot queue;
        // a FIFO retention bug would execute and retain all 256 large images.
        driver->releasePrompt();
        QTRY_VERIFY_WITH_TIMEOUT(driver->prompts().size() == 2 && driver->images().size() == 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(promptAckSpy.count(), 2, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(imageAckSpy.count(), 1, 5000);
        const QStringList expectedPrompts{QStringLiteral("prompt-0"), QStringLiteral("prompt-256")};
        QCOMPARE(driver->prompts(), expectedPrompts);
        QCOMPARE(driver->images(), QStringList{imageFor(256)});
        QCOMPARE(driver->imagePrompts(), QStringList{QStringLiteral("image-prompt-256")});
        QCOMPARE(driver->clearCount(), 0);
        if (iteration == 0) {
            qInfo("outbound flood RSS KiB: before=%lld queued=%lld",
                  static_cast<long long>(beforeFlood.rssKiB),
                  static_cast<long long>(queuedFlood.rssKiB));
        }
#ifdef Q_OS_LINUX
        QVERIFY(beforeFlood.rssKiB > 0);
        QVERIFY(queuedFlood.rssKiB > 0);
        const qint64 rssGrowth = queuedFlood.rssKiB - beforeFlood.rssKiB;
        const QByteArray rssFailure = QStringLiteral(
            "queued outbound RSS grew by %1 KiB, above the %2 KiB budget")
            .arg(rssGrowth).arg(kOutboundFloodRssGrowthBudgetKiB).toUtf8();
        QVERIFY2(rssGrowth <= kOutboundFloodRssGrowthBudgetKiB, rssFailure.constData());
        if (iteration == 0) {
            qInfo("outbound flood RSS growth KiB: delta=%lld budget=%lld address_sanitizer=%d thread_sanitizer=%d",
                  static_cast<long long>(rssGrowth),
                  static_cast<long long>(kOutboundFloodRssGrowthBudgetKiB),
                  static_cast<int>(addressSanitizerBuild()),
                  static_cast<int>(threadSanitizerBuild()));
        }
#endif

        // Clear-image supersedes a pending image just as image supersedes a
        // pending clear. None of the 64 superseded images may reach the driver.
        driver->blockNextPrompt();
        session.sendPrompt(QStringLiteral("clear-block-%1").arg(iteration), false);
        QTRY_VERIFY_WITH_TIMEOUT(driver->promptIsWaiting(), 5000);
        for (int command = 0; command < 64; ++command) {
            session.sendSetImage(imageFor(1000 + command), QStringLiteral("discarded-image"), false);
            session.sendClearImage();
        }
        QCOMPARE(driver->images().size(), 1);
        QCOMPARE(driver->clearCount(), 0);
        driver->releasePrompt();
        QTRY_COMPARE_WITH_TIMEOUT(driver->clearCount(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(promptAckSpy.count(), 3, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(imageAckSpy.count(), 2, 5000);
        QCOMPARE(driver->images().size(), 1);
        QCOMPARE(driver->prompts().size(), 3);
        QCOMPARE(driver->prompts().constLast(), QStringLiteral("clear-block-%1").arg(iteration));

        session.stop();
        session.stop();
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, 5000);
        QVERIFY(session.lastError().isEmpty());
    }
}

void MemoryStressIntegrationTest::blockedOutboundWorkerDestruction()
{
    for (int iteration = 0; iteration < 4; ++iteration) {
        auto session = std::make_unique<DecartLiveKitSession>();
        auto driver = std::make_shared<StressFakeDriver>();
        std::weak_ptr<StressFakeDriver> driverObserver = driver;
        QVERIFY(startFakeSession(*session, driver));
        driver->blockNextPrompt();
        const auto releasePrompt = qScopeGuard([driverObserver]() {
            if (const auto lockedDriver = driverObserver.lock())
                lockedDriver->releasePrompt();
        });
        std::atomic<int> promptAcks = 0;
        std::atomic<int> imageAcks = 0;
        QObject::connect(session.get(), &DecartLiveKitSession::promptAck,
                         [&promptAcks](bool, const QString &) { ++promptAcks; });
        QObject::connect(session.get(), &DecartLiveKitSession::setImageAck,
                         [&imageAcks](bool, const QString &) { ++imageAcks; });

        session->sendPrompt(QStringLiteral("destructor-prompt-0"), false);
        QTRY_VERIFY_WITH_TIMEOUT(driver->promptIsWaiting(), 5000);
        for (int command = 1; command < 128; ++command) {
            session->sendPrompt(QStringLiteral("destructor-prompt-%1").arg(command), false);
            session->sendSetImage(QStringLiteral("destructor-image-%1").arg(command),
                                  QStringLiteral("destructor-image-prompt"), false);
        }
        session->sendClearImage();
        QCOMPARE(driver->prompts(), QStringList{QStringLiteral("destructor-prompt-0")});
        QVERIFY(driver->images().isEmpty());
        QCOMPARE(driver->clearCount(), 0);

        // Destruction joins the outbound worker. Release its one in-flight SDK
        // call from another thread, then prove every queued command/ack is dead.
        std::thread releaser([driver]() {
            std::this_thread::sleep_for(std::chrono::milliseconds(20));
            driver->releasePrompt();
        });
        QElapsedTimer destructionTimer;
        destructionTimer.start();
        session.reset();
        releaser.join();
        QVERIFY(destructionTimer.elapsed() < 5000);
        QCoreApplication::processEvents();
        QTest::qWait(25);
        QCoreApplication::processEvents();
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, 5000);
        QCOMPARE(driver->prompts(), QStringList{QStringLiteral("destructor-prompt-0")});
        QVERIFY(driver->images().isEmpty());
        QCOMPARE(driver->clearCount(), 0);
        QCOMPARE(promptAcks.load(), 0);
        QCOMPARE(imageAcks.load(), 0);
        driver.reset();
        QTRY_VERIFY_WITH_TIMEOUT(driverObserver.expired(), 5000);
    }
}

void MemoryStressIntegrationTest::sessionDestructionChurnBoundsResources()
{
    constexpr int iterations = 48;
    const int initialLiveDrivers = StressFakeDriver::liveCount();
    ProcessResources warmedResources;
    ProcessResources finalResources;

    for (int iteration = 0; iteration < iterations; ++iteration) {
        auto session = std::make_unique<DecartLiveKitSession>();
        auto driver = std::make_shared<StressFakeDriver>();
        std::weak_ptr<StressFakeDriver> driverObserver = driver;
        QVERIFY(startFakeSession(*session, driver));
        session->sendPrompt(QStringLiteral("resource-prompt-%1").arg(iteration), false);
        session->sendSetImage(QStringLiteral("resource-image-%1").arg(iteration),
                              QStringLiteral("resource-image-prompt"), false);
        session->pushFrame(QVideoFrame(frame()));
        session->stop();
        session->stop();
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, 5000);
        session.reset();
        driver.reset();
        QTRY_VERIFY_WITH_TIMEOUT(driverObserver.expired(), 5000);
        QCoreApplication::processEvents();
        QCOMPARE(StressFakeDriver::liveCount(), initialLiveDrivers);
        if (iteration == 7) {
            warmedResources = processResources();
            qInfo("session churn warm threads: %s", qPrintable(processThreadNames().join(QStringLiteral(","))));
        }
    }
#ifdef Q_OS_LINUX
    QVERIFY(warmedResources.threads > 0);
    // Qt service threads may retire during the run; bounded teardown forbids
    // growth, not a harmless reduction after warm-up. Measure RSS only after
    // the same quiescence barrier so transient teardown workers are excluded.
    QTRY_VERIFY_WITH_TIMEOUT(processResources().threads <= warmedResources.threads, 5000);
#endif
    finalResources = processResources();
    qInfo("session churn resources: warmed threads=%d final threads=%d; warmed RSS KiB=%lld final RSS KiB=%lld",
          warmedResources.threads, finalResources.threads,
          static_cast<long long>(warmedResources.rssKiB),
          static_cast<long long>(finalResources.rssKiB));
    qInfo("session churn final threads: %s", qPrintable(processThreadNames().join(QStringLiteral(","))));
#ifdef Q_OS_LINUX
    QVERIFY(finalResources.threads > 0);
    QVERIFY(warmedResources.rssKiB > 0);
    QVERIFY(finalResources.rssKiB > 0);
    const qint64 rssGrowth = finalResources.rssKiB - warmedResources.rssKiB;
    const QByteArray rssFailure = QStringLiteral(
        "session churn RSS grew by %1 KiB, above the %2 KiB budget")
        .arg(rssGrowth).arg(kSessionChurnRssGrowthBudgetKiB).toUtf8();
    QVERIFY2(rssGrowth <= kSessionChurnRssGrowthBudgetKiB, rssFailure.constData());
    qInfo("session churn RSS growth KiB: delta=%lld budget=%lld",
          static_cast<long long>(rssGrowth),
          static_cast<long long>(kSessionChurnRssGrowthBudgetKiB));
#endif
    QCOMPARE(StressFakeDriver::liveCount(), initialLiveDrivers);
}

void MemoryStressIntegrationTest::concurrentCallbacksDuringDestruction()
{
    for (int iteration = 0; iteration < 4; ++iteration) {
        auto *session = new DecartLiveKitSession;
        QPointer<DecartLiveKitSession> sessionGuard(session);
        auto driver = std::make_shared<StressFakeDriver>();
        std::weak_ptr<StressFakeDriver> driverObserver = driver;
        QVERIFY(startFakeSession(*session, driver));
        const DecartDriverCallbacks retainedCallbacks = driver->callbacks();
        std::atomic<bool> startCallbacks = false;
        std::vector<std::thread> callbackThreads;
        for (int threadIndex = 0; threadIndex < 4; ++threadIndex) {
            callbackThreads.emplace_back([&startCallbacks, driver, retainedCallbacks, threadIndex]() {
                while (!startCallbacks.load(std::memory_order_acquire))
                    std::this_thread::yield();
                for (int callback = 0; callback < 75; ++callback) {
                    driver->emitState(callback % 2 == 0 ? QStringLiteral("connected")
                                                       : QStringLiteral("disconnected"));
                    driver->emitSessionId(QStringLiteral("concurrent-room-%1").arg(threadIndex));
                    driver->emitError(QStringLiteral("concurrent late failure"),
                                        QStringLiteral("concurrent_late_error"));
                    driver->emitFrame(frame());
                    if (retainedCallbacks.onQueuePosition)
                        retainedCallbacks.onQueuePosition(callback, 75);
                    if (retainedCallbacks.onGenerationStarted)
                        retainedCallbacks.onGenerationStarted();
                    if (retainedCallbacks.onGenerationTick)
                        retainedCallbacks.onGenerationTick(callback * 0.5);
                    if (retainedCallbacks.onGenerationEnded) {
                        retainedCallbacks.onGenerationEnded(
                            callback * 0.5, QStringLiteral("concurrent-complete"));
                    }
                }
            });
        }
        startCallbacks.store(true, std::memory_order_release);
        QTest::qWait(1);
        delete session;
        for (auto &thread : callbackThreads)
            thread.join();
        QCoreApplication::processEvents();
        QTest::qWait(25);
        QCoreApplication::processEvents();

        QVERIFY(sessionGuard.isNull());
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, 5000);
        driver->emitState(QStringLiteral("connected"));
        driver->emitSessionId(QStringLiteral("post-destruction-room"));
        driver->emitError(QStringLiteral("post destruction failure"), QStringLiteral("late_error"));
        driver->emitFrame(frame());
        QCoreApplication::processEvents();
        QCOMPARE(driver->disconnectCount(), 1);
        driver.reset();
        QTRY_VERIFY_WITH_TIMEOUT(driverObserver.expired(), 5000);
    }
}

void MemoryStressIntegrationTest::cleanupTestCase()
{
    QCoreApplication::processEvents();
    QVERIFY(StressFakeDriver::constructedCount() > 0);
    QTRY_COMPARE_WITH_TIMEOUT(StressFakeDriver::liveCount(), 0, 5000);
    QCOMPARE(StressFakeDriver::constructedCount(), StressFakeDriver::destroyedCount());
    qInfo("fake driver lifetime: constructed=%d destroyed=%d",
          StressFakeDriver::constructedCount(), StressFakeDriver::destroyedCount());
}

QTEST_MAIN(MemoryStressIntegrationTest)
#include "memory_stress_integration.moc"
