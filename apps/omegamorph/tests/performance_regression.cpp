// Stage 7 native performance-regression audit. Stage 6 correctness checks cover
// bounded latest-wins jobs, capture conversion/mailboxes, remote-frame
// suppression/fanout, destruction, recording, and settings persistence. Stage 7
// adds explicit workload/time/RSS ceilings. Timed regions contain only completed
// public-API work (no sleeps), and asynchronous work is fenced by its actual
// acknowledgement. RSS ceilings are below the payload retained by an unbounded
// queue, making those checks diagnostic rather than informational.
#include "performance_regression.h"

#ifndef OMEGAMORPH_LIVEKIT_TRANSPORT_TEST_ONLY
#include "core/MediaController.h"
#include "core/SessionController.h"
#include "models/PresetModel.h"
#include "services/ApiClient.h"
#endif
#include "services/DecartLiveKitSession.h"
#ifndef OMEGAMORPH_LIVEKIT_TRANSPORT_TEST_ONLY
#include "services/RealtimeSignaling.h"
#endif

#include <QtTest/QtTest>

#include <QAbstractVideoBuffer>
#include <QColor>
#include <QCoreApplication>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFileSystemWatcher>
#include <QGuiApplication>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QProcessEnvironment>
#include <QScopeGuard>
#include <QSemaphore>
#include <QSettings>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QThread>
#include <QTimer>
#include <QVideoFrameFormat>
#include <QVideoSink>

#include <algorithm>
#include <atomic>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

namespace {

constexpr int kWaitMs = 5000;

QImage solidImage(const QColor &color)
{
    QImage image(8, 8, QImage::Format_RGBA8888);
    image.fill(color);
    return image;
}

QString imagePayload(int index)
{
    return QStringLiteral("stage7-image-%1-✓").arg(index);
}

QColor sinkPixel(const QVideoSink *sink)
{
    return sink->videoFrame().toImage().pixelColor(0, 0);
}

// Drives a remote frame through the driver callback and waits for the queued
// GUI flush to deliver it. Returns false on timeout so the caller's QVERIFY
// reports the failure in the test frame.
bool deliverAndWait(const DecartDriverCallbacks &callbacks, const QImage &image,
                    QSignalSpy &spy, int expectedCount)
{
    callbacks.onFrame(image);
    return QTest::qWaitFor([&spy, expectedCount] { return spy.count() >= expectedCount; },
                           kWaitMs);
}

class FakeDecartDriver final : public DecartDriver
{
public:
    struct ImageCall {
        QString image;
        QString prompt;
        bool enhance = true;
    };

    struct PromptCall {
        QString prompt;
        bool enhance = true;
    };

    void connect(const DecartConnectConfig &, const DecartDriverCallbacks &callbacks) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_callbacks = callbacks;
        }
        if (callbacks.onState)
            callbacks.onState(QStringLiteral("connected"));
    }

    void disconnect() override
    {
        std::lock_guard lock(m_mutex);
        ++m_disconnectCalls;
    }

    void setPrompt(const QString &prompt, bool enhance) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_promptCalls.append({prompt, enhance});
        }
        promptEntered.release();
    }

    void setImage(const QString &image, const QString &prompt, bool enhance) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_imageCalls.append({image, prompt, enhance});
        }
        imageEntered.release();
        if (m_blockNextImage.exchange(false))
            releaseImage.tryAcquire(1, kWaitMs);
    }

    void clearImage() override
    {
        std::lock_guard lock(m_mutex);
        ++m_clearCalls;
    }

    void captureFrame(const QImage &image) override
    {
        std::lock_guard lock(m_mutex);
        m_captureCalls.append(image);
    }

    DecartDriverCallbacks callbacks() const
    {
        std::lock_guard lock(m_mutex);
        return m_callbacks;
    }

    QList<ImageCall> imageCalls() const
    {
        std::lock_guard lock(m_mutex);
        return m_imageCalls;
    }

    QList<PromptCall> promptCalls() const
    {
        std::lock_guard lock(m_mutex);
        return m_promptCalls;
    }

    int captureCallCount() const
    {
        std::lock_guard lock(m_mutex);
        return static_cast<int>(m_captureCalls.size());
    }

    QList<QImage> captureCalls() const
    {
        std::lock_guard lock(m_mutex);
        return m_captureCalls;
    }

    int clearCallCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_clearCalls;
    }

    int disconnectCalls() const
    {
        std::lock_guard lock(m_mutex);
        return m_disconnectCalls;
    }

    void blockNextImage() { m_blockNextImage.store(true); }

    QSemaphore imageEntered;
    QSemaphore releaseImage;
    QSemaphore promptEntered;

private:
    mutable std::mutex m_mutex;
    DecartDriverCallbacks m_callbacks;
    QList<ImageCall> m_imageCalls;
    QList<PromptCall> m_promptCalls;
    QList<QImage> m_captureCalls;
    int m_clearCalls = 0;
    int m_disconnectCalls = 0;
    std::atomic<bool> m_blockNextImage{false};
};

void installFake(DecartLiveKitSession &session, const std::shared_ptr<FakeDecartDriver> &fake)
{
    session.setDriverFactory([fake]() -> std::shared_ptr<DecartDriver> { return fake; });
}

void connectFake(DecartLiveKitSession &session, const std::shared_ptr<FakeDecartDriver> &fake)
{
    installFake(session, fake);
    session.connectToProxy(QStringLiteral("https://unit.test/livekit"),
                           QStringLiteral("one-time-test-credential"),
                           QStringLiteral("lucy-2.6"), QStringLiteral("standard"),
                           QStringLiteral("stage7-intent"));
    QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
}

class BlockingVideoBuffer final : public QAbstractVideoBuffer
{
public:
    BlockingVideoBuffer(const QVideoFrameFormat &format, int fillValue, int blockTimeoutMs = kWaitMs)
        : m_format(format)
        , m_pixels(static_cast<size_t>(format.frameWidth() * format.frameHeight() * 4),
                   static_cast<uchar>(fillValue))
        , m_blockTimeoutMs(blockTimeoutMs)
    {
    }

    MapData map(QVideoFrame::MapMode) override
    {
        ++m_mapCalls;
        m_lastMapThread.store(QThread::currentThreadId());
        if (m_blockNextMap.exchange(false)) {
            m_mapBlocked.store(true);
            mapEntered.release();
            releaseMap.tryAcquire(1, m_blockTimeoutMs);
            m_mapBlocked.store(false);
        }

        MapData data;
        data.planeCount = 1;
        data.bytesPerLine[0] = m_format.frameWidth() * 4;
        data.data[0] = m_pixels.data();
        data.dataSize[0] = static_cast<int>(m_pixels.size());
        return data;
    }

    QVideoFrameFormat format() const override { return m_format; }

    bool mapBlocked() const { return m_mapBlocked.load(); }
    int mapCalls() const { return m_mapCalls.load(); }
    const void *lastMapThread() const { return m_lastMapThread.load(); }

    QSemaphore mapEntered;
    QSemaphore releaseMap;

private:
    QVideoFrameFormat m_format;
    std::vector<uchar> m_pixels;
    int m_blockTimeoutMs = kWaitMs;
    std::atomic<const void *> m_lastMapThread{nullptr};
    std::atomic<bool> m_blockNextMap{true};
    std::atomic<bool> m_mapBlocked{false};
    std::atomic<int> m_mapCalls{0};
};

} // namespace

class PerformanceRegressionTest final : public QObject
{
    Q_OBJECT

private slots:
    void setImageJobsAreBoundedLatestWins();
    void identicalRemoteFramesAreSuppressed();
    void invalidRemoteFramesAreIgnored();
    void outOfOrderDuplicateDoesNotCancelNewerRemoteFrame();
    void staleGenerationFramesAreSuppressed();
    void frameConversionDoesNotBlockGuiProducer();
    void invalidInputFrameClearsPendingCapture();
    void captureFrameMailboxIsLatestWins();
    void auxSinkRegistryStaysBounded();
    void auxSinkReentrancyMutationKeepsSingleFlushOrder();
    void sessionDestructionFromSinkCallbackIsGuarded();
    void sessionDestructionJoinsBlockedCaptureThread();
    void retainedDriverCallbacksAreInertAfterDestruction();
#ifndef OMEGAMORPH_LIVEKIT_TRANSPORT_TEST_ONLY
    void recordingStopsWhenPeerIsDestroyedExternally();
    void recordingDetachesWhenSessionIsReplaced();
    void recordingStartSupersededByPendingStop();
    void terminalErrorReentrancyKeepsNotificationAtomic();
    void presetSettingsPersistenceIsDebouncedAndFlushesLatestState();
#endif
    void outboundQueueHasQuantitativeCeilings();
    void guiProducerBurstHasQuantitativeCeilings();
    void remoteFrameFanoutHasQuantitativeCeilings();
#ifndef OMEGAMORPH_LIVEKIT_TRANSPORT_TEST_ONLY
    void presetModelHasQuantitativeCeilings();
    void startupVerificationHasQuantitativeCeilings();
#endif
};

