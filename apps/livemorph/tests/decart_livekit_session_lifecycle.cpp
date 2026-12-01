#include "services/DecartLiveKitSession.h"

#include <QtTest/QtTest>

#include <QColor>
#include <QImage>
#include <QScopeGuard>
#include <QSemaphore>
#include <QSignalSpy>
#include <QThread>
#include <QVideoSink>

#include <atomic>
#include <chrono>
#include <memory>
#include <mutex>
#include <stdexcept>

namespace {

QImage solidImage(const QColor &color)
{
    QImage image(4, 4, QImage::Format_RGBA8888);
    image.fill(color);
    return image;
}

class FakeDriver final : public DecartDriver
{
public:
    std::function<void()> connectHook;
    std::function<void(const QString &)> promptHook;
    std::function<void(const QString &, const QString &)> imageHook;
    bool echoCapturedFrames = false;

    void connect(const DecartConnectConfig &, const DecartDriverCallbacks &callbacks) override
    {
        std::function<void()> hook;
        {
            std::lock_guard lock(m_mutex);
            m_callbacks = callbacks;
            ++m_connectCalls;
            hook = connectHook;
        }
        if (hook) {
            hook();
            return;
        }
        emitState(QStringLiteral("connected"));
    }

    void disconnect() override
    {
        std::lock_guard lock(m_mutex);
        ++m_disconnectCalls;
    }

    void setPrompt(const QString &prompt, bool) override
    {
        std::function<void(const QString &)> hook;
        {
            std::lock_guard lock(m_mutex);
            ++m_promptCalls;
            hook = promptHook;
        }
        if (hook)
            hook(prompt);
    }

    void setImage(const QString &image, const QString &prompt, bool) override
    {
        std::function<void(const QString &, const QString &)> hook;
        {
            std::lock_guard lock(m_mutex);
            ++m_imageCalls;
            hook = imageHook;
        }
        if (hook)
            hook(image, prompt);
    }

    void clearImage() override {}

    void captureFrame(const QImage &image) override
    {
        DecartDriverCallbacks callbacks;
        {
            std::lock_guard lock(m_mutex);
            ++m_captureCalls;
            m_lastCapture = image;
            m_lastCaptureAt = std::chrono::steady_clock::now();
            m_lastCaptureThread = QThread::currentThread();
            callbacks = m_callbacks;
        }
        if (echoCapturedFrames && callbacks.onFrame)
            callbacks.onFrame(image);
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

    void emitRemoteFrame(const QImage &image)
    {
        DecartDriverCallbacks callbacks;
        {
            std::lock_guard lock(m_mutex);
            callbacks = m_callbacks;
        }
        if (callbacks.onFrame)
            callbacks.onFrame(image);
    }

    int connectCalls() const
    {
        std::lock_guard lock(m_mutex);
        return m_connectCalls;
    }

    int disconnectCalls() const
    {
        std::lock_guard lock(m_mutex);
        return m_disconnectCalls;
    }

    int captureCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_captureCalls;
    }

    int promptCallCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_promptCalls;
    }

    int imageCallCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_imageCalls;
    }

    QImage lastCapturedFrame() const
    {
        std::lock_guard lock(m_mutex);
        return m_lastCapture;
    }

    QThread *lastCaptureThread() const
    {
        std::lock_guard lock(m_mutex);
        return m_lastCaptureThread;
    }

    qint64 lastCaptureAgeMs() const
    {
        std::lock_guard lock(m_mutex);
        if (m_captureCalls == 0)
            return 0;
        return std::chrono::duration_cast<std::chrono::milliseconds>(
                   std::chrono::steady_clock::now() - m_lastCaptureAt)
            .count();
    }

private:
    mutable std::mutex m_mutex;
    DecartDriverCallbacks m_callbacks;
    int m_connectCalls = 0;
    int m_disconnectCalls = 0;
    int m_captureCalls = 0;
    int m_promptCalls = 0;
    int m_imageCalls = 0;
    QImage m_lastCapture;
    std::chrono::steady_clock::time_point m_lastCaptureAt{};
    QThread *m_lastCaptureThread = nullptr;
};

