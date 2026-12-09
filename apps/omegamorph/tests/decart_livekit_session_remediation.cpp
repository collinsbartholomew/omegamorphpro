#include "services/DecartLiveKitSession.h"
#ifdef OMEGAMORPH_WITH_DECART
#include "services/DecartCppDriver.h"
#include <livekit/livekit.h>
#endif

#include <QtTest/QtTest>

#include <QAbstractVideoBuffer>
#include <QColor>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QImage>
#include <QPointer>
#include <QSemaphore>
#include <QSignalSpy>
#include <QThread>
#include <QUrl>
#include <QVideoFrameFormat>

#include <atomic>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <vector>

namespace {

constexpr int kWaitMs = 5000;

QImage solidImage(const QColor &color)
{
    QImage image(8, 8, QImage::Format_RGBA8888);
    image.fill(color);
    return image;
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

class FakeDecartDriver final : public DecartDriver
{
public:
    void connect(const DecartConnectConfig &config, const DecartDriverCallbacks &callbacks) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_configs.append(config);
            m_callbacks = callbacks;
            m_disconnected = false;
        }
        if (m_blockConnect.exchange(false)) {
            connectEntered.release();
            releaseConnect.tryAcquire(1, kWaitMs);
            connectFinished.release();
        }
        if (callbacks.onState)
            callbacks.onState(QStringLiteral("connected"));
    }

    void disconnect() override
    {
        std::lock_guard lock(m_mutex);
        m_disconnected = true;
        ++m_disconnectCount;
    }

    void setPrompt(const QString &, bool) override
    {
        QString failure;
        {
            std::lock_guard lock(m_mutex);
            if (!m_failNextPrompt)
                return;
            m_failNextPrompt = false;
            failure = m_promptFailure;
        }
        throw std::runtime_error(failure.toStdString());
    }
    void setImage(const QString &, const QString &, bool) override
    {
        std::lock_guard lock(m_mutex);
        ++m_imageCallCount;
    }
    void clearImage() override {}

    void captureFrame(const QImage &image) override
    {
        if (m_blockCapture.exchange(false)) {
            captureEntered.release();
            releaseCapture.tryAcquire(1, kWaitMs);
            captureFinished.release();
        }
        DecartDriverCallbacks callbacks;
        {
            std::lock_guard lock(m_mutex);
            m_frames.append(image);
            callbacks = m_callbacks;
        }
        if (callbacks.onFrame)
            callbacks.onFrame(image);
    }

    int connectionCount() const
    {
        std::lock_guard lock(m_mutex);
        return static_cast<int>(m_configs.size());
    }

    DecartConnectConfig config() const
    {
        std::lock_guard lock(m_mutex);
        return m_configs.constLast();
    }

    DecartDriverCallbacks callbacks() const
    {
        std::lock_guard lock(m_mutex);
        return m_callbacks;
    }

    int frameCount() const
    {
        std::lock_guard lock(m_mutex);
        return static_cast<int>(m_frames.size());
    }

    QImage firstFrame() const
    {
        std::lock_guard lock(m_mutex);
        return m_frames.value(0);
    }

    bool disconnected() const
    {
        std::lock_guard lock(m_mutex);
        return m_disconnected;
    }

    int disconnectCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_disconnectCount;
    }

    int imageCallCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_imageCallCount;
    }

    void blockNextConnect() { m_blockConnect.store(true); }
    void blockNextCapture() { m_blockCapture.store(true); }
    void failNextPrompt(const QString &message)
    {
        std::lock_guard lock(m_mutex);
        m_failNextPrompt = true;
        m_promptFailure = message;
    }

    QSemaphore connectEntered;
    QSemaphore releaseConnect;
    QSemaphore connectFinished;
    QSemaphore captureEntered;
    QSemaphore releaseCapture;
    QSemaphore captureFinished;

private:
    DecartDriverCallbacks m_callbacks;
    mutable std::mutex m_mutex;
    QList<DecartConnectConfig> m_configs;
    QList<QImage> m_frames;
    bool m_disconnected = false;
    int m_disconnectCount = 0;
    int m_imageCallCount = 0;
    bool m_failNextPrompt = false;
    QString m_promptFailure;
    std::atomic<bool> m_blockConnect{false};
    std::atomic<bool> m_blockCapture{false};
};

class DecartLiveKitSessionRemediationTest : public QObject
{
    Q_OBJECT

private slots:
    void videoFrameConversionRunsOnCaptureThread()
    {
        DecartLiveKitSession session;
        auto driver = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([driver] { return driver; });
        session.connectToProxy(QStringLiteral("ws://127.0.0.1/realtime"),
                               QStringLiteral("credential"), QStringLiteral("lucy-2.6"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), 5000);

        const QVideoFrameFormat format(QSize(4, 4), QVideoFrameFormat::Format_RGBA8888);
        auto buffer = std::make_unique<TrackingVideoBuffer>(format);
        auto *tracking = buffer.get();
        session.pushFrame(QVideoFrame(std::move(buffer)));

        QTRY_VERIFY_WITH_TIMEOUT(driver->frameCount() > 0, 5000);
        QVERIFY(tracking->mapCount() > 0);
        QVERIFY(tracking->mapThread() != nullptr);
        QVERIFY(tracking->mapThread() != QThread::currentThread());
        QCOMPARE(driver->firstFrame().size(), QSize(4, 4));
        QCOMPARE(driver->firstFrame().pixelColor(0, 0), QColor(12, 34, 56, 255));

        session.stop();
        QTRY_VERIFY_WITH_TIMEOUT(driver->disconnected(), 5000);
    }