void PerformanceRegressionTest::setImageJobsAreBoundedLatestWins()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);

    fake->blockNextImage();
    session.sendSetImage(imagePayload(0), QStringLiteral("prompt-0"), false);
    QVERIFY(fake->imageEntered.tryAcquire(1, kWaitMs));

    constexpr int newestIndex = 48;
    for (int index = 1; index <= newestIndex; ++index) {
        session.sendSetImage(imagePayload(index), QStringLiteral("prompt-%1").arg(index),
                             index % 2 == 0);
    }

    // The queued job is replaced on every send, so exactly the blocked frame and
    // the newest frame may reach the driver. Completion is observed through the
    // per-image acknowledgements; no prompt fence is sent before the resend
    // check because a prompt clears the pending image state by design.
    QSignalSpy imageAcks(&session, &DecartLiveKitSession::setImageAck);
    fake->releaseImage.release();
    QTRY_COMPARE_WITH_TIMEOUT(imageAcks.count(), 2, kWaitMs);
    // The unblocked newest job also released the entry semaphore; drain it so
    // the later blocked-image fence only counts new calls.
    QVERIFY(fake->imageEntered.tryAcquire(1, kWaitMs));

    QList<FakeDecartDriver::ImageCall> calls = fake->imageCalls();
    QCOMPARE(calls.size(), 2);
    QCOMPARE(calls.constFirst().image, imagePayload(0));
    QCOMPARE(calls.constFirst().prompt, QStringLiteral("prompt-0"));
    QVERIFY(!calls.constFirst().enhance);
    QCOMPARE(calls.constLast().image, imagePayload(newestIndex));
    QCOMPARE(calls.constLast().prompt, QStringLiteral("prompt-%1").arg(newestIndex));
    QVERIFY(calls.constLast().enhance);

    // An identical resend of the completed outbound state is deduplicated and
    // must not re-enter the driver. The prompt fence after the resend proves
    // whether it posted a job: the worker is idle, so a posted image would have
    // run before the fence.
    session.sendSetImage(imagePayload(newestIndex), QStringLiteral("prompt-%1").arg(newestIndex),
                         newestIndex % 2 == 0);
    session.sendPrompt(QStringLiteral("resend-fence"), true);
    QVERIFY(fake->promptEntered.tryAcquire(1, kWaitMs));
    QCOMPARE(fake->imageCalls().size(), 2);
    QCOMPARE(imageAcks.count(), 2);

    // One job may be in flight and at most one may be pending: a queued image is
    // erased by clear-image while the in-flight call still completes.
    fake->blockNextImage();
    session.sendSetImage(QStringLiteral("stage7-image-inflight-A"), QStringLiteral("inflight-A"),
                         false);
    QVERIFY(fake->imageEntered.tryAcquire(1, kWaitMs));
    session.sendSetImage(QStringLiteral("stage7-image-queued-B"), QStringLiteral("queued-B"), true);
    session.sendClearImage();
    fake->releaseImage.release();
    session.sendPrompt(QStringLiteral("clear-fence"), true);
    QVERIFY(fake->promptEntered.tryAcquire(1, kWaitMs));
    calls = fake->imageCalls();
    QCOMPARE(calls.size(), 3);
    QCOMPARE(calls.constLast().image, QStringLiteral("stage7-image-inflight-A"));
    for (const FakeDecartDriver::ImageCall &call : calls)
        QVERIFY2(call.image != QStringLiteral("stage7-image-queued-B"),
                 "clear-image failed to erase the queued image job");
    QCOMPARE(fake->clearCallCount(), 1);

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

void PerformanceRegressionTest::identicalRemoteFramesAreSuppressed()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);
    QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
    const DecartDriverCallbacks callbacks = fake->callbacks();

    const QImage original = solidImage(QColor(12, 34, 56, 255));
    const QImage changed = solidImage(QColor(98, 76, 54, 255));

    callbacks.onFrame(original);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 1);

    // A duplicate burst must not queue flushes, deliver frames, or grow any
    // pending state; one event turn is enough to observe the absence.
    for (int index = 0; index < 32; ++index)
        callbacks.onFrame(original);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 1);

    callbacks.onFrame(changed);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 2);
    const QImage delivered = qvariant_cast<QImage>(frames.constLast().constFirst());
    QCOMPARE(delivered.pixelColor(0, 0), changed.pixelColor(0, 0));

    // Suppression tracks the last delivered digest: after the interleaved
    // change, the earlier content becomes new again, and a duplicate of the
    // last delivered frame is suppressed once more.
    callbacks.onFrame(original);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 3);

    callbacks.onFrame(original);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 3);

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

void PerformanceRegressionTest::invalidRemoteFramesAreIgnored()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);
    QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
    const DecartDriverCallbacks callbacks = fake->callbacks();

    callbacks.onFrame(QImage());
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 0);
    QVERIFY(!session.videoSink()->videoFrame().isValid());

    const QImage valid = solidImage(QColor(12, 34, 56, 255));
    callbacks.onFrame(valid);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 1);
    for (int index = 0; index < 6; ++index)
        callbacks.onFrame(QImage());
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 1);
    // The sink keeps showing the last valid content; invalid frames never touch it.
    QCOMPARE(session.videoSink()->videoFrame().toImage().pixelColor(0, 0),
             valid.pixelColor(0, 0));

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

void PerformanceRegressionTest::outOfOrderDuplicateDoesNotCancelNewerRemoteFrame()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);
    QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
    const DecartDriverCallbacks callbacks = fake->callbacks();
    const QImage first = solidImage(QColor(12, 34, 56, 255));
    const QImage newest = solidImage(QColor(98, 76, 54, 255));
    callbacks.onFrame(first);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 1);

    // The older duplicate arrives after a newer image but before its queued GUI
    // flush. It must not cancel the pending newest image.
    callbacks.onFrame(newest);
    callbacks.onFrame(first);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 2);
    QCOMPARE(qvariant_cast<QImage>(frames.constLast().constFirst()).pixelColor(0, 0),
             newest.pixelColor(0, 0));

    callbacks.onFrame(newest);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 2);

    callbacks.onFrame(first);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 3);

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

void PerformanceRegressionTest::staleGenerationFramesAreSuppressed()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);
    QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
    const DecartDriverCallbacks staleCallbacks = fake->callbacks();
    const QImage imageA = solidImage(QColor(12, 34, 56, 255));
    const QImage imageB = solidImage(QColor(200, 40, 10, 255));

    staleCallbacks.onFrame(imageA);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 1);
    QCOMPARE(sinkPixel(session.videoSink()), imageA.pixelColor(0, 0));

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
    connectFake(session, fake);

    // Frames from the superseded driver generation are dropped after a
    // reconnect, whatever their content.
    staleCallbacks.onFrame(imageB);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 1);
    QCOMPARE(sinkPixel(session.videoSink()), imageA.pixelColor(0, 0));

    // A new generation re-delivers previously seen content: the digest fence is
    // per generation, not per session lifetime.
    const DecartDriverCallbacks freshCallbacks = fake->callbacks();
    freshCallbacks.onFrame(imageA);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 2);
    QCOMPARE(sinkPixel(session.videoSink()), imageA.pixelColor(0, 0));

    staleCallbacks.onFrame(imageB);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 2);

    freshCallbacks.onFrame(imageB);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 3);
    QCOMPARE(sinkPixel(session.videoSink()), imageB.pixelColor(0, 0));

    freshCallbacks.onFrame(imageB);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 3);

    session.stop();
    // Two connected drivers were torn down (the first by the explicit stop, the
    // second by the final one; the initial connect's internal stop had no
    // driver yet).
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 2, kWaitMs);
}

void PerformanceRegressionTest::frameConversionDoesNotBlockGuiProducer()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);
    const void *guiThread = QThread::currentThreadId();

    const QVideoFrameFormat format(QSize(8, 8), QVideoFrameFormat::Format_RGBA8888);
    constexpr int kRequiredHeartbeats = 32;
    // The frames stay alive until the session is stopped: the capture thread
    // may still be inside map() or hold its own copy when a round's assertions
    // finish, so dropping the producer's reference at the round boundary can
    // let the capture thread run the buffer destructor while this test still
    // inspects the fixture. QVideoFrame shares the buffer, so holding both
    // frames for the whole function keeps the buffer alive for every access.
    QVideoFrame heldFrames[2];

    // Two held conversions in a row: a regression that only leaks the work onto
    // the GUI thread after the first frame must still be caught.
    for (int round = 0; round < 2; ++round) {
        auto buffer = std::make_unique<BlockingVideoBuffer>(format, round == 0 ? 64 : 89);
        auto *blocking = buffer.get();
        heldFrames[round] = QVideoFrame(std::move(buffer));
        session.pushFrame(heldFrames[round]);
        QVERIFY(blocking->mapEntered.tryAcquire(1, kWaitMs));

        bool pushReturned = false;
        int heartbeats = 0;
        QEventLoop loop;
        QTimer heartbeat;
        heartbeat.setInterval(0);
        connect(&heartbeat, &QTimer::timeout, &loop, [&] {
            ++heartbeats;
            if (pushReturned && heartbeats >= kRequiredHeartbeats)
                loop.quit();
        });
        heartbeat.start();
        QTimer failsafe;
        failsafe.setSingleShot(true);
        connect(&failsafe, &QTimer::timeout, &loop, &QEventLoop::quit);
        failsafe.start(2 * kWaitMs);
        QTimer::singleShot(0, &session, [&session, &pushReturned, round] {
            session.pushFrame(QVideoFrame(solidImage(QColor(1 + round, 2, 3, 255))));
            pushReturned = true;
        });
        loop.exec();

        // Success requires the GUI push to finish, and the event loop to keep
        // servicing timers, while the capture thread is still inside map(). The
        // fake map has its own bounded release, so a regression fails cleanly
        // instead of deadlocking the test process.
        const bool returnedWhileConversionWasBlocked =
            pushReturned && heartbeats >= kRequiredHeartbeats && blocking->mapBlocked();
        blocking->releaseMap.release();
        QVERIFY2(returnedWhileConversionWasBlocked,
                 "pushFrame waited for video-frame conversion on the GUI thread");
        QVERIFY(blocking->mapCalls() >= 1);
        QVERIFY2(blocking->lastMapThread() != guiThread,
                 "video-frame conversion ran on the GUI thread");
    }

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