void connectFake(DecartLiveKitSession &session, const std::shared_ptr<FakeDriver> &driver)
{
    session.setDriverFactory([driver] { return driver; });
    session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                           QStringLiteral("credential"), QStringLiteral("lucy-2.6"));
    QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), 5000);
}

class DecartLiveKitSessionLifecycleTest final : public QObject
{
    Q_OBJECT

private slots:
    void delayedOldConnectExceptionCannotDamageReplacement();
    void currentConnectExceptionStillFails();
    void transportErrorsRedactCredentialsAndQueryTokens();
    void cameraLossClearsInvalidAndStaleInput();
    void remoteStallStartsOnlyAfterFirstFrame();
    void auxSinkCanRemoveAndRebindDuringNotification();
    void connectedChangedOnlyReportsBooleanEdges();
    void unavailableDriversUseStableTerminalErrorCode();
    void staleAcksAfterReconnectAreFenced_data();
    void staleAcksAfterReconnectAreFenced();
    void newerTargetSupersedesBlockedAcks_data();
    void newerTargetSupersedesBlockedAcks();
};

void DecartLiveKitSessionLifecycleTest::delayedOldConnectExceptionCannotDamageReplacement()
{
    DecartLiveKitSession session;
    auto oldDriver = std::make_shared<FakeDriver>();
    auto newDriver = std::make_shared<FakeDriver>();
    QSemaphore oldConnectEntered;
    QSemaphore releaseOldConnect;
    oldDriver->connectHook = [&oldConnectEntered, &releaseOldConnect] {
        oldConnectEntered.release();
        if (!releaseOldConnect.tryAcquire(1, 5000))
            throw std::runtime_error("timed out waiting to release old connect");
        throw std::runtime_error("delayed old connect failure");
    };
    std::atomic<int> factoryCalls{0};
    session.setDriverFactory([&factoryCalls, oldDriver, newDriver]() mutable {
        return factoryCalls.fetch_add(1) == 0 ? oldDriver : newDriver;
    });
    QSignalSpy errors(&session, &DecartLiveKitSession::errorOccurred);
    QScopeGuard cleanup([&] {
        releaseOldConnect.release();
        session.stop();
    });

    session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                           QStringLiteral("old-credential"), QStringLiteral("lucy-2.6"));
    QVERIFY(oldConnectEntered.tryAcquire(1, 5000));

    session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                           QStringLiteral("new-credential"), QStringLiteral("lucy-2.6"));
    releaseOldConnect.release();

    QTRY_VERIFY_WITH_TIMEOUT(session.isConnected() && newDriver->connectCalls() == 1, 5000);
    QTest::qWait(75); // Drain any incorrectly queued stale failure as well.
    QCOMPARE(errors.count(), 0);
    QVERIFY(session.lastError().isEmpty());
    QVERIFY(session.isRunning());
    QCOMPARE(session.connectionState(), QStringLiteral("connected"));
    QCOMPARE(oldDriver->disconnectCalls(), 1);

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(newDriver->disconnectCalls(), 1, 5000);
}

void DecartLiveKitSessionLifecycleTest::currentConnectExceptionStillFails()
{
    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDriver>();
    driver->connectHook = [] {
        throw std::runtime_error("current connect failure");
    };
    session.setDriverFactory([driver] { return driver; });
    QSignalSpy errors(&session, &DecartLiveKitSession::errorOccurred);

    session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                           QStringLiteral("credential"), QStringLiteral("lucy-2.6"));

    QTRY_COMPARE_WITH_TIMEOUT(errors.count(), 1, 5000);
    QCOMPARE(errors.constFirst().at(0).toString(), QStringLiteral("current connect failure"));
    QCOMPARE(errors.constFirst().at(1).toString(), QStringLiteral("connection_failed"));
    QCOMPARE(session.lastError(), QStringLiteral("current connect failure"));
    QVERIFY(!session.isRunning());
    QVERIFY(!session.isConnected());
    QCOMPARE(session.connectionState(), QStringLiteral("disconnected"));
    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCalls(), 1, 5000);
}