    void sameIntentRotationUsesFreshControlCredentials()
    {
        DecartLiveKitSession session;
        auto first = std::make_shared<FakeDecartDriver>();
        auto second = std::make_shared<FakeDecartDriver>();
        int factoryCalls = 0;
        session.setDriverFactory([&first, &second, &factoryCalls]() -> std::shared_ptr<DecartDriver> {
            return factoryCalls++ == 0 ? first : second;
        });
        QSignalSpy errors(&session, &DecartLiveKitSession::errorOccurred);
        QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
        QSignalSpy sessionChanges(&session, &DecartLiveKitSession::sessionIdChanged);
        QSignalSpy generationStarts(&session, &DecartLiveKitSession::generationStarted);
        QSignalSpy generationTicks(&session, &DecartLiveKitSession::generationTick);
        QSignalSpy generationEnds(&session, &DecartLiveKitSession::generationEnded);
        QSignalSpy queueChanges(&session, &DecartLiveKitSession::queuePositionChanged);

        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("rest-control-one"), QStringLiteral("lucy-2.6"),
                               QStringLiteral("standard"), QStringLiteral("same-intent"));
        QTRY_COMPARE_WITH_TIMEOUT(first->connectionCount(), 1, kWaitMs);
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
        QCOMPARE(first->config().credential, QStringLiteral("rest-control-one"));
        const DecartDriverCallbacks stale = first->callbacks();