void PerformanceRegressionTest::invalidInputFrameClearsPendingCapture()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);

    const QColor first(20, 40, 60, 255);
    const QColor second(140, 30, 80, 255);
    session.pushFrame(QVideoFrame(solidImage(first)));
    QVERIFY(QTest::qWaitFor([&fake] { return fake->captureCallCount() > 0; }, kWaitMs));

    // An invalid frame is a teardown barrier for the repeating 30 fps capture:
    // it must not resurface the previous content on later ticks.
    session.pushFrame(QVideoFrame{});
    const int capturesBeforeInvalid = fake->captureCallCount();
    QTest::qWait(150);
    QCOMPARE(fake->captureCallCount(), capturesBeforeInvalid);

    // The single-slot mailbox is replaced, not appended: the next capture
    // carries only the newest valid frame.
    session.pushFrame(QVideoFrame(solidImage(second)));
    QVERIFY(QTest::qWaitFor([&fake, capturesBeforeInvalid] {
                return fake->captureCallCount() > capturesBeforeInvalid;
            }, kWaitMs));

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);

    const QList<QImage> calls = fake->captureCalls();
    QVERIFY(!calls.isEmpty());
    int switchedAt = -1;
    for (int index = 0; index < calls.size(); ++index) {
        QVERIFY(!calls.at(index).isNull());
        if (calls.at(index).pixelColor(0, 0) == second)
            switchedAt = index;
    }
    QVERIFY2(switchedAt >= 0, "the newest valid frame was never captured");
    for (int index = 0; index < switchedAt; ++index)
        QCOMPARE(calls.at(index).pixelColor(0, 0), first);
    for (int index = switchedAt; index < calls.size(); ++index)
        QCOMPARE(calls.at(index).pixelColor(0, 0), second);
}

void PerformanceRegressionTest::captureFrameMailboxIsLatestWins()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);

    // Hold the first conversion off the GUI thread while a burst overwrites the
    // single input mailbox. The repeating 30 fps publisher may capture the
    // newest frame more than once, but no intermediate burst frame may escape.
    const QVideoFrameFormat format(QSize(8, 8), QVideoFrameFormat::Format_RGBA8888);
    const QColor newest1(9, 87, 143, 255);
    const QColor newest2(200, 30, 60, 255);
    constexpr int burstSize = 48;

    auto buffer1 = std::make_unique<BlockingVideoBuffer>(format, 127);
    auto *blocking1 = buffer1.get();
    QVideoFrame heldFrame1(std::move(buffer1));
    session.pushFrame(heldFrame1);
    QVERIFY(blocking1->mapEntered.tryAcquire(1, kWaitMs));

    for (int index = 1; index < burstSize; ++index)
        session.pushFrame(QVideoFrame(solidImage(QColor(index, 255 - index, 17, 255))));
    session.pushFrame(QVideoFrame(solidImage(newest1)));
    blocking1->releaseMap.release();

    QTRY_VERIFY_WITH_TIMEOUT(fake->captureCallCount() >= 2, kWaitMs);

    // Repeat the whole hold-burst-release cycle on the same session to prove the
    // mailbox keeps collapsing under repeated bursts.
    auto buffer2 = std::make_unique<BlockingVideoBuffer>(format, 89);
    auto *blocking2 = buffer2.get();
    QVideoFrame heldFrame2(std::move(buffer2));
    session.pushFrame(heldFrame2);
    QVERIFY(blocking2->mapEntered.tryAcquire(1, kWaitMs));

    for (int index = 1; index < burstSize; ++index)
        session.pushFrame(QVideoFrame(solidImage(QColor(250 - index, index, 91, 255))));
    session.pushFrame(QVideoFrame(solidImage(newest2)));
    blocking2->releaseMap.release();

    QTRY_VERIFY_WITH_TIMEOUT(fake->captureCallCount() >= 4, kWaitMs);
    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);

    const QList<QImage> calls = fake->captureCalls();
    QVERIFY(calls.size() >= 4);
    // QImage-backed frames keep an opaque alpha through conversion, while the
    // raw held buffers arrive carrying their fill value as the alpha channel.
    // Each held conversion is therefore uniquely identifiable by its alpha
    // signature without depending on the conversion's RGB rounding.
    QCOMPARE(calls.constFirst().pixelColor(0, 0).alpha(), 127);
    int secondHold = -1;
    for (int index = 1; index < calls.size(); ++index) {
        if (calls.at(index).pixelColor(0, 0).alpha() == 89) {
            secondHold = index;
            break;
        }
    }
    QVERIFY2(secondHold > 0, "the second held conversion was never captured");
    for (int index = 1; index < secondHold; ++index)
        QCOMPARE(calls.at(index).pixelColor(0, 0), newest1);
    for (int index = secondHold + 1; index < calls.size(); ++index)
        QCOMPARE(calls.at(index).pixelColor(0, 0), newest2);
}

void PerformanceRegressionTest::auxSinkRegistryStaysBounded()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    int auxDeliveries = 0;
    DecartLiveKitSession session;
    connectFake(session, fake);
    QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
    const DecartDriverCallbacks callbacks = fake->callbacks();
    QVideoSink aux;
    connect(&aux, &QVideoSink::videoFrameChanged, &aux,
            [&auxDeliveries](const QVideoFrame &) { ++auxDeliveries; });

    // Duplicate registration and null registration must not grow the sink
    // registry or multiply delivery.
    for (int index = 0; index < 64; ++index)
        session.addAuxSink(&aux);
    session.addAuxSink(nullptr);
    const QImage imageA = solidImage(QColor(15, 80, 160, 255));
    QVERIFY(deliverAndWait(callbacks, imageA, frames, 1));
    QCOMPARE(auxDeliveries, 1);
    QCOMPARE(sinkPixel(&aux), imageA.pixelColor(0, 0));

    // An externally deleted sink is pruned from the registry without touching
    // the remaining deliveries.
    auto *ghost = new QVideoSink();
    session.addAuxSink(ghost);
    delete ghost;
    const QImage imageB = solidImage(QColor(70, 130, 20, 255));
    QVERIFY(deliverAndWait(callbacks, imageB, frames, 2));
    QCOMPARE(auxDeliveries, 2);
    QCOMPARE(sinkPixel(&aux), imageB.pixelColor(0, 0));

    // Removal is honoured on the next flush.
    session.removeAuxSink(&aux);
    const QImage imageC = solidImage(QColor(210, 170, 30, 255));
    QVERIFY(deliverAndWait(callbacks, imageC, frames, 3));
    QCOMPARE(auxDeliveries, 2);
    QCOMPARE(sinkPixel(&aux), imageB.pixelColor(0, 0));

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

void PerformanceRegressionTest::auxSinkReentrancyMutationKeepsSingleFlushOrder()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    // Captured locals are declared before the session so sink callbacks can
    // never outlive them.
    QStringList order;
    bool sinkASelfRemoved = false;
    bool sinkBMutated = false;
    bool sinkDReinjected = false;
    QVideoSink *sinkC = nullptr;
    QVideoSink *sinkD = nullptr;
    DecartLiveKitSession session;
    connectFake(session, fake);
    const DecartDriverCallbacks callbacks = fake->callbacks();
    QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);

    const QImage image1 = solidImage(QColor(10, 20, 30, 255));
    const QImage image2 = solidImage(QColor(40, 50, 60, 255));
    const QImage image3 = solidImage(QColor(70, 80, 90, 255));
    const QImage image4 = solidImage(QColor(100, 110, 120, 255));

    connect(session.videoSink(), &QVideoSink::videoFrameChanged, &session,
            [&order](const QVideoFrame &) { order.append(QStringLiteral("main")); });

    QVideoSink sinkA;
    QVideoSink sinkB;
    sinkC = new QVideoSink(); // deleted from inside sink B's notification
    sinkD = new QVideoSink(); // added from inside sink B's notification
    const auto cleanup = qScopeGuard([&sinkC, &sinkD] {
        delete sinkC;
        delete sinkD;
    });

    connect(&sinkA, &QVideoSink::videoFrameChanged, &sinkA, [&](const QVideoFrame &) {
        order.append(QStringLiteral("A"));
        if (!sinkASelfRemoved) {
            sinkASelfRemoved = true;
            session.removeAuxSink(&sinkA);
        }
    });
    connect(&sinkB, &QVideoSink::videoFrameChanged, &sinkB, [&](const QVideoFrame &) {
        order.append(QStringLiteral("B"));
        if (!sinkBMutated) {
            sinkBMutated = true;
            session.addAuxSink(sinkD);
            delete sinkC;
            sinkC = nullptr;
        }
    });
    connect(sinkC, &QVideoSink::videoFrameChanged, sinkC,
            [&order](const QVideoFrame &) { order.append(QStringLiteral("C")); });
    connect(sinkD, &QVideoSink::videoFrameChanged, sinkD, [&](const QVideoFrame &) {
        order.append(QStringLiteral("D"));
        if (!sinkDReinjected) {
            sinkDReinjected = true;
            // A frame submitted from inside a sink notification is delivered by
            // one trailing flush, never by a nested flush.
            order.append(QStringLiteral("reentrant-frame3"));
            callbacks.onFrame(image3);
        }
    });

    session.addAuxSink(&sinkA);
    session.addAuxSink(&sinkB);
    session.addAuxSink(sinkC);

    // Flush 1: main first, then A and B; C is deleted by B before its turn and
    // must be skipped, D is only visible to later flushes.
    QVERIFY(deliverAndWait(callbacks, image1, frames, 1));
    QCOMPARE(sinkC, nullptr);
    QCOMPARE(order.size(), 3);
    QCOMPARE(order.mid(0, 3),
             QStringList({QStringLiteral("main"), QStringLiteral("A"), QStringLiteral("B")}));

    // Flush 2: registry mutations from flush 1 apply; D's notification
    // re-submits a frame, which must not nest a flush.
    QVERIFY(deliverAndWait(callbacks, image2, frames, 2));
    QCOMPARE(frames.count(), 2);
    QCOMPARE(order.size(), 7);
    QCOMPARE(order.mid(3, 4),
             QStringList({QStringLiteral("main"), QStringLiteral("B"), QStringLiteral("D"),
                          QStringLiteral("reentrant-frame3")}));

    // Flush 3 (trailing): the re-submitted frame reaches every live sink once,
    // after the flush that re-submitted it completed.
    QVERIFY(QTest::qWaitFor([&frames] { return frames.count() >= 3; }, kWaitMs));
    QCOMPARE(frames.count(), 3);
    QCOMPARE(order.size(), 10);
    QCOMPARE(order.mid(7, 3),
             QStringList({QStringLiteral("main"), QStringLiteral("B"), QStringLiteral("D")}));
    QCOMPARE(sinkPixel(session.videoSink()), image3.pixelColor(0, 0));
    QCOMPARE(sinkPixel(&sinkB), image3.pixelColor(0, 0));
    QCOMPARE(sinkPixel(sinkD), image3.pixelColor(0, 0));
    QCOMPARE(sinkPixel(&sinkA), image1.pixelColor(0, 0));

    // External deletion between flushes: the deleted sink silently leaves the
    // registry and later flushes keep their order.
    delete sinkD;
    sinkD = nullptr;
    QVERIFY(deliverAndWait(callbacks, image4, frames, 4));
    QCOMPARE(frames.count(), 4);
    QCOMPARE(order.size(), 12);
    QCOMPARE(order.mid(10, 2),
             QStringList({QStringLiteral("main"), QStringLiteral("B")}));
    QCOMPARE(sinkPixel(session.videoSink()), image4.pixelColor(0, 0));
    QCOMPARE(sinkPixel(&sinkB), image4.pixelColor(0, 0));

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