void DecartLiveKitSessionLifecycleTest::transportErrorsRedactCredentialsAndQueryTokens()
{
    const QString credential = QStringLiteral("custom key/42");
    const QString queryToken = QStringLiteral("query-token-456");
    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDriver>();
    session.setDriverFactory([driver] { return driver; });
    QSignalSpy errors(&session, &DecartLiveKitSession::errorOccurred);
    session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                           credential, QStringLiteral("lucy-2.6"));
    QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), 5000);

    driver->emitError(
        QStringLiteral("SDK request failed for custom key/42: "
                       "wss://example.test/realtime?api_key=custom%20key%2F42&token=query-token-456&mode=restyle"),
        QStringLiteral("upstream_rejected"));
    QTRY_COMPARE_WITH_TIMEOUT(errors.count(), 1, 5000);
    const QString safeMessage = errors.constFirst().constFirst().toString();
    QCOMPARE(errors.constFirst().at(1).toString(), QStringLiteral("upstream_rejected"));
    QCOMPARE(safeMessage,
             QStringLiteral("SDK request failed for <redacted>: "
                            "wss://example.test/realtime?api_key=<redacted>&token=<redacted>&mode=restyle"));
    QVERIFY(!safeMessage.contains(credential));
    QVERIFY(!safeMessage.contains(QStringLiteral("custom%20key%2F42")));
    QVERIFY(!safeMessage.contains(queryToken));
    QCOMPARE(session.lastError(), safeMessage);
    QVERIFY(!session.lastError().contains(credential));
    QVERIFY(!session.lastError().contains(queryToken));
    QVERIFY(!session.isRunning());
    QVERIFY(!session.isConnected());
    QCOMPARE(session.connectionState(), QStringLiteral("disconnected"));
    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCalls(), 1, 5000);

    // Blocking connect exceptions cross a different worker boundary but must
    // retain both the normal connection_failed behavior and the same redaction.
    const QString exceptionCredential = QStringLiteral("throw-secret-789");
    const QString exceptionToken = QStringLiteral("exception-token-000");
    DecartLiveKitSession throwingSession;
    auto throwingDriver = std::make_shared<FakeDriver>();
    throwingDriver->connectHook = [] {
        throw std::runtime_error(
            "connect failed: api_key=throw-secret-789&token=exception-token-000");
    };
    throwingSession.setDriverFactory([throwingDriver] { return throwingDriver; });
    QSignalSpy exceptionErrors(&throwingSession, &DecartLiveKitSession::errorOccurred);
    throwingSession.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                                   exceptionCredential, QStringLiteral("lucy-2.6"));
    QTRY_COMPARE_WITH_TIMEOUT(exceptionErrors.count(), 1, 5000);
    const QString safeException = exceptionErrors.constFirst().constFirst().toString();
    QCOMPARE(safeException,
             QStringLiteral("connect failed: api_key=<redacted>&token=<redacted>"));
    QCOMPARE(exceptionErrors.constFirst().at(1).toString(), QStringLiteral("connection_failed"));
    QVERIFY(!safeException.contains(exceptionCredential));
    QVERIFY(!safeException.contains(exceptionToken));
    QCOMPARE(throwingSession.lastError(), safeException);
    QVERIFY(!throwingSession.isRunning());
    throwingSession.stop();
    QTRY_COMPARE_WITH_TIMEOUT(throwingDriver->disconnectCalls(), 1, 5000);
}