        int providerCalls = 0;
        session.setTokenProvider([&providerCalls] {
            ++providerCalls;
            return QStringLiteral("rest-control-two");
        });
        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("user-jwt-must-not-be-reused"),
                               QStringLiteral("lucy-2.6"), QStringLiteral("standard"),
                               QStringLiteral("same-intent"));
        QTRY_COMPARE_WITH_TIMEOUT(second->connectionCount(), 1, kWaitMs);
        QTRY_COMPARE_WITH_TIMEOUT(first->disconnectCount(), 1, kWaitMs);
        QTRY_COMPARE_WITH_TIMEOUT(session.connectionState(), QStringLiteral("connected"), kWaitMs);

        QCOMPARE(providerCalls, 1);
        QCOMPARE(second->config().credential, QStringLiteral("rest-control-two"));
        QCOMPARE(second->config().intentId, QStringLiteral("same-intent"));
        QVERIFY(second->config().credential != QStringLiteral("user-jwt-must-not-be-reused"));
        const DecartDriverCallbacks current = second->callbacks();
        current.onSessionId(QStringLiteral("current-room-session"));
        QTRY_COMPARE_WITH_TIMEOUT(session.sessionId(), QStringLiteral("current-room-session"), kWaitMs);
        QCOMPARE(sessionChanges.count(), 1);

        stale.onFrame(solidImage(QColor(200, 10, 20)));
        stale.onError(QStringLiteral("stale failure"), QStringLiteral("stale_error"));
        stale.onState(QStringLiteral("generating"));
        stale.onSessionId(QStringLiteral("stale-room-session"));
        stale.onQueuePosition(3, 7);
        stale.onGenerationStarted();
        stale.onGenerationTick(99.0);
        stale.onGenerationEnded(99.0, QStringLiteral("stale"));
        QTest::qWait(50);
        QCOMPARE(errors.count(), 0);
        QCOMPARE(frames.count(), 0);
        QCOMPARE(sessionChanges.count(), 1);
        QCOMPARE(generationStarts.count(), 0);
        QCOMPARE(generationTicks.count(), 0);
        QCOMPARE(generationEnds.count(), 0);
        QCOMPARE(queueChanges.count(), 0);
        QCOMPARE(session.sessionId(), QStringLiteral("current-room-session"));
        QCOMPARE(session.generationSeconds(), 0.0);
        QVERIFY(!session.isGenerating());
        QCOMPARE(session.connectionState(), QStringLiteral("connected"));

        session.stop();
        QTRY_COMPARE_WITH_TIMEOUT(second->disconnectCount(), 1, kWaitMs);
    }

    void connectionStateDoesNotFabricateIceTelemetry()
    {
        DecartLiveKitSession session;
        auto driver = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([driver] { return driver; });
        QSignalSpy stateChanges(&session, &DecartLiveKitSession::connectionStateChanged);
        QSignalSpy iceChanges(&session, &DecartLiveKitSession::iceStateChanged);
        QCOMPARE(session.connectionState(), QStringLiteral("disconnected"));
        QCOMPARE(session.iceState(), QStringLiteral("unavailable"));

        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
        QTRY_COMPARE_WITH_TIMEOUT(session.connectionState(), QStringLiteral("connected"), kWaitMs);
        QCOMPARE(session.iceState(), QStringLiteral("unavailable"));
        driver->callbacks().onState(QStringLiteral("reconnecting"));
        QTRY_COMPARE_WITH_TIMEOUT(session.connectionState(), QStringLiteral("reconnecting"), kWaitMs);
        QCOMPARE(session.iceState(), QStringLiteral("unavailable"));
        session.stop();
        QCOMPARE(session.connectionState(), QStringLiteral("disconnected"));
        QCOMPARE(session.iceState(), QStringLiteral("unavailable"));
        QVERIFY(stateChanges.count() >= 3);
        QCOMPARE(iceChanges.count(), 0);
        QTRY_VERIFY_WITH_TIMEOUT(driver->disconnected(), kWaitMs);
    }

    void referenceImageLimitAcceptsExactlySixMiB()
    {
        DecartLiveKitSession session;
        auto driver = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([driver] { return driver; });
        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
        QSignalSpy errors(&session, &DecartLiveKitSession::errorOccurred);
        QSignalSpy imageAcks(&session, &DecartLiveKitSession::setImageAck);

        const QString atLimit(6 * 1024 * 1024, QLatin1Char('A'));
        session.sendSetImage(atLimit, QStringLiteral("at-limit"), false);
        QTRY_COMPARE_WITH_TIMEOUT(driver->imageCallCount(), 1, kWaitMs);
        QTRY_COMPARE_WITH_TIMEOUT(imageAcks.count(), 1, kWaitMs);
        QVERIFY(imageAcks.constFirst().constFirst().toBool());
        QVERIFY(imageAcks.constFirst().at(1).toString().isEmpty());
        QCOMPARE(errors.count(), 0);
        QVERIFY(session.isConnected());

        const QString overLimit = atLimit + QLatin1Char('A');
        session.sendSetImage(overLimit, QStringLiteral("over-limit"), false);
        QCOMPARE(errors.count(), 1);
        QCOMPARE(errors.constFirst().at(1).toString(), QStringLiteral("outbound_backpressure"));
        QCOMPARE(session.lastError(), QStringLiteral("Reference image too large — not sent"));
        QCOMPARE(driver->imageCallCount(), 1);
        QCOMPARE(imageAcks.count(), 1);
        QVERIFY(!session.isConnected());
        session.stop();
        QTRY_VERIFY_WITH_TIMEOUT(driver->disconnected(), kWaitMs);
    }

    void retainedCallbacksAreSafeAfterExternalDestruction()
    {
        auto driver = std::make_shared<FakeDecartDriver>();
        DecartDriverCallbacks retained;
        QObject observer;
        int callbackNotifications = 0;
        int notificationsBeforeDestruction = 0;
        QPointer<DecartLiveKitSession> guarded;
        {
            auto session = std::make_unique<DecartLiveKitSession>();
            guarded = session.get();
            session->setDriverFactory([driver] { return driver; });
            session->connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                                    QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"),
                                    QStringLiteral("standard"), QStringLiteral("destroyed-intent"));
            QTRY_VERIFY_WITH_TIMEOUT(session->isConnected(), kWaitMs);
            retained = driver->callbacks();
            const auto countNotification = [&callbackNotifications] { ++callbackNotifications; };
            connect(session.get(), &DecartLiveKitSession::frameReady, &observer, countNotification);
            connect(session.get(), &DecartLiveKitSession::errorOccurred, &observer, countNotification);
            connect(session.get(), &DecartLiveKitSession::sessionIdChanged, &observer, countNotification);
            connect(session.get(), &DecartLiveKitSession::queuePositionChanged, &observer, countNotification);
            connect(session.get(), &DecartLiveKitSession::generationStarted, &observer, countNotification);
            connect(session.get(), &DecartLiveKitSession::generationTick, &observer, countNotification);
            connect(session.get(), &DecartLiveKitSession::generationEnded, &observer, countNotification);
            connect(session.get(), &DecartLiveKitSession::connectionStateChanged, &observer,
                    countNotification);
            QCoreApplication::processEvents(QEventLoop::AllEvents);
            notificationsBeforeDestruction = callbackNotifications;
        }
        QVERIFY(guarded.isNull());
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, kWaitMs);

        retained.onFrame(solidImage(QColor(10, 20, 30)));
        retained.onState(QStringLiteral("connected"));
        retained.onError(QStringLiteral("late failure"), QStringLiteral("late_error"));
        retained.onSessionId(QStringLiteral("late-session"));
        retained.onQueuePosition(1, 2);
        retained.onGenerationStarted();
        retained.onGenerationTick(1.0);
        retained.onGenerationEnded(1.0, QStringLiteral("late"));
        QCoreApplication::processEvents(QEventLoop::AllEvents);
        QTest::qWait(20);
        QCoreApplication::processEvents(QEventLoop::AllEvents);
        QCOMPARE(callbackNotifications, notificationsBeforeDestruction);
        QVERIFY(driver->disconnected());
    }

    void reentrantRemoteFanoutPreservesMainAndAuxiliaryOrder()
    {
        DecartLiveKitSession session;
        auto driver = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([driver] { return driver; });
        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
        const DecartDriverCallbacks callbacks = driver->callbacks();
        QVideoSink auxiliary;
        session.addAuxSink(&auxiliary);
        QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
        QList<QColor> mainColors;
        QList<QColor> auxiliaryColors;
        QStringList deliveryOrder;
        const QColor firstColor(12, 34, 56);
        const QColor secondColor(98, 76, 54);
        bool injected = false;

        connect(session.videoSink(), &QVideoSink::videoFrameChanged, &session, [&] {
            const QColor delivered = session.videoSink()->videoFrame().toImage().pixelColor(0, 0);
            mainColors.append(delivered);
            deliveryOrder.append(QStringLiteral("main:%1").arg(delivered.red()));
            if (injected)
                return;
            injected = true;
            callbacks.onFrame(solidImage(secondColor));
            // Rebind while fanout is active and allow any incorrectly queued
            // nested flush to run. Sink locks must not be held by the caller.
            session.removeAuxSink(&auxiliary);
            session.addAuxSink(&auxiliary);
            QCoreApplication::processEvents(QEventLoop::AllEvents);
        });
        connect(&auxiliary, &QVideoSink::videoFrameChanged, &session, [&] {
            const QColor delivered = auxiliary.videoFrame().toImage().pixelColor(0, 0);
            auxiliaryColors.append(delivered);
            deliveryOrder.append(QStringLiteral("aux:%1").arg(delivered.red()));
        });
        connect(&session, &DecartLiveKitSession::frameReady, &session,
                [&deliveryOrder](const QImage &image) {
            deliveryOrder.append(QStringLiteral("ready:%1").arg(image.pixelColor(0, 0).red()));
        });

        callbacks.onFrame(solidImage(firstColor));
        QTRY_COMPARE_WITH_TIMEOUT(auxiliaryColors.size(), 2, kWaitMs);
        QTRY_COMPARE_WITH_TIMEOUT(frames.count(), 2, kWaitMs);
        QCOMPARE(mainColors.size(), 2);
        QCOMPARE(mainColors, QList<QColor>({firstColor, secondColor}));
        QCOMPARE(auxiliaryColors, QList<QColor>({firstColor, secondColor}));
        QCOMPARE(deliveryOrder, QStringList({QStringLiteral("main:12"), QStringLiteral("aux:12"),
                                             QStringLiteral("ready:12"), QStringLiteral("main:98"),
                                             QStringLiteral("aux:98"), QStringLiteral("ready:98")}));
        QCOMPARE(qvariant_cast<QImage>(frames.at(0).constFirst()).pixelColor(0, 0), firstColor);
        QCOMPARE(qvariant_cast<QImage>(frames.at(1).constFirst()).pixelColor(0, 0), secondColor);

        session.stop();
        QTRY_VERIFY_WITH_TIMEOUT(driver->disconnected(), kWaitMs);
    }

    void invalidAndDuplicateRemoteFramesAreInert()
    {
        DecartLiveKitSession session;
        auto driver = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([driver] { return driver; });
        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
        const DecartDriverCallbacks callbacks = driver->callbacks();
        QVideoSink auxiliary;
        session.addAuxSink(&auxiliary);
        session.addAuxSink(&auxiliary); // duplicate registration must not duplicate delivery
        QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
        QSignalSpy mainChanges(session.videoSink(), &QVideoSink::videoFrameChanged);
        QSignalSpy auxiliaryChanges(&auxiliary, &QVideoSink::videoFrameChanged);

        callbacks.onFrame(QImage());
        QTest::qWait(30);
        QCOMPARE(frames.count(), 0);
        QVERIFY(!session.videoSink()->videoFrame().isValid());
        QVERIFY(!auxiliary.videoFrame().isValid());

        const QColor firstColor(15, 35, 55);
        const QColor secondColor(75, 95, 115);
        const QImage first = solidImage(firstColor);
        const QImage firstDuplicate = first.copy();
        QVERIFY(firstDuplicate.constBits() != first.constBits());
        callbacks.onFrame(first);
        callbacks.onFrame(firstDuplicate);
        QTRY_COMPARE_WITH_TIMEOUT(frames.count(), 1, kWaitMs);
        QTRY_COMPARE_WITH_TIMEOUT(mainChanges.count(), 1, kWaitMs);
        QTRY_COMPARE_WITH_TIMEOUT(auxiliaryChanges.count(), 1, kWaitMs);
        QCOMPARE(session.videoSink()->videoFrame().toImage().pixelColor(0, 0), firstColor);
        QCOMPARE(auxiliary.videoFrame().toImage().pixelColor(0, 0), firstColor);

        // An older duplicate racing a newer pending frame must not replace it.
        const QImage second = solidImage(secondColor);
        callbacks.onFrame(second);
        callbacks.onFrame(firstDuplicate);
        QTRY_COMPARE_WITH_TIMEOUT(frames.count(), 2, kWaitMs);
        QCOMPARE(qvariant_cast<QImage>(frames.constLast().constFirst()).pixelColor(0, 0), secondColor);
        QCOMPARE(session.videoSink()->videoFrame().toImage().pixelColor(0, 0), secondColor);
        QCOMPARE(auxiliary.videoFrame().toImage().pixelColor(0, 0), secondColor);

        callbacks.onFrame(second.copy());
        callbacks.onFrame(QImage());
        QTest::qWait(75);
        QCOMPARE(frames.count(), 2);
        QCOMPARE(mainChanges.count(), 2);
        QCOMPARE(auxiliaryChanges.count(), 2);
        QVERIFY(session.videoSink()->videoFrame().isValid());
        QVERIFY(auxiliary.videoFrame().isValid());

        const QColor thirdColor(125, 145, 165);
        callbacks.onFrame(solidImage(thirdColor));
        QTRY_COMPARE_WITH_TIMEOUT(frames.count(), 3, kWaitMs);
        QCOMPARE(mainChanges.count(), 3);
        QCOMPARE(auxiliaryChanges.count(), 3);
        QCOMPARE(session.videoSink()->videoFrame().toImage().pixelColor(0, 0), thirdColor);
        QCOMPARE(auxiliary.videoFrame().toImage().pixelColor(0, 0), thirdColor);

        session.stop();
        QTRY_VERIFY_WITH_TIMEOUT(driver->disconnected(), kWaitMs);
    }

    void deletedMainSinkDoesNotBlockAuxiliaryDelivery()
    {
        DecartLiveKitSession session;
        auto driver = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([driver] { return driver; });
        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
        QVideoSink auxiliary;
        session.addAuxSink(&auxiliary);
        QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
        QPointer<QVideoSink> mainSink(session.videoSink());
        delete mainSink;
        QVERIFY(mainSink.isNull());

        const QColor color(20, 40, 60);
        driver->callbacks().onFrame(solidImage(color));
        QTRY_COMPARE_WITH_TIMEOUT(frames.count(), 1, kWaitMs);
        QCOMPARE(auxiliary.videoFrame().toImage().pixelColor(0, 0), color);

        session.stop();
        QTRY_VERIFY_WITH_TIMEOUT(driver->disconnected(), kWaitMs);
    }

    void deletionFromLifecycleObserversIsSafe()
    {
        QObject observer;
        {
            auto driver = std::make_shared<FakeDecartDriver>();
            auto session = std::make_unique<DecartLiveKitSession>();
            QPointer<DecartLiveKitSession> guarded(session.get());
            session->setDriverFactory([driver] { return driver; });
            bool deleted = false;
            connect(session.get(), &DecartLiveKitSession::runningChanged, &observer, [&] {
                if (!deleted && session && session->isRunning()) {
                    deleted = true;
                    session.reset(); // delete from the first running observer
                }
            });
            session->connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                                    QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
            QTRY_VERIFY_WITH_TIMEOUT(deleted, kWaitMs);
            QVERIFY(guarded.isNull());
            QCOMPARE(driver->connectionCount(), 0);
        }

        DecartDriverCallbacks connectedCallbacks;
        {
            auto driver = std::make_shared<FakeDecartDriver>();
            auto session = std::make_unique<DecartLiveKitSession>();
            QPointer<DecartLiveKitSession> guarded(session.get());
            session->setDriverFactory([driver] { return driver; });
            bool deleted = false;
            connect(session.get(), &DecartLiveKitSession::connectedChanged, &observer, [&] {
                if (!deleted && session && session->isConnected()) {
                    connectedCallbacks = driver->callbacks();
                    deleted = true;
                    session.reset(); // later running/state emissions must be skipped
                }
            });
            session->connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                                    QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
            QTRY_VERIFY_WITH_TIMEOUT(deleted, kWaitMs);
            QVERIFY(guarded.isNull());
            QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, kWaitMs);
            connectedCallbacks.onState(QStringLiteral("generating"));
            connectedCallbacks.onError(QStringLiteral("late"), QStringLiteral("late_error"));
            QCoreApplication::processEvents(QEventLoop::AllEvents);
        }

        {
            auto driver = std::make_shared<FakeDecartDriver>();
            auto session = std::make_unique<DecartLiveKitSession>();
            QPointer<DecartLiveKitSession> guarded(session.get());
            session->setDriverFactory([driver] { return driver; });
            session->connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                                    QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
            QTRY_VERIFY_WITH_TIMEOUT(session && session->isConnected(), kWaitMs);
            const DecartDriverCallbacks callbacks = driver->callbacks();
            bool deleted = false;
            connect(session.get(), &DecartLiveKitSession::errorOccurred, &observer,
                    [&session, &deleted](const QString &, const QString &) {
                if (deleted)
                    return;
                deleted = true;
                session.reset(); // later property/state emissions must be skipped
            });
            callbacks.onError(QStringLiteral("observer deletion"), QStringLiteral("test_error"));
            QTRY_VERIFY_WITH_TIMEOUT(deleted, kWaitMs);
            QVERIFY(guarded.isNull());
            QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, kWaitMs);
            callbacks.onFrame(solidImage(QColor(1, 2, 3)));
            callbacks.onError(QStringLiteral("late"), QStringLiteral("late_error"));
            QCoreApplication::processEvents(QEventLoop::AllEvents);
        }
    }

    void blockedSdkCallsDoNotStallDestruction()
    {
        {
            auto driver = std::make_shared<FakeDecartDriver>();
            driver->blockNextConnect();
            auto session = std::make_unique<DecartLiveKitSession>();
            QPointer<DecartLiveKitSession> guarded(session.get());
            session->setDriverFactory([driver] { return driver; });
            session->connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                                    QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
            QVERIFY(driver->connectEntered.tryAcquire(1, kWaitMs));
            const DecartDriverCallbacks retained = driver->callbacks();
            QElapsedTimer elapsed;
            elapsed.start();
            session.reset();
            QVERIFY2(elapsed.elapsed() < 1000, "blocked connect stalled session destruction");
            QVERIFY(guarded.isNull());
            QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, kWaitMs);
            driver->releaseConnect.release();
            QVERIFY(driver->connectFinished.tryAcquire(1, kWaitMs));
            retained.onState(QStringLiteral("connected"));
            retained.onError(QStringLiteral("late"), QStringLiteral("late_error"));
            QCoreApplication::processEvents(QEventLoop::AllEvents);
        }

        {
            auto driver = std::make_shared<FakeDecartDriver>();
            auto session = std::make_unique<DecartLiveKitSession>();
            QPointer<DecartLiveKitSession> guarded(session.get());
            session->setDriverFactory([driver] { return driver; });
            session->connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                                    QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
            QTRY_VERIFY_WITH_TIMEOUT(session && session->isConnected(), kWaitMs);
            session->pushFrame(QVideoFrame(solidImage(QColor(30, 60, 90))));
            QTRY_VERIFY_WITH_TIMEOUT(driver->frameCount() > 0, kWaitMs);
            driver->blockNextCapture();
            session->pushFrame(QVideoFrame(solidImage(QColor(90, 60, 30))));
            QVERIFY(driver->captureEntered.tryAcquire(1, kWaitMs));
            const DecartDriverCallbacks retained = driver->callbacks();
            QElapsedTimer elapsed;
            elapsed.start();
            session.reset();
            QVERIFY2(elapsed.elapsed() < 1000, "blocked capture stalled session destruction");
            QVERIFY(guarded.isNull());
            QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, kWaitMs);
            driver->releaseCapture.release();
            QVERIFY(driver->captureFinished.tryAcquire(1, kWaitMs));
            retained.onFrame(solidImage(QColor(4, 5, 6)));
            QCoreApplication::processEvents(QEventLoop::AllEvents);
        }
    }

    void emptyCredentialProviderNeverFallsBackToUserJwt()
    {
        DecartLiveKitSession session;
        auto driver = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([driver] { return driver; });
        int providerCalls = 0;
        session.setTokenProvider([&providerCalls] {
            ++providerCalls;
            return QString();
        });
        QSignalSpy errors(&session, &DecartLiveKitSession::errorOccurred);

        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("user-jwt-must-never-reach-decart"),
                               QStringLiteral("lucy-2.6"), QStringLiteral("standard"),
                               QStringLiteral("credential-failure-intent"));

        QCOMPARE(providerCalls, 1);
        QCOMPARE(driver->connectionCount(), 0);
        QCOMPARE(errors.count(), 1);
        QCOMPARE(errors.constFirst().at(1).toString(), QStringLiteral("missing_credentials"));
        QVERIFY(!session.isRunning());
        QVERIFY(!session.isConnected());
    }

    void transportErrorsAndAcknowledgementsRedactCredentials()
    {
        DecartLiveKitSession session;
        auto driver = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([driver] { return driver; });
        const QString credential = QStringLiteral("rest/control ?=&%");
        const QString encoded = QString::fromLatin1(QUrl::toPercentEncoding(credential));
        const QString roomSecret = QStringLiteral("separate-livekit-room-secret");
        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"), credential,
                               QStringLiteral("lucy-2.6"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
        const DecartDriverCallbacks callbacks = driver->callbacks();
        QSignalSpy generationEnds(&session, &DecartLiveKitSession::generationEnded);
        QSignalSpy promptAcks(&session, &DecartLiveKitSession::promptAck);
        QSignalSpy errors(&session, &DecartLiveKitSession::errorOccurred);
        const QString secrets = QStringLiteral(" credential=%1 wss://unit.test/v1/stream?api_key=%2&token=%3")
                                    .arg(credential, encoded, roomSecret);

        callbacks.onGenerationEnded(1.25, QStringLiteral("ended") + secrets);
        QTRY_COMPARE_WITH_TIMEOUT(generationEnds.count(), 1, kWaitMs);
        const QString safeReason = generationEnds.constFirst().at(1).toString();
        QVERIFY(!safeReason.contains(credential));
        QVERIFY(!safeReason.contains(encoded));
        QVERIFY(!safeReason.contains(roomSecret));
        QVERIFY(safeReason.contains(QStringLiteral("api_key=<redacted>")));
        QVERIFY(safeReason.contains(QStringLiteral("token=<redacted>")));

        driver->failNextPrompt(QStringLiteral("rejected") + secrets);
        session.sendPrompt(QStringLiteral("replacement prompt"), false);
        QTRY_COMPARE_WITH_TIMEOUT(promptAcks.count(), 1, kWaitMs);
        QVERIFY(!promptAcks.constFirst().constFirst().toBool());
        const QString safeAck = promptAcks.constFirst().at(1).toString();
        QVERIFY(!safeAck.contains(credential));
        QVERIFY(!safeAck.contains(encoded));
        QVERIFY(!safeAck.contains(roomSecret));

        callbacks.onError(QStringLiteral("terminal") + secrets, QStringLiteral("WEBRTC_SERVER_ERROR"));
        QTRY_COMPARE_WITH_TIMEOUT(errors.count(), 1, kWaitMs);
        const QString safeError = errors.constFirst().constFirst().toString();
        QVERIFY(!safeError.contains(credential));
        QVERIFY(!safeError.contains(encoded));
        QVERIFY(!safeError.contains(roomSecret));
        QVERIFY(!session.lastError().contains(credential));
        QVERIFY(!session.lastError().contains(encoded));
        QVERIFY(!session.lastError().contains(roomSecret));
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, kWaitMs);
    }

    void mediaErrorFatalityAndTerminalCallbackFencingMatchSdk()
    {
        DecartLiveKitSession session;
        auto driver = std::make_shared<FakeDecartDriver>();
        session.setDriverFactory([driver] { return driver; });
        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("rest-control"), QStringLiteral("lucy-2.6"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
        const DecartDriverCallbacks callbacks = driver->callbacks();
        QSignalSpy errors(&session, &DecartLiveKitSession::errorOccurred);
        QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
        QSignalSpy ticks(&session, &DecartLiveKitSession::generationTick);

        callbacks.onError(QStringLiteral("Track subscription failed: temporary"),
                          QStringLiteral("WEBRTC_MEDIA_ERROR"));
        QTRY_COMPARE_WITH_TIMEOUT(errors.count(), 1, kWaitMs);
        QVERIFY(session.isRunning());
        QVERIFY(session.isConnected());
        QCOMPARE(session.connectionState(), QStringLiteral("connected"));
        const int capturesBefore = driver->frameCount();
        session.pushFrame(QVideoFrame(solidImage(QColor(21, 42, 63))));
        QTRY_VERIFY_WITH_TIMEOUT(driver->frameCount() > capturesBefore, kWaitMs);
        QCOMPARE(driver->disconnectCount(), 0);

        // This is the pinned SDK's terminal ordering: Disconnected first, then
        // its matching media error. Everything queued after that error is dead.
        const QColor lateColor(201, 3, 4);
        callbacks.onState(QStringLiteral("disconnected"));
        callbacks.onError(QStringLiteral("LiveKit room disconnected"),
                          QStringLiteral("WEBRTC_MEDIA_ERROR"));
        callbacks.onFrame(solidImage(lateColor));
        callbacks.onState(QStringLiteral("connected"));
        callbacks.onGenerationTick(99.0);
        callbacks.onSessionId(QStringLiteral("late-room-session"));
        QTRY_COMPARE_WITH_TIMEOUT(errors.count(), 2, kWaitMs);
        QTest::qWait(75);
        QVERIFY(!session.isRunning());
        QVERIFY(!session.isConnected());
        QCOMPARE(session.connectionState(), QStringLiteral("disconnected"));
        QCOMPARE(ticks.count(), 0);
        QVERIFY(session.sessionId().isEmpty());
        for (const auto &args : frames)
            QVERIFY(qvariant_cast<QImage>(args.constFirst()).pixelColor(0, 0) != lateColor);
        QVERIFY(!session.videoSink()->videoFrame().isValid()
                || session.videoSink()->videoFrame().toImage().pixelColor(0, 0) != lateColor);
        QTRY_COMPARE_WITH_TIMEOUT(driver->disconnectCount(), 1, kWaitMs);
    }

    void reentrantReconnectDropsTheRestOfOldRemoteFanout()
    {
        DecartLiveKitSession session;
        auto first = std::make_shared<FakeDecartDriver>();
        auto second = std::make_shared<FakeDecartDriver>();
        int factoryCalls = 0;
        session.setDriverFactory([&first, &second, &factoryCalls] {
            return factoryCalls++ == 0 ? first : second;
        });
        session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                               QStringLiteral("rest-control-one"), QStringLiteral("lucy-2.6"));
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
        QVideoSink auxiliary;
        session.addAuxSink(&auxiliary);
        QSignalSpy frames(&session, &DecartLiveKitSession::frameReady);
        const QColor oldColor(201, 3, 4);
        const QColor currentColor(5, 106, 207);
        bool switched = false;
        connect(session.videoSink(), &QVideoSink::videoFrameChanged, &session, [&] {
            if (switched)
                return;
            switched = true;
            session.connectToProxy(QStringLiteral("wss://unit.test/realtime"),
                                   QStringLiteral("rest-control-two"), QStringLiteral("lucy-2.6"),
                                   QStringLiteral("standard"), QStringLiteral("replacement-intent"));
        });

        first->callbacks().onFrame(solidImage(oldColor));
        QTRY_VERIFY_WITH_TIMEOUT(switched && second->connectionCount() == 1, kWaitMs);
        QTRY_VERIFY_WITH_TIMEOUT(session.isConnected(), kWaitMs);
        QTest::qWait(50);
        QCOMPARE(frames.count(), 0);
        QVERIFY(!auxiliary.videoFrame().isValid());

        second->callbacks().onFrame(solidImage(currentColor));
        QTRY_COMPARE_WITH_TIMEOUT(frames.count(), 1, kWaitMs);
        QCOMPARE(qvariant_cast<QImage>(frames.constFirst().constFirst()).pixelColor(0, 0), currentColor);
        QCOMPARE(auxiliary.videoFrame().toImage().pixelColor(0, 0), currentColor);
        session.stop();
        QTRY_COMPARE_WITH_TIMEOUT(second->disconnectCount(), 1, kWaitMs);
    }

    void nativeNormalizationCopiesPaddedRgbaRows()
    {
#ifdef OMEGAMORPH_WITH_DECART
        const std::shared_ptr<DecartDriver> realDriver = makeDecartCppDriver();
        QVERIFY(realDriver);
        QVERIFY(dynamic_cast<DecartCppDriver *>(realDriver.get()) != nullptr);
        // Unconnected real-driver calls stay offline and inert; all transport
        // behavior above is injected explicitly through DecartDriver fakes.
        realDriver->captureFrame(solidImage(QColor(12, 34, 56)));
        realDriver->setPrompt(QStringLiteral("offline"), false);
        realDriver->setImage(QStringLiteral("AQID"), QStringLiteral("offline"), false);
        realDriver->clearImage();
        realDriver->disconnect();

        std::vector<uchar> pixels(32, 0);
        QImage input(pixels.data(), 3, 2, 16, QImage::Format_RGBA8888);
        input.setPixelColor(0, 0, QColor(12, 34, 56, 255));
        input.setPixelColor(2, 1, QColor(98, 76, 54, 255));
        const QImage normalized = DecartCppDriver::normalizeFrame(input, 3, 2);
        QCOMPARE(normalized.size(), QSize(3, 2));
        QCOMPARE(normalized.format(), QImage::Format_RGBA8888);
        QVERIFY(normalized.constBits() != input.constBits());
        QCOMPARE(normalized.pixelColor(0, 0), QColor(12, 34, 56, 255));
        QCOMPARE(normalized.pixelColor(2, 1), QColor(98, 76, 54, 255));
        input.setPixelColor(0, 0, QColor(1, 2, 3, 255));
        QCOMPARE(normalized.pixelColor(0, 0), QColor(12, 34, 56, 255));
        QVERIFY(DecartCppDriver::normalizeFrame(QImage(), 3, 2).isNull());
        QVERIFY(DecartCppDriver::normalizeFrame(input, 0, 2).isNull());

        livekit::VideoFrame remote(2, 1, livekit::VideoBufferType::RGBA,
                                   std::vector<std::uint8_t>{12, 34, 56, 255, 98, 76, 54, 255});
        const QImage copied = DecartCppDriver::copyRemoteFrame(remote);
        QCOMPARE(copied.size(), QSize(2, 1));
        QCOMPARE(copied.format(), QImage::Format_RGBA8888);
        QCOMPARE(copied.pixelColor(0, 0), QColor(12, 34, 56, 255));
        QCOMPARE(copied.pixelColor(1, 0), QColor(98, 76, 54, 255));
        QVERIFY(copied.constBits() != remote.data());
        remote.data()[0] = 1;
        QCOMPARE(copied.pixelColor(0, 0), QColor(12, 34, 56, 255));
        bool undersizedRejected = false;
        try {
            const livekit::VideoFrame undersized(2, 2, livekit::VideoBufferType::RGBA,
                                                 std::vector<std::uint8_t>(4, 0));
            Q_UNUSED(undersized);
        } catch (const std::invalid_argument &) {
            undersizedRejected = true;
        }
        QVERIFY(undersizedRejected);
        const livekit::VideoFrame wrongFormat(2, 1, livekit::VideoBufferType::I420,
                                              std::vector<std::uint8_t>(8, 0));
        QVERIFY(DecartCppDriver::copyRemoteFrame(wrongFormat).isNull());
#else
        QSKIP("The real Decart/LiveKit driver is not part of this build");
#endif
    }
};

} // namespace

QTEST_MAIN(DecartLiveKitSessionRemediationTest)
#include "decart_livekit_session_remediation.moc"