void PerformanceRegressionTest::sessionDestructionFromSinkCallbackIsGuarded()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    bool mainDelivered = false;
    bool destroyedInsideCallback = false;
    auto *session = new DecartLiveKitSession();
    connectFake(*session, fake);
    const auto callbacks = fake->callbacks();
    QSignalSpy frames(session, &DecartLiveKitSession::frameReady);

    connect(session->videoSink(), &QVideoSink::videoFrameChanged, session,
            [&mainDelivered](const QVideoFrame &) { mainDelivered = true; });

    // The production contract allows sink notifications to destroy the session
    // itself. The unowned aux sink outlives the session on purpose so the
    // sender of the notification is never the object being deleted.
    QVideoSink *auxSink = new QVideoSink();
    const auto cleanup = qScopeGuard([&auxSink] { delete auxSink; });
    connect(auxSink, &QVideoSink::videoFrameChanged, auxSink, [&](const QVideoFrame &) {
        if (!destroyedInsideCallback) {
            destroyedInsideCallback = true;
            delete session;
            session = nullptr;
        }
    });
    session->addAuxSink(auxSink);

    callbacks.onFrame(solidImage(QColor(5, 6, 7, 255)));
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QVERIFY(destroyedInsideCallback);
    QVERIFY(mainDelivered);
    // The main sink saw the frame, but frameReady must not escape from a flush
    // whose session died mid-notification.
    QCOMPARE(frames.count(), 0);

    // Retained driver callbacks stay callable and inert after destruction.
    callbacks.onFrame(solidImage(QColor(8, 9, 10, 255)));
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), 0);
}

void PerformanceRegressionTest::sessionDestructionJoinsBlockedCaptureThread()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    auto *session = new DecartLiveKitSession();
    connectFake(*session, fake);

    const QVideoFrameFormat format(QSize(8, 8), QVideoFrameFormat::Format_RGBA8888);
    auto buffer = std::make_unique<BlockingVideoBuffer>(format, 64, 1500);
    auto *blocking = buffer.get();
    QVideoFrame heldFrame(std::move(buffer));
    session->pushFrame(heldFrame);
    QVERIFY(blocking->mapEntered.tryAcquire(1, kWaitMs));

    // Destruction must join a capture thread that is still blocked inside
    // frame conversion instead of deadlocking or leaking the thread.
    QElapsedTimer teardown;
    teardown.start();
    delete session;
    QVERIFY2(teardown.elapsed() < 10000,
             "session destruction hung while joining the blocked capture thread");
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

void PerformanceRegressionTest::retainedDriverCallbacksAreInertAfterDestruction()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    auto *session = new DecartLiveKitSession();
    connectFake(*session, fake);
    const auto callbacks = fake->callbacks();
    QSignalSpy frames(session, &DecartLiveKitSession::frameReady);

    // A foreign reader thread keeps emitting while the GUI drains the flushes.
    std::thread emitter([&callbacks] {
        for (int index = 0; index < 64; ++index)
            callbacks.onFrame(solidImage(QColor(30 + index, 120, 200, 255)));
    });
    QTRY_VERIFY_WITH_TIMEOUT(frames.count() >= 1, kWaitMs);
    emitter.join();
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    const int deliveredBeforeTeardown = frames.count();
    QVERIFY(deliveredBeforeTeardown >= 1);
    QVERIFY(deliveredBeforeTeardown <= 64);

    QElapsedTimer teardown;
    teardown.start();
    delete session;
    QVERIFY2(teardown.elapsed() < 10000,
             "session destruction hung waiting for in-flight driver callbacks");
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), deliveredBeforeTeardown);

    // Every retained closure must be inert after the destructor: calling it
    // neither crashes nor revives the dead session.
    callbacks.onFrame(solidImage(QColor(1, 1, 2, 255)));
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(frames.count(), deliveredBeforeTeardown);
}

void PerformanceRegressionTest::outboundQueueHasQuantitativeCeilings()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);

    fake->blockNextImage();
    session.sendSetImage(imagePayload(0), QStringLiteral("blocked-image"), false);
    QVERIFY(fake->imageEntered.tryAcquire(1, kWaitMs));
    const auto releaseBlockedCall = qScopeGuard([&fake] { fake->releaseImage.release(); });
    QSignalSpy promptAcks(&session, &DecartLiveKitSession::promptAck);
    QSignalSpy imageAcks(&session, &DecartLiveKitSession::setImageAck);

    constexpr int commandCount = 256;
    constexpr qint64 timeCeilingMs = 2000;
    constexpr qint64 rssCeilingKiB = PerformanceRegression::sanitizerRssCeilingKiB(12 * 1024, 128 * 1024);
    const QString payload(128 * 1024, QLatin1Char('p'));
    const auto imageFor = [&payload](int index) {
        return QStringLiteral("data:image/png;base64,stage7-%1-").arg(index) + payload;
    };

    // Populate allocator and latest-wins slots before taking the baseline. The
    // worker remains blocked, so these commands cannot escape into the driver.
    for (int index = -8; index < 0; ++index) {
        session.sendPrompt(QStringLiteral("warm-prompt-%1").arg(index), false);
        session.sendSetImage(imageFor(index), QStringLiteral("warm-image-%1").arg(index), false);
    }

    const qint64 rssBefore = PerformanceRegression::processRssKiB();
    QElapsedTimer timer;
    timer.start();
    for (int index = 0; index < commandCount; ++index) {
        session.sendPrompt(QStringLiteral("prompt-%1").arg(index), false);
        session.sendSetImage(imageFor(index), QStringLiteral("image-prompt-%1").arg(index), false);
    }
    const qint64 elapsedMs = timer.elapsed();
    const qint64 rssAfter = PerformanceRegression::processRssKiB();
    const qint64 rssDelta = PerformanceRegression::rssGrowthKiB(rssBefore, rssAfter);
    qInfo("PERF outbound_queue elapsed_ms=%lld ceiling_ms=%lld rss_delta_kib=%lld rss_ceiling_kib=%lld payload_mib=32",
          static_cast<long long>(elapsedMs), static_cast<long long>(timeCeilingMs),
          static_cast<long long>(rssDelta), static_cast<long long>(rssCeilingKiB));

    QCOMPARE(fake->imageCalls().size(), 1);
    QVERIFY(fake->promptCalls().isEmpty());
    QVERIFY2(elapsedMs <= timeCeilingMs,
             qPrintable(QStringLiteral("256 outbound replacements took %1 ms (ceiling %2 ms)")
                            .arg(elapsedMs).arg(timeCeilingMs)));
#ifdef Q_OS_LINUX
    QVERIFY2(rssDelta >= 0 && rssDelta <= rssCeilingKiB,
             qPrintable(QStringLiteral("32 MiB superseded outbound payload retained %1 KiB RSS (ceiling %2 KiB)")
                            .arg(rssDelta).arg(rssCeilingKiB)));