void DecartLiveKitSessionLifecycleTest::cameraLossClearsInvalidAndStaleInput()
{
    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDriver>();
    connectFake(session, driver);

    session.pushFrame(QVideoFrame(solidImage(QColor(20, 40, 60, 255))));
    QTRY_VERIFY_WITH_TIMEOUT(driver->captureCount() >= 2, 5000);
    QVERIFY(driver->lastCaptureThread() != nullptr);
    QVERIFY(driver->lastCaptureThread() != QThread::currentThread());

    // An invalid camera frame is an explicit loss of input, not "keep sending
    // the previous image". Allow only an already in-flight conversion to drain.
    session.pushFrame(QVideoFrame{});
    QTRY_VERIFY_WITH_TIMEOUT(driver->lastCaptureAgeMs() > 150, 1000);
    const int invalidStoppedCount = driver->captureCount();
    QTest::qWait(120);
    QCOMPARE(driver->captureCount(), invalidStoppedCount);

    const QColor freshColor(40, 90, 140, 255);
    session.pushFrame(QVideoFrame(solidImage(freshColor)));
    QTRY_VERIFY_WITH_TIMEOUT(driver->captureCount() > invalidStoppedCount, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(driver->lastCapturedFrame().pixelColor(0, 0), freshColor, 5000);

    // Merely stopping camera delivery must also expire the retained frame.
    QTRY_VERIFY_WITH_TIMEOUT(driver->lastCaptureAgeMs() > 700, 2000);
    const int staleStoppedCount = driver->captureCount();
    QTest::qWait(150);
    QCOMPARE(driver->captureCount(), staleStoppedCount);

    const QColor recoveredColor(120, 70, 30, 255);
    session.pushFrame(QVideoFrame(solidImage(recoveredColor)));
    QTRY_VERIFY_WITH_TIMEOUT(driver->captureCount() > staleStoppedCount, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(driver->lastCapturedFrame().pixelColor(0, 0), recoveredColor, 5000);

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCalls(), 1, 5000);
}

void DecartLiveKitSessionLifecycleTest::remoteStallStartsOnlyAfterFirstFrame()
{
    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDriver>();
    connectFake(session, driver);
    QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
    QSignalSpy stats(&session, &DecartLiveKitSession::statsUpdated);
    QSignalSpy stalls(&session, &DecartLiveKitSession::stallDetected);

    // Exceed the entire post-first-frame timeout while still handshaking. The
    // watchdog must remain disarmed until an actual remote image arrives.
    QTest::qWait(3300);
    QCOMPARE(frames.count(), 0);
    QCOMPARE(stats.count(), 0);
    QCOMPARE(stalls.count(), 0);

    driver->emitRemoteFrame(solidImage(QColor(12, 34, 56, 255)));
    QTRY_COMPARE_WITH_TIMEOUT(frames.count(), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(stalls.count(), 1, 5000);
    QVERIFY(!stats.isEmpty());
    const QVariantMap lastStats = stats.constLast().constFirst().toMap();
    QCOMPARE(lastStats.value(QStringLiteral("frames_decoded")).toULongLong(), 1ULL);
    QCOMPARE(lastStats.value(QStringLiteral("rtt_ms")).toDouble(), -1.0);
    QVERIFY(lastStats.value(QStringLiteral("remote_frame_age_ms")).toLongLong() >= 3000);
    QVERIFY(lastStats.value(QStringLiteral("stalled")).toBool());

    QTest::qWait(600);
    QCOMPARE(stalls.count(), 1); // One edge per continuous stalled interval.
    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCalls(), 1, 5000);
}

void DecartLiveKitSessionLifecycleTest::auxSinkCanRemoveAndRebindDuringNotification()
{
    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDriver>();
    connectFake(session, driver);

    QVideoSink original;
    QVideoSink passthrough;
    QVideoSink rebound;
    session.addAuxSink(&original);
    session.addAuxSink(&passthrough);
    int originalCalls = 0;
    int passthroughCalls = 0;
    int reboundCalls = 0;
    bool reentered = false;
    connect(&original, &QVideoSink::videoFrameChanged, &session, [&] {
        ++originalCalls;
        session.removeAuxSink(&original);
        session.addAuxSink(&rebound);
        reentered = true;
    });
    connect(&passthrough, &QVideoSink::videoFrameChanged, &session, [&] {
        ++passthroughCalls;
    });
    connect(&rebound, &QVideoSink::videoFrameChanged, &session, [&] {
        ++reboundCalls;
    });

    driver->emitRemoteFrame(solidImage(QColor(20, 40, 60, 255)));
    QTRY_VERIFY_WITH_TIMEOUT(reentered, 5000);
    QCOMPARE(originalCalls, 1);
    QCOMPARE(reboundCalls, 0); // The new binding starts with the next frame.

    const QColor nextColor(90, 60, 30, 255);
    driver->emitRemoteFrame(solidImage(nextColor));
    QTRY_COMPARE_WITH_TIMEOUT(reboundCalls, 1, 5000);
    QCOMPARE(originalCalls, 1);
    QCOMPARE(passthroughCalls, 2);
    QCOMPARE(rebound.videoFrame().toImage().pixelColor(0, 0), nextColor);

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCalls(), 1, 5000);
}