#endif

    // The timing/memory assertions do not replace the behavioral fence: only
    // the blocked image and newest prompt/image may execute after release.
    fake->releaseImage.release();
    QTRY_COMPARE_WITH_TIMEOUT(promptAcks.count(), 1, kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(imageAcks.count(), 2, kWaitMs);
    const QList<FakeDecartDriver::PromptCall> prompts = fake->promptCalls();
    QCOMPARE(prompts.size(), 1);
    QCOMPARE(prompts.constFirst().prompt, QStringLiteral("prompt-%1").arg(commandCount - 1));
    QVERIFY(!prompts.constFirst().enhance);
    const QList<FakeDecartDriver::ImageCall> images = fake->imageCalls();
    QCOMPARE(images.size(), 2);
    QCOMPARE(images.constLast().image, imageFor(commandCount - 1));
    QCOMPARE(images.constLast().prompt,
             QStringLiteral("image-prompt-%1").arg(commandCount - 1));

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

void PerformanceRegressionTest::guiProducerBurstHasQuantitativeCeilings()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);

    const QVideoFrameFormat heldFormat(QSize(8, 8), QVideoFrameFormat::Format_RGBA8888);
    auto heldBuffer = std::make_unique<BlockingVideoBuffer>(heldFormat, 77);
    auto *blocking = heldBuffer.get();
    // The producer owns a frame reference for the whole function: the mailbox
    // is latest-wins by design, so handing the only reference to a temporary
    // would let the capture thread destroy the buffer while this test still
    // inspects the fixture.
    QVideoFrame heldFrame(std::move(heldBuffer));
    session.pushFrame(heldFrame);
    QVERIFY(blocking->mapEntered.tryAcquire(1, kWaitMs));
    const auto releaseConversion = qScopeGuard([&blocking] { blocking->releaseMap.release(); });

    // Each source image dies after pushFrame(). A retained FIFO therefore keeps
    // about 169 MiB of unique pixels alive; the correct single-slot mailbox
    // retains only its newest frame. Image construction is intentionally inside
    // the measured producer workload.
    constexpr int frameCount = 192;
    constexpr int width = 640;
    constexpr int height = 360;
    constexpr qint64 timeCeilingMs = 2000;
    constexpr qint64 rssCeilingKiB = PerformanceRegression::sanitizerRssCeilingKiB(48 * 1024, 256 * 1024);
    QColor newest;
    const qint64 rssBefore = PerformanceRegression::processRssKiB();
    QElapsedTimer timer;
    timer.start();
    for (int index = 0; index < frameCount; ++index) {
        QImage image(width, height, QImage::Format_RGBA8888);
        QVERIFY(!image.isNull());
        newest = QColor(index, 255 - index, (index * 37) % 256, 255);
        image.fill(newest);
        session.pushFrame(QVideoFrame(image));
    }
    const qint64 elapsedMs = timer.elapsed();
    const qint64 rssAfter = PerformanceRegression::processRssKiB();
    const qint64 rssDelta = PerformanceRegression::rssGrowthKiB(rssBefore, rssAfter);
    qInfo("PERF gui_capture_mailbox elapsed_ms=%lld ceiling_ms=%lld rss_delta_kib=%lld rss_ceiling_kib=%lld unique_payload_mib=169",
          static_cast<long long>(elapsedMs), static_cast<long long>(timeCeilingMs),
          static_cast<long long>(rssDelta), static_cast<long long>(rssCeilingKiB));

    QVERIFY(blocking->mapBlocked());
    QVERIFY2(elapsedMs <= timeCeilingMs,
             qPrintable(QStringLiteral("192 GUI frame replacements took %1 ms while conversion was blocked (ceiling %2 ms)")
                            .arg(elapsedMs).arg(timeCeilingMs)));
#ifdef Q_OS_LINUX
    QVERIFY2(rssDelta >= 0 && rssDelta <= rssCeilingKiB,
             qPrintable(QStringLiteral("169 MiB producer burst retained %1 KiB RSS (ceiling %2 KiB)")
                            .arg(rssDelta).arg(rssCeilingKiB)));
#endif

    blocking->releaseMap.release();
    QTRY_VERIFY_WITH_TIMEOUT(fake->captureCallCount() >= 2, kWaitMs);
    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
    const QList<QImage> captures = fake->captureCalls();
    QVERIFY(captures.size() >= 2);
    QCOMPARE(captures.constLast().size(), QSize(width, height));
    QCOMPARE(captures.constLast().pixelColor(0, 0), newest);
}

void PerformanceRegressionTest::remoteFrameFanoutHasQuantitativeCeilings()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);
    const DecartDriverCallbacks callbacks = fake->callbacks();
    int deliveredFrames = 0;
    connect(&session, &DecartLiveKitSession::frameReady, &session,
            [&deliveredFrames](const QImage &) { ++deliveredFrames; });

    constexpr int auxSinkCount = 8;
    std::vector<std::unique_ptr<QVideoSink>> auxSinks;
    auxSinks.reserve(auxSinkCount);
    for (int index = 0; index < auxSinkCount; ++index) {
        auto sink = std::make_unique<QVideoSink>();
        session.addAuxSink(sink.get());
        auxSinks.push_back(std::move(sink));
    }

    constexpr int width = 640;
    constexpr int height = 360;
    const QImage warmup = [&] {
        QImage image(width, height, QImage::Format_RGBA8888);
        image.fill(QColor(1, 2, 3, 255));
        return image;
    }();
    callbacks.onFrame(warmup);
    QTRY_COMPARE_WITH_TIMEOUT(deliveredFrames, 1, kWaitMs);

    constexpr int frameCount = 64;
    constexpr qint64 fanoutCeilingMs = 6000;
    constexpr qint64 fanoutRssCeilingKiB = PerformanceRegression::sanitizerRssCeilingKiB(32 * 1024, 64 * 1024);
    QColor newest;
    const qint64 rssBefore = PerformanceRegression::processRssKiB();
    QElapsedTimer fanoutTimer;
    fanoutTimer.start();
    for (int index = 0; index < frameCount; ++index) {
        QImage image(width, height, QImage::Format_RGBA8888);
        QVERIFY(!image.isNull());
        newest = QColor(255 - index, index, (index * 29) % 256, 255);
        image.fill(newest);
        callbacks.onFrame(image);
        QCoreApplication::processEvents(QEventLoop::AllEvents);
    }
    const qint64 fanoutMs = fanoutTimer.elapsed();
    const qint64 rssAfter = PerformanceRegression::processRssKiB();
    const qint64 fanoutRssDelta = PerformanceRegression::rssGrowthKiB(rssBefore, rssAfter);
    qInfo("PERF remote_fanout elapsed_ms=%lld ceiling_ms=%lld rss_delta_kib=%lld rss_ceiling_kib=%lld frames=64 sinks=9",
          static_cast<long long>(fanoutMs), static_cast<long long>(fanoutCeilingMs),
          static_cast<long long>(fanoutRssDelta), static_cast<long long>(fanoutRssCeilingKiB));
    QCOMPARE(deliveredFrames, frameCount + 1);
    QVERIFY2(fanoutMs <= fanoutCeilingMs,
             qPrintable(QStringLiteral("64 hashed frames fanned out to nine sinks in %1 ms (ceiling %2 ms)")
                            .arg(fanoutMs).arg(fanoutCeilingMs)));
#ifdef Q_OS_LINUX
    QVERIFY2(fanoutRssDelta >= 0 && fanoutRssDelta <= fanoutRssCeilingKiB,
             qPrintable(QStringLiteral("remote fanout retained %1 KiB RSS (ceiling %2 KiB)")
                            .arg(fanoutRssDelta).arg(fanoutRssCeilingKiB)));
#endif
    QCOMPARE(sinkPixel(session.videoSink()), newest);
    for (const auto &sink : auxSinks)
        QCOMPARE(sinkPixel(sink.get()), newest);

    // Duplicate callbacks still pay the bounded digest cost, but must not queue
    // a GUI flush or allocate frame history. This measures 225 MiB of hashing.
    QImage duplicate(width, height, QImage::Format_RGBA8888);
    duplicate.fill(QColor(11, 22, 33, 255));
    callbacks.onFrame(duplicate);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    const int deliveredBeforeDuplicates = deliveredFrames;
    constexpr int duplicateCount = 256;
    // Keep several times the measured one-CPU cost as scheduler/instrumentation
    // headroom while still rejecting a >3x digest-path regression.
    constexpr qint64 duplicateCeilingMs = 5000;
    constexpr qint64 duplicateRssCeilingKiB = 8 * 1024;
    const qint64 duplicateRssBefore = PerformanceRegression::processRssKiB();
    QElapsedTimer duplicateTimer;
    duplicateTimer.start();
    for (int index = 0; index < duplicateCount; ++index)
        callbacks.onFrame(duplicate);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    const qint64 duplicateMs = duplicateTimer.elapsed();
    const qint64 duplicateRssAfter = PerformanceRegression::processRssKiB();
    const qint64 duplicateRssDelta =
        PerformanceRegression::rssGrowthKiB(duplicateRssBefore, duplicateRssAfter);
    qInfo("PERF remote_duplicate_digest elapsed_ms=%lld ceiling_ms=%lld rss_delta_kib=%lld rss_ceiling_kib=%lld hashed_mib=225",
          static_cast<long long>(duplicateMs), static_cast<long long>(duplicateCeilingMs),
          static_cast<long long>(duplicateRssDelta), static_cast<long long>(duplicateRssCeilingKiB));
    QCOMPARE(deliveredFrames, deliveredBeforeDuplicates);
    QVERIFY2(duplicateMs <= duplicateCeilingMs,
             qPrintable(QStringLiteral("256 duplicate frame digests took %1 ms (ceiling %2 ms)")
                            .arg(duplicateMs).arg(duplicateCeilingMs)));
#ifdef Q_OS_LINUX
    QVERIFY2(duplicateRssDelta >= 0 && duplicateRssDelta <= duplicateRssCeilingKiB,
             qPrintable(QStringLiteral("duplicate suppression retained %1 KiB RSS (ceiling %2 KiB)")
                            .arg(duplicateRssDelta).arg(duplicateRssCeilingKiB)));
#endif

    session.stop();
    QTRY_COMPARE_WITH_TIMEOUT(fake->disconnectCalls(), 1, kWaitMs);
}

#ifndef OMEGAMORPH_LIVEKIT_TRANSPORT_TEST_ONLY
void PerformanceRegressionTest::recordingStopsWhenPeerIsDestroyedExternally()
{
    QStringList stopReasons;
    MediaController controller;
    auto fake = std::make_shared<FakeDecartDriver>();
    auto *session = new DecartLiveKitSession();
    connectFake(*session, fake);
    const auto callbacks = fake->callbacks();

    controller.setRealtimeSession(session);
    QVERIFY(controller.startPeer());

    QTemporaryDir outputDirectory;
    QVERIFY(outputDirectory.isValid());
    connect(&controller, &MediaController::recordingStartRequested, &controller,
            [&controller](const QString &path) { controller.recordingDidStart(path); });
    connect(&controller, &MediaController::recordingStopRequested, &controller,
            [&controller, &stopReasons](const QString &reason) {
                stopReasons.append(reason);
                controller.recordingDidStop();
            });
    QSignalSpy recordingFrames(&controller, &MediaController::recordingFrameReady);
    QSignalSpy remoteFrames(&controller, &MediaController::remoteFrameReady);

    const QImage imageA = solidImage(QColor(15, 80, 160, 255));
    QVERIFY(controller.startRecording(outputDirectory.filePath(QStringLiteral("take.mp4"))));
    QVERIFY(controller.isRecording());
    QVERIFY(deliverAndWait(callbacks, imageA, recordingFrames, 1));
    QCOMPARE(remoteFrames.count(), 1);

    // External destruction of the non-owned transport is the last notification
    // the recorder can observe; the recording must detach with its reason.
    delete session;
    QCOMPARE(stopReasons, QStringList{QStringLiteral("peer_destroyed")});
    QVERIFY(!controller.isRecording());
    QVERIFY(controller.peer() == nullptr);

    // Frames from the destroyed transport never reach either pipeline again.
    callbacks.onFrame(solidImage(QColor(90, 20, 40, 255)));
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(recordingFrames.count(), 1);
    QCOMPARE(remoteFrames.count(), 1);
}