void DecartLiveKitSessionLifecycleTest::connectedChangedOnlyReportsBooleanEdges()
{
    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDriver>();
    QSignalSpy connectedChanges(&session, &DecartLiveKitSession::connectedChanged);
    connectFake(session, driver);
    QTRY_COMPARE_WITH_TIMEOUT(connectedChanges.count(), 1, 5000);

    driver->emitState(QStringLiteral("generating"));
    QTRY_COMPARE_WITH_TIMEOUT(session.connectionState(), QStringLiteral("generating"), 5000);
    QVERIFY(session.isConnected());
    QCOMPARE(connectedChanges.count(), 1);

    driver->emitState(QStringLiteral("generating"));
    driver->emitState(QStringLiteral("connected"));
    QTRY_COMPARE_WITH_TIMEOUT(session.connectionState(), QStringLiteral("connected"), 5000);
    QCOMPARE(connectedChanges.count(), 1);

    driver->emitState(QStringLiteral("reconnecting"));
    QTRY_VERIFY_WITH_TIMEOUT(!session.isConnected(), 5000);
    QCOMPARE(connectedChanges.count(), 2);
    driver->emitState(QStringLiteral("connected"));
    QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), 5000);
    QCOMPARE(connectedChanges.count(), 3);

    session.stop();
    QVERIFY(!session.isConnected());
    QCOMPARE(connectedChanges.count(), 4);
    QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCalls(), 1, 5000);
}

void DecartLiveKitSessionLifecycleTest::unavailableDriversUseStableTerminalErrorCode()
{
    for (const bool explicitUnavailableFallback : {false, true}) {
        DecartLiveKitSession session;
        if (explicitUnavailableFallback)
            session.setDriverFactory(DecartLiveKitSession::DriverFactory{});
        QSignalSpy errors(&session, &DecartLiveKitSession::errorOccurred);

        session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                               QStringLiteral("credential"), QStringLiteral("lucy-2.6"));

        QTRY_COMPARE_WITH_TIMEOUT(errors.count(), 1, 5000);
        QCOMPARE(errors.constFirst().at(0).toString(),
                 QStringLiteral("Decart C++ SDK support is not built"));
        QCOMPARE(errors.constFirst().at(1).toString(), QStringLiteral("decart_sdk_unavailable"));
        QCOMPARE(session.lastError(), QStringLiteral("Decart C++ SDK support is not built"));
        QVERIFY(!session.isRunning());
        QVERIFY(!session.isConnected());
        session.stop();
    }
}

void DecartLiveKitSessionLifecycleTest::staleAcksAfterReconnectAreFenced_data()
{
    QTest::addColumn<bool>("setImage");
    QTest::addColumn<bool>("staleThrows");
    QTest::newRow("prompt success") << false << false;
    QTest::newRow("prompt failure") << false << true;
    QTest::newRow("setImage success") << true << false;
    QTest::newRow("setImage failure") << true << true;
}