void PerformanceRegressionTest::recordingDetachesWhenSessionIsReplaced()
{
    QStringList stopReasons;
    MediaController controller;
    auto fakeA = std::make_shared<FakeDecartDriver>();
    auto fakeB = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession sessionA;
    DecartLiveKitSession sessionB;
    connectFake(sessionA, fakeA);
    connectFake(sessionB, fakeB);

    connect(&controller, &MediaController::recordingStartRequested, &controller,
            [&controller](const QString &path) { controller.recordingDidStart(path); });
    connect(&controller, &MediaController::recordingStopRequested, &controller,
            [&controller, &stopReasons](const QString &reason) {
                stopReasons.append(reason);
                controller.recordingDidStop();
            });
    QSignalSpy recordingFrames(&controller, &MediaController::recordingFrameReady);
    QSignalSpy remoteFrames(&controller, &MediaController::remoteFrameReady);

    QTemporaryDir outputDirectory;
    QVERIFY(outputDirectory.isValid());
    controller.setRealtimeSession(&sessionA);
    QVERIFY(controller.startPeer());
    QVERIFY(controller.startRecording(outputDirectory.filePath(QStringLiteral("first.mp4"))));
    const QImage imageA = solidImage(QColor(30, 90, 150, 255));
    QVERIFY(deliverAndWait(fakeA->callbacks(), imageA, recordingFrames, 1));
    QCOMPARE(remoteFrames.count(), 1);

    // Replacing the transport detaches the recorder first: the old session
    // keeps running, but its frames must stop reaching both pipelines.
    controller.setRealtimeSession(nullptr);
    QCOMPARE(stopReasons, QStringList{QStringLiteral("peer_changed")});
    QVERIFY(!controller.isRecording());
    QVERIFY(controller.peer() == nullptr);

    const QImage imageB = solidImage(QColor(70, 130, 20, 255));
    fakeA->callbacks().onFrame(imageB);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(recordingFrames.count(), 1);
    QCOMPARE(remoteFrames.count(), 1);

    // A replacement transport re-arms capture and recording independently.
    controller.setRealtimeSession(&sessionB);
    QVERIFY(controller.startPeer());
    QVERIFY(controller.startRecording(outputDirectory.filePath(QStringLiteral("second.mp4"))));
    const QImage imageC = solidImage(QColor(160, 60, 200, 255));
    QVERIFY(deliverAndWait(fakeB->callbacks(), imageC, recordingFrames, 2));
    QCOMPARE(remoteFrames.count(), 2);

    const QImage imageD = solidImage(QColor(210, 170, 30, 255));
    fakeA->callbacks().onFrame(imageD);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(recordingFrames.count(), 2);
    QCOMPARE(remoteFrames.count(), 2);

    QVERIFY(controller.stopRecording(QStringLiteral("user")));
    QCOMPARE(stopReasons.last(), QStringLiteral("user"));
    QVERIFY(!controller.isRecording());
}

void PerformanceRegressionTest::recordingStartSupersededByPendingStop()
{
    QStringList startRequests;
    QStringList stopReasons;
    MediaController controller;
    auto fake = std::make_shared<FakeDecartDriver>();
    DecartLiveKitSession session;
    connectFake(session, fake);
    controller.setRealtimeSession(&session);
    QVERIFY(controller.startPeer());

    connect(&controller, &MediaController::recordingStartRequested, &controller,
            [&startRequests](const QString &path) { startRequests.append(path); });
    connect(&controller, &MediaController::recordingStopRequested, &controller,
            [&stopReasons](const QString &reason) { stopReasons.append(reason); });
    QSignalSpy recordingFrames(&controller, &MediaController::recordingFrameReady);
    QSignalSpy remoteFrames(&controller, &MediaController::remoteFrameReady);
    QSignalSpy recordingStopped(&controller, &MediaController::recordingStopped);

    QVERIFY(controller.startRecording(QStringLiteral("pending-start.mp4")));
    QCOMPARE(startRequests.size(), 1);
    QVERIFY(!controller.isRecording());

    // The user cancels before the recorder confirms the start.
    QVERIFY(controller.stopRecording(QStringLiteral("user")));
    QCOMPARE(stopReasons, QStringList{QStringLiteral("user")});

    // A late confirmation must never activate the cancelled recording; it is
    // converted into a superseded stop request instead.
    controller.recordingDidStart(QStringLiteral("pending-start.mp4"));
    QCOMPARE(stopReasons,
             QStringList({QStringLiteral("user"), QStringLiteral("superseded")}));
    QVERIFY(!controller.isRecording());
    QVERIFY(controller.recordingPath().isEmpty());

    controller.recordingDidStop();
    QCOMPARE(recordingStopped.count(), 1);

    // Live frames still reach the display pipeline but never the recording.
    const QImage image = solidImage(QColor(45, 140, 220, 255));
    fake->callbacks().onFrame(image);
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(remoteFrames.count(), 1);
    QCOMPARE(recordingFrames.count(), 0);
    QVERIFY(controller.errorCode().isEmpty());
}

void PerformanceRegressionTest::terminalErrorReentrancyKeepsNotificationAtomic()
{
    ApiClient api;
    RealtimeSignaling signaling;
    MediaController media;
    SessionController controller(&api, &signaling, &media);
    auto fake = std::make_shared<FakeDecartDriver>();
    installFake(signaling, fake);

    // No event turn is taken: the API operation remains a local, cancellable
    // stub operation and no provider or network transport is contacted.
    QVERIFY(controller.startSession());
    QSignalSpy errors(&controller, &SessionController::errorOccurred);
    QSignalSpy credits(&controller, &SessionController::insufficientCredits);

    bool restartAttempted = false;
    bool restartAccepted = false;
    bool terminalCreditsObservedReplacement = false;
    connect(&controller, &SessionController::errorOccurred, &controller,
            [&controller, &restartAttempted, &restartAccepted](const QString &, const QString &code) {
                if (code != QLatin1String("insufficient_credits") || restartAttempted)
                    return;
                restartAttempted = true;
                restartAccepted = controller.startSession();
            });
    connect(&controller, &SessionController::insufficientCredits, &controller,
            [&controller, &restartAttempted, &terminalCreditsObservedReplacement] {
                terminalCreditsObservedReplacement = restartAttempted && controller.isActive();
            });

    controller.reportError(QStringLiteral("test terminal credit error"),
                           QStringLiteral("insufficient_credits"));

    QCOMPARE(errors.count(), 1);
    QVERIFY(restartAttempted);
    QVERIFY2(!restartAccepted,
             "a reentrant observer started a replacement inside the terminal notification");
    QVERIFY(!controller.isActive());
    QCOMPARE(controller.state(), SessionController::State::InsufficientCredits);
    QCOMPARE(controller.errorCode(), QStringLiteral("insufficient_credits"));
    QCOMPARE(credits.count(), 1);
    QVERIFY2(!terminalCreditsObservedReplacement,
             "a terminal notification from the old lifecycle escaped into a replacement");
}

void PerformanceRegressionTest::presetSettingsPersistenceIsDebouncedAndFlushesLatestState()
{
    QTemporaryDir temporary;
    QVERIFY(temporary.isValid());
    const bool hadDataHome = qEnvironmentVariableIsSet("XDG_DATA_HOME");
    const bool hadConfigHome = qEnvironmentVariableIsSet("XDG_CONFIG_HOME");
    const QByteArray previousDataHome = qgetenv("XDG_DATA_HOME");
    const QByteArray previousConfigHome = qgetenv("XDG_CONFIG_HOME");
    const QSettings::Format previousSettingsFormat = QSettings::defaultFormat();
    const bool previousTestMode = QStandardPaths::isTestModeEnabled();
    const auto restoreEnvironment = qScopeGuard([hadDataHome, hadConfigHome,
                                                  previousDataHome, previousConfigHome,
                                                  previousSettingsFormat, previousTestMode] {
        QSettings::setDefaultFormat(previousSettingsFormat);
        QStandardPaths::setTestModeEnabled(previousTestMode);
        if (hadDataHome)
            qputenv("XDG_DATA_HOME", previousDataHome);
        else
            qunsetenv("XDG_DATA_HOME");
        if (hadConfigHome)
            qputenv("XDG_CONFIG_HOME", previousConfigHome);
        else
            qunsetenv("XDG_CONFIG_HOME");
    });
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QStandardPaths::setTestModeEnabled(true);
    QVERIFY(qputenv("XDG_DATA_HOME", temporary.filePath(QStringLiteral("data")).toUtf8()));
    QVERIFY(qputenv("XDG_CONFIG_HOME", temporary.filePath(QStringLiteral("config")).toUtf8()));
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorph"));
    QCoreApplication::setApplicationName(QStringLiteral("Stage7PerformanceRegression"));

    PresetModel model;
    model.setActiveTab(QStringLiteral("all"));
    model.setModelFilter(QStringLiteral("all"));
    model.setFolderFilter(QStringLiteral("all"));
    QVERIFY(model.persist());

    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.sync();
    QCOMPARE(settings.status(), QSettings::NoError);
    const QString path = settings.fileName();
    QVERIFY(!path.isEmpty());

    QFileSystemWatcher watcher;
    QVERIFY(watcher.addPath(path));
    QSignalSpy fileChanges(&watcher, &QFileSystemWatcher::fileChanged);

    constexpr int finalRevision = 24;
    for (int revision = 1; revision <= finalRevision; ++revision) {
        model.setActiveTab(revision % 2 == 0 ? QStringLiteral("builtin")
                                            : QStringLiteral("mine"));
        model.setModelFilter(revision % 2 == 0 ? QStringLiteral("lucy-vton")
                                              : QStringLiteral("lucy-restyle"));
        model.setFolderFilter(revision % 2 == 0 ? QStringLiteral("none")
                                               : QStringLiteral("all"));
    }

    // Filter changes must not synchronously flush QSettings. Reading the store
    // before taking an event turn is deterministic and needs no mtime resolution
    // or assertion about the length of the debounce window.
    QSettings beforeDebounce(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    beforeDebounce.sync();
    beforeDebounce.beginGroup(QStringLiteral("presetLibrary"));
    QCOMPARE(beforeDebounce.value(QStringLiteral("activeTab")).toString(), QStringLiteral("all"));
    QCOMPARE(beforeDebounce.value(QStringLiteral("modelFilter")).toString(), QStringLiteral("all"));
    QCOMPARE(beforeDebounce.value(QStringLiteral("folderFilter")).toString(), QStringLiteral("all"));
    beforeDebounce.endGroup();
    QCOMPARE(fileChanges.count(), 0);

    // The storage notification, rather than an arbitrary sleep, gates the
    // trailing-flush check. The burst must leave one coherent newest state.
    QVERIFY(fileChanges.wait(kWaitMs));
    QSettings reloaded(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    reloaded.sync();
    reloaded.beginGroup(QStringLiteral("presetLibrary"));
    QCOMPARE(reloaded.value(QStringLiteral("activeTab")).toString(), QStringLiteral("builtin"));
    QCOMPARE(reloaded.value(QStringLiteral("modelFilter")).toString(), QStringLiteral("lucy-vton"));
    QCOMPARE(reloaded.value(QStringLiteral("folderFilter")).toString(), QStringLiteral("none"));
    reloaded.endGroup();

    // Explicit persist remains the synchronous escape hatch used by shutdown
    // and by callers that require immediate durability.
    model.setActiveTab(QStringLiteral("mine"));
    QVERIFY(model.persist());
    QSettings explicitlyFlushed(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    explicitlyFlushed.sync();
    explicitlyFlushed.beginGroup(QStringLiteral("presetLibrary"));
    QCOMPARE(explicitlyFlushed.value(QStringLiteral("activeTab")).toString(), QStringLiteral("mine"));
    explicitlyFlushed.endGroup();
}

void PerformanceRegressionTest::presetModelHasQuantitativeCeilings()
{
    QTemporaryDir temporary;
    QVERIFY(temporary.isValid());
    const bool hadDataHome = qEnvironmentVariableIsSet("XDG_DATA_HOME");
    const bool hadConfigHome = qEnvironmentVariableIsSet("XDG_CONFIG_HOME");
    const QByteArray previousDataHome = qgetenv("XDG_DATA_HOME");
    const QByteArray previousConfigHome = qgetenv("XDG_CONFIG_HOME");
    const QSettings::Format previousSettingsFormat = QSettings::defaultFormat();
    const bool previousTestMode = QStandardPaths::isTestModeEnabled();
    const QString previousOrganization = QCoreApplication::organizationName();
    const QString previousApplication = QCoreApplication::applicationName();
    const auto restoreEnvironment = qScopeGuard([hadDataHome, hadConfigHome,
                                                  previousDataHome, previousConfigHome,
                                                  previousSettingsFormat, previousTestMode,
                                                  previousOrganization, previousApplication] {
        QSettings::setDefaultFormat(previousSettingsFormat);
        QStandardPaths::setTestModeEnabled(previousTestMode);
        QCoreApplication::setOrganizationName(previousOrganization);
        QCoreApplication::setApplicationName(previousApplication);
        if (hadDataHome)
            qputenv("XDG_DATA_HOME", previousDataHome);
        else
            qunsetenv("XDG_DATA_HOME");
        if (hadConfigHome)
            qputenv("XDG_CONFIG_HOME", previousConfigHome);
        else
            qunsetenv("XDG_CONFIG_HOME");
    });
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QStandardPaths::setTestModeEnabled(true);
    QVERIFY(qputenv("XDG_DATA_HOME", temporary.filePath(QStringLiteral("data")).toUtf8()));
    QVERIFY(qputenv("XDG_CONFIG_HOME", temporary.filePath(QStringLiteral("config")).toUtf8()));
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorph"));
    QCoreApplication::setApplicationName(QStringLiteral("Stage7PerformancePreset"));

    QSettings initialSettings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    initialSettings.setFallbacksEnabled(false);
    initialSettings.beginGroup(QStringLiteral("presetLibrary"));
    initialSettings.setValue(QStringLiteral("schemaVersion"), 1);
    initialSettings.setValue(QStringLiteral("activeTab"), QStringLiteral("all"));
    initialSettings.setValue(QStringLiteral("modelFilter"), QStringLiteral("all"));
    initialSettings.setValue(QStringLiteral("folderFilter"), QStringLiteral("all"));
    initialSettings.setValue(QStringLiteral("selectedPresetId"), QString());
    initialSettings.endGroup();
    initialSettings.sync();
    QCOMPARE(initialSettings.status(), QSettings::NoError);

    // Deterministic supported-limit fixture: 200 users x 12 versions. Every
    // snapshot contains a nontrivial searchable/persisted prompt. No UUID,
    // current timestamp, network, image decode, or random data enters the test.
    constexpr int userPresetCount = 200;
    constexpr int initialVersionCount = 12;
    const QString fixedTimestamp = QStringLiteral("2026-01-02T03:04:05.000Z");
    const QString padding(512, QLatin1Char('x'));
    QJsonArray presets;
    for (int presetIndex = 0; presetIndex < userPresetCount; ++presetIndex) {
        const QString id = QStringLiteral("stage7-performance-%1").arg(presetIndex, 3, 10, QLatin1Char('0'));
        const QString name = QStringLiteral("Stage 7 performance %1").arg(presetIndex);
        const QString prompt = QStringLiteral("stage7-needle-%1-%2").arg(presetIndex).arg(padding);
        QJsonArray versions;
        for (int version = 1; version <= initialVersionCount; ++version) {
            const QJsonObject values {
                { QStringLiteral("name"), name },
                { QStringLiteral("shortPrompt"), prompt },
                { QStringLiteral("prompt"), prompt },
                { QStringLiteral("modelFamily"), QStringLiteral("lucy") },
                { QStringLiteral("mode"), QStringLiteral("prompt") },
                { QStringLiteral("kind"), QStringLiteral("user") },
                { QStringLiteral("note"), QStringLiteral("stage7 searchable note") },
                { QStringLiteral("visibility"), QStringLiteral("private") },
                { QStringLiteral("enhance"), true },
                { QStringLiteral("published"), false }
            };
            versions.append(QJsonObject {
                { QStringLiteral("version"), version },
                { QStringLiteral("createdAt"), fixedTimestamp },
                { QStringLiteral("values"), values }
            });
        }
        presets.append(QJsonObject {
            { QStringLiteral("id"), id },
            { QStringLiteral("name"), name },
            { QStringLiteral("shortPrompt"), prompt },
            { QStringLiteral("prompt"), prompt },
            { QStringLiteral("modelFamily"), QStringLiteral("lucy") },
            { QStringLiteral("mode"), QStringLiteral("prompt") },
            { QStringLiteral("kind"), QStringLiteral("user") },
            { QStringLiteral("note"), QStringLiteral("stage7 searchable note") },
            { QStringLiteral("visibility"), QStringLiteral("private") },
            { QStringLiteral("createdAt"), fixedTimestamp },
            { QStringLiteral("updatedAt"), fixedTimestamp },
            { QStringLiteral("enhance"), true },
            { QStringLiteral("published"), false },
            { QStringLiteral("currentVersion"), initialVersionCount },
            { QStringLiteral("versions"), versions }
        });
    }
    const QJsonObject root {
        { QStringLiteral("schema"), QStringLiteral("omegamorph.preset-library") },
        { QStringLiteral("schemaVersion"), 1 },
        { QStringLiteral("updatedAt"), fixedTimestamp },
        { QStringLiteral("folders"), QJsonArray() },
        { QStringLiteral("presets"), presets }
    };
    const QByteArray fixture = QJsonDocument(root).toJson(QJsonDocument::Compact);
    QString base = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    if (base.isEmpty()) {
        base = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
               + QStringLiteral("/OmegaMorph");
    }
    QVERIFY(!base.isEmpty());
    const QString storePath = base + QStringLiteral("/presets/library.json");
    QVERIFY(QDir().mkpath(QFileInfo(storePath).absolutePath()));
    QFile store(storePath);
    QVERIFY(store.open(QIODevice::WriteOnly | QIODevice::Truncate));
    QCOMPARE(store.write(fixture), static_cast<qint64>(fixture.size()));
    store.close();
    qInfo("PERF preset_fixture bytes=%lld users=200 versions_per_user=12",
          static_cast<long long>(fixture.size()));

    constexpr qint64 loadCeilingMs = 8000;
    constexpr qint64 filterCeilingMs = 5000;
    constexpr qint64 persistCeilingMs = 5000;
    constexpr qint64 rssCeilingKiB = 192 * 1024;
    const qint64 rssBefore = PerformanceRegression::processRssKiB();
    QElapsedTimer loadTimer;
    loadTimer.start();
    auto model = std::make_unique<PresetModel>();
    const qint64 loadMs = loadTimer.elapsed();
    const qint64 rssAfterLoad = PerformanceRegression::processRssKiB();
    const qint64 loadRssDelta = PerformanceRegression::rssGrowthKiB(rssBefore, rssAfterLoad);
    qInfo("PERF preset_cold_load elapsed_ms=%lld ceiling_ms=%lld rss_delta_kib=%lld rss_ceiling_kib=%lld",
          static_cast<long long>(loadMs), static_cast<long long>(loadCeilingMs),
          static_cast<long long>(loadRssDelta), static_cast<long long>(rssCeilingKiB));
    QVERIFY(model->loaded());
    QVERIFY2(model->lastError().isEmpty(), qPrintable(model->lastError()));
    QCOMPARE(model->builtInCount(), 51);
    QCOMPARE(model->userCount(), userPresetCount);
    QCOMPARE(model->totalCount(), 51 + userPresetCount);
    QCOMPARE(model->rowCount(), 51 + userPresetCount);
    QCOMPARE(model->versionsForPreset(QStringLiteral("stage7-performance-199")).size(),
             initialVersionCount);
    QVERIFY2(loadMs <= loadCeilingMs,
             qPrintable(QStringLiteral("maximum preset fixture loaded in %1 ms (ceiling %2 ms)")
                            .arg(loadMs).arg(loadCeilingMs)));
#ifdef Q_OS_LINUX
    QVERIFY2(loadRssDelta >= 0 && loadRssDelta <= rssCeilingKiB,
             qPrintable(QStringLiteral("preset load retained %1 KiB RSS (ceiling %2 KiB)")
                            .arg(loadRssDelta).arg(rssCeilingKiB)));
#endif

    constexpr int filterRounds = 24;
    QElapsedTimer filterTimer;
    filterTimer.start();
    for (int round = 0; round < filterRounds; ++round) {
        model->setSearchText(QStringLiteral("stage7-needle-"));
        QCOMPARE(model->rowCount(), userPresetCount);
        model->setSearchText(QStringLiteral("stage7-no-such-preset"));
        QCOMPARE(model->rowCount(), 0);
        model->setSearchText(QString());
        QCOMPARE(model->rowCount(), 51 + userPresetCount);
    }
    const qint64 filterMs = filterTimer.elapsed();
    qInfo("PERF preset_filters elapsed_ms=%lld ceiling_ms=%lld rounds=%d",
          static_cast<long long>(filterMs), static_cast<long long>(filterCeilingMs), filterRounds);
    QVERIFY2(filterMs <= filterCeilingMs,
             qPrintable(QStringLiteral("72 full-library search transitions took %1 ms (ceiling %2 ms)")
                            .arg(filterMs).arg(filterCeilingMs)));

    const QString editedId = QStringLiteral("stage7-performance-199");
    const QString editedPrompt = QStringLiteral("stage7-edited-prompt-") + padding;
    QElapsedTimer persistTimer;
    persistTimer.start();
    const bool persisted = model->updatePreset(editedId, {
        { QStringLiteral("prompt"), editedPrompt }
    });
    const qint64 persistMs = persistTimer.elapsed();
    const qint64 rssAfterPersist = PerformanceRegression::processRssKiB();
    const qint64 persistRssDelta = PerformanceRegression::rssGrowthKiB(rssBefore, rssAfterPersist);
    qInfo("PERF preset_atomic_update elapsed_ms=%lld ceiling_ms=%lld cumulative_rss_delta_kib=%lld rss_ceiling_kib=%lld",
          static_cast<long long>(persistMs), static_cast<long long>(persistCeilingMs),
          static_cast<long long>(persistRssDelta), static_cast<long long>(rssCeilingKiB));
    QVERIFY2(persisted, qPrintable(model->lastError()));
    QVERIFY2(persistMs <= persistCeilingMs,
             qPrintable(QStringLiteral("full-library update and atomic persist took %1 ms (ceiling %2 ms)")
                            .arg(persistMs).arg(persistCeilingMs)));
#ifdef Q_OS_LINUX
    QVERIFY2(persistRssDelta >= 0 && persistRssDelta <= rssCeilingKiB,
             qPrintable(QStringLiteral("preset load/update retained %1 KiB RSS (ceiling %2 KiB)")
                            .arg(persistRssDelta).arg(rssCeilingKiB)));
#endif

    PresetModel reloaded;
    QVERIFY(reloaded.loaded());
    QVERIFY2(reloaded.lastError().isEmpty(), qPrintable(reloaded.lastError()));
    QCOMPARE(reloaded.userCount(), userPresetCount);
    QCOMPARE(reloaded.presetById(editedId).value(QStringLiteral("prompt")).toString(), editedPrompt);
    QCOMPARE(reloaded.versionsForPreset(editedId).size(), initialVersionCount + 1);
}

void PerformanceRegressionTest::startupVerificationHasQuantitativeCeilings()
{
    QString applicationPath = QCoreApplication::applicationDirPath() + QStringLiteral("/OmegaMorph");
#ifdef Q_OS_WIN
    applicationPath += QStringLiteral(".exe");
#endif
    QVERIFY2(QFileInfo(applicationPath).isExecutable(),
             qPrintable(QStringLiteral("native application is missing beside the test: %1").arg(applicationPath)));
    QTemporaryDir temporary;
    QVERIFY(temporary.isValid());
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    environment.insert(QStringLiteral("QT_QPA_PLATFORM"), QStringLiteral("offscreen"));
    environment.insert(QStringLiteral("QT_QUICK_CONTROLS_STYLE"), QStringLiteral("Basic"));
    environment.insert(QStringLiteral("QT_QUICK_BACKEND"), QStringLiteral("software"));
    environment.insert(QStringLiteral("QSG_RENDER_LOOP"), QStringLiteral("basic"));
    environment.insert(QStringLiteral("QML_DISABLE_DISK_CACHE"), QStringLiteral("1"));
    for (const auto &entry : {
             std::pair<const char *, const char *>{"XDG_DATA_HOME", "data"},
             {"XDG_CONFIG_HOME", "config"},
             {"XDG_CACHE_HOME", "cache"}}) {
        const QString path = temporary.filePath(QString::fromLatin1(entry.second));
        QVERIFY(QDir().mkpath(path));
        environment.insert(QString::fromLatin1(entry.first), path);
    }

    // This is the real application entry point and its existing 30-state QML
    // verification. The wall clock covers process startup through the explicit
    // [qml-verify] PASS fence, not a timer assumed to represent startup.
    // The child has its own 120 s failsafe. Sixty seconds leaves room for the
    // rest of this suite inside CTest's 120 s timeout without treating a loaded
    // one-CPU cold start as a regression.
    constexpr qint64 startupCeilingMs = 60000;
    constexpr qint64 startupRssCeilingKiB = PerformanceRegression::sanitizerRssCeilingKiB(768 * 1024, 1536 * 1024);
    QProcess process;
    process.setProgram(applicationPath);
    process.setArguments({QStringLiteral("--verify-qml")});
    process.setProcessEnvironment(environment);
    QElapsedTimer timer;
    timer.start();
    process.start();
    if (!process.waitForStarted(kWaitMs)) {
        const QByteArray output = process.readAllStandardError() + process.readAllStandardOutput();
        QFAIL(qPrintable(QStringLiteral("application did not start: %1")
                             .arg(QString::fromUtf8(output))));
    }
    qint64 peakRssKiB = -1;
    while (process.state() != QProcess::NotRunning) {
        if (!process.waitForFinished(20)) {
#ifdef Q_OS_LINUX
            peakRssKiB = std::max(peakRssKiB,
                                  PerformanceRegression::processRssKiB(process.processId()));
#endif
            if (timer.elapsed() > startupCeilingMs) {
                process.kill();
                process.waitForFinished(kWaitMs);
                const QByteArray output = process.readAllStandardError()
                                          + process.readAllStandardOutput();
                QFAIL(qPrintable(QStringLiteral("startup/QML verification exceeded %1 ms: %2")
                                     .arg(startupCeilingMs)
                                     .arg(QString::fromUtf8(output))));
            }
        }
    }
    const qint64 elapsedMs = timer.elapsed();
    const QByteArray output = process.readAllStandardError() + process.readAllStandardOutput();
    qInfo("PERF native_startup_qml30 elapsed_ms=%lld ceiling_ms=%lld sampled_peak_rss_kib=%lld rss_ceiling_kib=%lld",
          static_cast<long long>(elapsedMs), static_cast<long long>(startupCeilingMs),
          static_cast<long long>(peakRssKiB), static_cast<long long>(startupRssCeilingKiB));
    QVERIFY2(process.exitStatus() == QProcess::NormalExit, output.constData());
    QVERIFY2(process.exitCode() == 0, output.constData());
    QVERIFY2(output.contains("[qml-verify] PASS"), output.constData());
    QVERIFY2(elapsedMs <= startupCeilingMs,
             qPrintable(QStringLiteral("native startup plus 30-state verification took %1 ms (ceiling %2 ms)")
                            .arg(elapsedMs).arg(startupCeilingMs)));
#ifdef Q_OS_LINUX
    QVERIFY2(peakRssKiB > 0, "unable to sample native application RSS");
    QVERIFY2(peakRssKiB <= startupRssCeilingKiB,
             qPrintable(QStringLiteral("native startup sampled peak RSS was %1 KiB (ceiling %2 KiB)")
                            .arg(peakRssKiB).arg(startupRssCeilingKiB)));
#endif
}

#endif // OMEGAMORPH_LIVEKIT_TRANSPORT_TEST_ONLY

int main(int argc, char **argv)
{
    qputenv("QT_QPA_PLATFORM", QByteArrayLiteral("offscreen"));
    QGuiApplication app(argc, argv);
    PerformanceRegressionTest test;
    return QTest::qExec(&test, argc, argv);
}

#include "performance_regression.moc"