void DecartLiveKitSessionLifecycleTest::staleAcksAfterReconnectAreFenced()
{
    QFETCH(bool, setImage);
    QFETCH(bool, staleThrows);

    DecartLiveKitSession session;
    auto oldDriver = std::make_shared<FakeDriver>();
    auto newDriver = std::make_shared<FakeDriver>();
    QSemaphore staleEntered;
    QSemaphore releaseStale;
    QScopeGuard cleanup([&] {
        releaseStale.release();
        session.stop();
    });

    if (setImage) {
        oldDriver->imageHook = [&staleEntered, &releaseStale, staleThrows](const QString &, const QString &) {
            staleEntered.release();
            if (!releaseStale.tryAcquire(1, 5000))
                throw std::runtime_error("timed out waiting to release stale setImage");
            if (staleThrows)
                throw std::runtime_error("stale setImage failure");
        };
    } else {
        oldDriver->promptHook = [&staleEntered, &releaseStale, staleThrows](const QString &) {
            staleEntered.release();
            if (!releaseStale.tryAcquire(1, 5000))
                throw std::runtime_error("timed out waiting to release stale prompt");
            if (staleThrows)
                throw std::runtime_error("stale prompt failure");
        };
    }
    std::atomic<int> factoryCalls{0};
    session.setDriverFactory([&factoryCalls, oldDriver, newDriver]() mutable {
        return factoryCalls.fetch_add(1) == 0 ? oldDriver : newDriver;
    });
    session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                           QStringLiteral("old-credential"), QStringLiteral("lucy-2.6"));
    QTRY_VERIFY_WITH_TIMEOUT(session.isConnected() && oldDriver->connectCalls() == 1, 5000);
    QSignalSpy promptAcks(&session, &DecartLiveKitSession::promptAck);
    QSignalSpy imageAcks(&session, &DecartLiveKitSession::setImageAck);

    const QString stalePrompt = QStringLiteral("same target after reconnect");
    const QString staleImage = QStringLiteral("c3RhbGU=");
    if (setImage)
        session.sendSetImage(staleImage, stalePrompt, false);
    else
        session.sendPrompt(stalePrompt, false);
    QVERIFY(staleEntered.tryAcquire(1, 5000));

    // This clears the last-success snapshot and advances the transport
    // generation while the old driver call is still blocked.
    session.connectToProxy(QStringLiteral("ws://127.0.0.1/api/v1/realtime"),
                           QStringLiteral("new-credential"), QStringLiteral("lucy-2.6"));
    releaseStale.release();
    QTRY_VERIFY_WITH_TIMEOUT(session.isConnected() && newDriver->connectCalls() == 1, 5000);
    QTest::qWait(75);
    QCOMPARE(promptAcks.count(), 0);
    QCOMPARE(imageAcks.count(), 0);
    QCOMPARE(oldDriver->promptCallCount(), setImage ? 0 : 1);
    QCOMPARE(oldDriver->imageCallCount(), setImage ? 1 : 0);

    // A stale completion must not repopulate m_lastPrompt/m_lastImage after
    // connectToProxy cleared them: the identical target remains sendable.
    if (setImage)
        session.sendSetImage(staleImage, stalePrompt, false);
    else
        session.sendPrompt(stalePrompt, false);
    QTRY_COMPARE_WITH_TIMEOUT(newDriver->promptCallCount(), setImage ? 0 : 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(newDriver->imageCallCount(), setImage ? 1 : 0, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(promptAcks.count(), setImage ? 0 : 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(imageAcks.count(), setImage ? 1 : 0, 5000);
    const auto ack = setImage ? imageAcks.constFirst() : promptAcks.constFirst();
    QVERIFY(ack.at(0).toBool());
    QVERIFY(ack.at(1).toString().isEmpty());
}

void DecartLiveKitSessionLifecycleTest::newerTargetSupersedesBlockedAcks_data()
{
    QTest::addColumn<bool>("setImage");
    QTest::addColumn<bool>("staleThrows");
    QTest::newRow("prompt stale success") << false << false;
    QTest::newRow("prompt stale failure") << false << true;
    QTest::newRow("setImage stale success") << true << false;
    QTest::newRow("setImage stale failure") << true << true;
}

void DecartLiveKitSessionLifecycleTest::newerTargetSupersedesBlockedAcks()
{
    QFETCH(bool, setImage);
    QFETCH(bool, staleThrows);

    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDriver>();
    QSemaphore staleEntered;
    QSemaphore releaseStale;
    QSemaphore latestFinished;
    QScopeGuard cleanup([&] {
        releaseStale.release();
        session.stop();
    });
    const QString stalePrompt = QStringLiteral("stale target");
    const QString latestPrompt = QStringLiteral("latest target");
    const QString staleImage = QStringLiteral("c3RhbGU=");
    const QString latestImage = QStringLiteral("bGF0ZXN0");

    if (setImage) {
        driver->imageHook = [&](const QString &image, const QString &) {
            if (image == latestImage) {
                latestFinished.release();
                return;
            }
            staleEntered.release();
            if (!releaseStale.tryAcquire(1, 5000))
                throw std::runtime_error("timed out waiting to release old setImage");
            if (staleThrows)
                throw std::runtime_error("superseded setImage failure");
        };
    } else {
        driver->promptHook = [&](const QString &prompt) {
            if (prompt == latestPrompt) {
                latestFinished.release();
                return;
            }
            staleEntered.release();
            if (!releaseStale.tryAcquire(1, 5000))
                throw std::runtime_error("timed out waiting to release old prompt");
            if (staleThrows)
                throw std::runtime_error("superseded prompt failure");
        };
    }
    connectFake(session, driver);
    QSignalSpy promptAcks(&session, &DecartLiveKitSession::promptAck);
    QSignalSpy imageAcks(&session, &DecartLiveKitSession::setImageAck);

    if (setImage)
        session.sendSetImage(staleImage, stalePrompt, false);
    else
        session.sendPrompt(stalePrompt, false);
    QVERIFY(staleEntered.tryAcquire(1, 5000));
    if (setImage)
        session.sendSetImage(latestImage, latestPrompt, true);
    else
        session.sendPrompt(latestPrompt, true);

    releaseStale.release();
    // Wait without spinning the GUI event loop. Both driver calls have now
    // completed before either correctly or incorrectly queued ack is drained.
    QVERIFY(latestFinished.tryAcquire(1, 5000));
    QTest::qWait(75);
    QCOMPARE(driver->promptCallCount(), setImage ? 0 : 2);
    QCOMPARE(driver->imageCallCount(), setImage ? 2 : 0);
    QCOMPARE(promptAcks.count(), setImage ? 0 : 1);
    QCOMPARE(imageAcks.count(), setImage ? 1 : 0);
    const auto ack = setImage ? imageAcks.constFirst() : promptAcks.constFirst();
    QVERIFY(ack.at(0).toBool());
    QVERIFY(ack.at(1).toString().isEmpty());

    // The newest successful target, not the stale completion, owns deduping.
    if (setImage)
        session.sendSetImage(latestImage, latestPrompt, true);
    else
        session.sendPrompt(latestPrompt, true);
    QTest::qWait(50);
    QCOMPARE(driver->promptCallCount(), setImage ? 0 : 2);
    QCOMPARE(driver->imageCallCount(), setImage ? 2 : 0);
    QCOMPARE(promptAcks.count(), setImage ? 0 : 1);
    QCOMPARE(imageAcks.count(), setImage ? 1 : 0);
}

} // namespace

QTEST_MAIN(DecartLiveKitSessionLifecycleTest)
#include "decart_livekit_session_lifecycle.moc"
