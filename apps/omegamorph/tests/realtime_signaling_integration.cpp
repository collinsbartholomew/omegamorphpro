#include "realtime_signaling_integration.h"

#include "services/RealtimeSignaling.h"

#include <QColor>
#include <QGuiApplication>
#include <QPointer>
#include <QSemaphore>
#include <QSignalSpy>
#include <QTest>
#include <QThread>
#include <QVideoSink>

#include <atomic>
#include <memory>
#include <mutex>
#include <stdexcept>

namespace {
constexpr int kWaitMs = 5000;

QImage solidImage(const QColor &color)
{
    QImage image(32, 24, QImage::Format_RGBA8888);
    image.fill(color);
    return image;
}

class FakeDecartDriver final : public DecartDriver
{
public:
    struct PromptCall {
        QString prompt;
        bool enhance = true;
    };
    struct ImageCall {
        QString image;
        QString prompt;
        bool enhance = true;
    };

    void connect(const DecartConnectConfig &config,
                 const DecartDriverCallbacks &callbacks) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_configs.append(config);
            m_callbacks = callbacks;
        }
        if (m_blockConnect.exchange(false)) {
            connectEntered.release();
            releaseConnect.tryAcquire(1, kWaitMs);
        }
        if (callbacks.onState)
            callbacks.onState(QStringLiteral("connecting"));
        if (callbacks.onState)
            callbacks.onState(QStringLiteral("connected"));
        if (callbacks.onSessionId)
            callbacks.onSessionId(QStringLiteral("session-") + config.intentId);
    }

    void disconnect() override { ++m_disconnectCount; }

    void setPrompt(const QString &prompt, bool enhance) override
    {
        bool fail = false;
        QString failure;
        {
            std::lock_guard lock(m_mutex);
            m_promptCalls.append({prompt, enhance});
            m_promptThread = QThread::currentThread();
            fail = m_failNextPrompt;
            m_failNextPrompt = false;
            failure = m_promptFailure;
        }
        if (m_blockPrompt.exchange(false)) {
            promptEntered.release();
            releasePrompt.tryAcquire(1, kWaitMs);
        }
        if (fail)
            throw std::runtime_error(failure.toStdString());
    }

    void setImage(const QString &base64Image, const QString &prompt, bool enhance) override
    {
        bool fail = false;
        QString failure;
        {
            std::lock_guard lock(m_mutex);
            m_imageCalls.append({base64Image, prompt, enhance});
            fail = m_failNextImage;
            m_failNextImage = false;
            failure = m_imageFailure;
        }
        if (fail)
            throw std::runtime_error(failure.toStdString());
    }

    void clearImage() override { ++m_clearCount; }

    void captureFrame(const QImage &image) override
    {
        if (m_blockCapture.exchange(false)) {
            captureEntered.release();
            releaseCapture.tryAcquire(1, kWaitMs);
        }
        {
            std::lock_guard lock(m_mutex);
            m_lastCapture = image;
            m_captureThread = QThread::currentThread();
        }
        ++m_captureCount;
    }

    int connectionCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_configs.size();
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

    int promptCallCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_promptCalls.size();
    }

    int imageCallCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_imageCalls.size();
    }

    PromptCall lastPrompt() const
    {
        std::lock_guard lock(m_mutex);
        return m_promptCalls.constLast();
    }

    ImageCall lastImage() const
    {
        std::lock_guard lock(m_mutex);
        return m_imageCalls.constLast();
    }

    QColor lastCaptureColor() const
    {
        std::lock_guard lock(m_mutex);
        return m_lastCapture.isNull() ? QColor() : m_lastCapture.pixelColor(0, 0);
    }

    QThread *promptThread() const
    {
        std::lock_guard lock(m_mutex);
        return m_promptThread;
    }

    QThread *captureThread() const
    {
        std::lock_guard lock(m_mutex);
        return m_captureThread;
    }

    void failNextPrompt(const QString &message)
    {
        std::lock_guard lock(m_mutex);
        m_failNextPrompt = true;
        m_promptFailure = message;
    }

    void failNextImage(const QString &message)
    {
        std::lock_guard lock(m_mutex);
        m_failNextImage = true;
        m_imageFailure = message;
    }

    void blockNextConnect() { m_blockConnect.store(true); }
    void blockNextPrompt() { m_blockPrompt.store(true); }
    void blockNextCapture() { m_blockCapture.store(true); }

    QSemaphore connectEntered;
    QSemaphore releaseConnect;
    QSemaphore promptEntered;
    QSemaphore releasePrompt;
    QSemaphore captureEntered;
    QSemaphore releaseCapture;
    std::atomic<int> m_disconnectCount{0};
    std::atomic<int> m_captureCount{0};
    std::atomic<int> m_clearCount{0};

private:
    mutable std::mutex m_mutex;
    QList<DecartConnectConfig> m_configs;
    DecartDriverCallbacks m_callbacks;
    QList<PromptCall> m_promptCalls;
    QList<ImageCall> m_imageCalls;
    QImage m_lastCapture;
    QThread *m_promptThread = nullptr;
    QThread *m_captureThread = nullptr;
    bool m_failNextPrompt = false;
    bool m_failNextImage = false;
    QString m_promptFailure;
    QString m_imageFailure;
    std::atomic<bool> m_blockConnect{false};
    std::atomic<bool> m_blockPrompt{false};
    std::atomic<bool> m_blockCapture{false};
};

void installFake(RealtimeSignaling &signaling, const std::shared_ptr<FakeDecartDriver> &fake)
{
    signaling.setDriverFactory([fake]() -> std::shared_ptr<DecartDriver> { return fake; });
}

void connectFake(RealtimeSignaling &signaling, const std::shared_ptr<FakeDecartDriver> &fake,
                 const QString &model = QStringLiteral("lucy-2.1"),
                 const QString &intent = QStringLiteral("intent-1"))
{
    signaling.connectToProxy(QStringLiteral("https://unit.test/livekit"),
                             QStringLiteral("one-time-rest-credential"), model,
                             QStringLiteral("hd"), intent, QStringLiteral("device-override"));
    QTRY_VERIFY_WITH_TIMEOUT(fake->connectionCount() == 1, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(signaling.isConnected(), kWaitMs);
}
}

void RealtimeSignalingIntegrationTest::connectForwardsCredentialModelDimensionsAndState()
{
    const QMetaObject &meta = RealtimeSignaling::staticMetaObject;
    QVERIFY(meta.indexOfMethod("sendOffer(QString)") < 0);
    QVERIFY(meta.indexOfMethod("sendIceCandidate(QJsonObject)") < 0);
    QVERIFY(meta.indexOfSignal("answerReceived(QString)") < 0);
    QVERIFY(meta.indexOfSignal("iceCandidateReceived(QJsonObject)") < 0);
    QVERIFY(meta.indexOfSignal("iceRestartRequested(QJsonObject)") < 0);
    QVERIFY(meta.indexOfMethod("sendAnswer(QString)") < 0);
    QVERIFY(meta.indexOfMethod("setRemoteDescription(QString)") < 0);
    QVERIFY(meta.indexOfMethod("handleControlMessage(QJsonObject)") < 0);
    QVERIFY(meta.indexOfMethod("sendPrompt(QString,bool)") >= 0);
    QVERIFY(meta.indexOfMethod("sendSetImage(QString,QString,bool)") >= 0);
    QVERIFY(meta.indexOfMethod("sendClearImage()") >= 0);
    QVERIFY(meta.indexOfMethod("connectToProxy(QString,QString,QString,QString,QString)") >= 0);
    QVERIFY(meta.indexOfMethod("connectToProxy(QString,QString,QString,QString,QString,QString)") >= 0);

    struct ModelCase {
        QString model;
        int width;
        int height;
    };
    const QList<ModelCase> cases = {
        {QStringLiteral("lucy-2.1"), 1088, 624},
        {QStringLiteral("lucy-restyle-2"), 1280, 704},
        {QStringLiteral("lucy-2.6"), 1280, 720},
    };
    for (const auto &testCase : cases) {
        auto fake = std::make_shared<FakeDecartDriver>();
        RealtimeSignaling signaling(QStringLiteral("secondary"), QStringLiteral("device-initial"));
        installFake(signaling, fake);
        int providerCalls = 0;
        signaling.setTokenProvider([&providerCalls]() {
            ++providerCalls;
            return QStringLiteral("fresh-one-time-credential");
        });
        signaling.sendSetImage(QStringLiteral("AQID"), QStringLiteral("initial image"), false);
        signaling.connectToProxy(QStringLiteral("wss://unit.test/custom/realtime"),
                                 QStringLiteral("user-jwt-not-a-control-credential"), testCase.model,
                                 QStringLiteral("hd"), QStringLiteral("intent-7"),
                                 QStringLiteral("device-override"));
        QTRY_VERIFY_WITH_TIMEOUT(fake->connectionCount() == 1, kWaitMs);
        QTRY_VERIFY_WITH_TIMEOUT(signaling.isConnected(), kWaitMs);
        QTRY_COMPARE_WITH_TIMEOUT(signaling.sessionId(), QStringLiteral("session-intent-7"), kWaitMs);

        const DecartConnectConfig config = fake->config();
        QCOMPARE(config.baseUrl, QStringLiteral("wss://unit.test/custom/realtime"));
        QCOMPARE(config.credential, QStringLiteral("fresh-one-time-credential"));
        QVERIFY(config.credential != QStringLiteral("user-jwt-not-a-control-credential"));
        QCOMPARE(providerCalls, 1);
        QCOMPARE(config.model, testCase.model);
        QCOMPARE(config.tier, QStringLiteral("hd"));
        QCOMPARE(config.intentId, QStringLiteral("intent-7"));
        // The REST intent and the SDK-returned LiveKit room session are related
        // but distinct identifiers; room credentials never enter this config.
        QCOMPARE(signaling.sessionId(), QStringLiteral("session-intent-7"));
        QVERIFY(signaling.sessionId() != config.intentId);
        QCOMPARE(config.width, testCase.width);
        QCOMPARE(config.height, testCase.height);
        QCOMPARE(config.fps, 30);
        QCOMPARE(config.image, QStringLiteral("AQID"));
        QCOMPARE(config.prompt, QStringLiteral("initial image"));
        QVERIFY(!config.enhance);
        QCOMPARE(signaling.productId(), QStringLiteral("secondary"));
        QCOMPARE(signaling.deviceId(), QStringLiteral("device-override"));
        signaling.disconnectFromProxy();
    }
}

void RealtimeSignalingIntegrationTest::promptAndImageUseLiveKitDriver()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    RealtimeSignaling signaling;
    installFake(signaling, fake);
    connectFake(signaling, fake);
    QCOMPARE(fake->config().credential, QStringLiteral("one-time-rest-credential"));
    QSignalSpy promptAcks(&signaling, &RealtimeSignaling::promptAck);
    QSignalSpy imageAcks(&signaling, &RealtimeSignaling::setImageAck);
    QSignalSpy errors(&signaling, &RealtimeSignaling::errorOccurred);

    signaling.sendPrompt(QStringLiteral("cinematic portrait"), false);
    QTRY_VERIFY_WITH_TIMEOUT(promptAcks.size() == 1, kWaitMs);
    QCOMPARE(fake->lastPrompt().prompt, QStringLiteral("cinematic portrait"));
    QVERIFY(!fake->lastPrompt().enhance);
    QVERIFY(promptAcks.constFirst().constFirst().toBool());

    signaling.sendSetImage(QStringLiteral("AQID"), QStringLiteral("reference portrait"), true);
    QTRY_VERIFY_WITH_TIMEOUT(imageAcks.size() == 1, kWaitMs);
    QCOMPARE(fake->lastImage().image, QStringLiteral("AQID"));
    QCOMPARE(fake->lastImage().prompt, QStringLiteral("reference portrait"));
    QVERIFY(fake->lastImage().enhance);

    const QString atLimit(6 * 1024 * 1024, QLatin1Char('A'));
    signaling.sendSetImage(atLimit, QStringLiteral("at limit"), false);
    QTRY_COMPARE_WITH_TIMEOUT(imageAcks.size(), 2, kWaitMs);
    QVERIFY(imageAcks.constLast().constFirst().toBool());
    QCOMPARE(fake->lastImage().image.size(), 6 * 1024 * 1024);
    QVERIFY(fake->lastImage().image == atLimit);
    QCOMPARE(fake->lastImage().prompt, QStringLiteral("at limit"));
    QVERIFY(!fake->lastImage().enhance);
    const int exactLimitCalls = fake->imageCallCount();
    signaling.sendSetImage(atLimit, QStringLiteral("at limit"), false);
    QTest::qWait(75);
    QCOMPARE(fake->imageCallCount(), exactLimitCalls);
    QCOMPARE(imageAcks.size(), 2);

    signaling.sendClearImage();
    QTRY_COMPARE_WITH_TIMEOUT(fake->m_clearCount.load(), 1, kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(imageAcks.size(), 3, kWaitMs);

    // Decart's synchronous SDK control calls surface rejection and timeout as
    // exceptions. The adapter must return those on their matching ack channel,
    // without turning an ordinary command rejection into a terminal session error.
    fake->failNextPrompt(QStringLiteral("Prompt send timed out"));
    signaling.sendPrompt(QStringLiteral("delayed prompt"), true);
    QTRY_COMPARE_WITH_TIMEOUT(promptAcks.size(), 2, kWaitMs);
    QVERIFY(!promptAcks.constLast().constFirst().toBool());
    QCOMPARE(promptAcks.constLast().at(1).toString(), QStringLiteral("Prompt send timed out"));
    QVERIFY(signaling.isConnected());
    QCOMPARE(errors.size(), 0);

    fake->failNextImage(QStringLiteral("Malformed reference image"));
    signaling.sendSetImage(QStringLiteral("%%%"), QStringLiteral("bad reference"), false);
    QTRY_COMPARE_WITH_TIMEOUT(imageAcks.size(), 4, kWaitMs);
    QVERIFY(!imageAcks.constLast().constFirst().toBool());
    QCOMPARE(imageAcks.constLast().at(1).toString(), QStringLiteral("Malformed reference image"));
    QVERIFY(signaling.isConnected());
    QCOMPARE(errors.size(), 0);

    const int imageCalls = fake->imageCallCount();
    signaling.sendSetImage(QString(6 * 1024 * 1024 + 1, QLatin1Char('A')),
                           QStringLiteral("too large"), true);
    QTRY_COMPARE_WITH_TIMEOUT(errors.size(), 1, kWaitMs);
    QCOMPARE(errors.constFirst().at(1).toString(), QStringLiteral("outbound_backpressure"));
    QCOMPARE(signaling.lastError(), QStringLiteral("Reference image too large — not sent"));
    QCOMPARE(fake->imageCallCount(), imageCalls);
    QCOMPARE(imageAcks.size(), 4);
    QVERIFY(!signaling.isConnected());
    QVERIFY(!signaling.isRunning());
    signaling.disconnectFromProxy();
}

void RealtimeSignalingIntegrationTest::promptAndClearPreserveSdkInitialStateAcrossRotation()
{
    const QList<std::shared_ptr<FakeDecartDriver>> drivers{
        std::make_shared<FakeDecartDriver>(), std::make_shared<FakeDecartDriver>(),
        std::make_shared<FakeDecartDriver>(), std::make_shared<FakeDecartDriver>()};
    int factoryCalls = 0;
    RealtimeSignaling signaling;
    signaling.setDriverFactory([&drivers, &factoryCalls]() -> std::shared_ptr<DecartDriver> {
        return drivers.at(qMin(factoryCalls++, static_cast<int>(drivers.size()) - 1));
    });
    const auto reconnect = [&signaling](const QString &credential) {
        signaling.connectToProxy(QStringLiteral("wss://unit.test/realtime"), credential,
                                 QStringLiteral("lucy-2.6"), QStringLiteral("standard"),
                                 QStringLiteral("shared-intent"), QStringLiteral("device-1"));
    };
    reconnect(QStringLiteral("control-1"));
    QTRY_VERIFY_WITH_TIMEOUT(signaling.isConnected(), kWaitMs);
    signaling.sendSetImage(QStringLiteral("AQID"), QStringLiteral("initial prompt"), false);
    QTRY_COMPARE_WITH_TIMEOUT(drivers[0]->imageCallCount(), 1, kWaitMs);
    signaling.sendPrompt(QStringLiteral("prompt with reference"), true);
    QTRY_COMPARE_WITH_TIMEOUT(drivers[0]->promptCallCount(), 1, kWaitMs);

    // setPrompt() preserves the active SDK reference image. The next connection
    // must therefore carry both the image and the latest prompt/enhance state.
    reconnect(QStringLiteral("control-2"));
    QTRY_COMPARE_WITH_TIMEOUT(drivers[1]->connectionCount(), 1, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(signaling.isConnected(), kWaitMs);
    QCOMPARE(drivers[1]->config().image, QStringLiteral("AQID"));
    QCOMPARE(drivers[1]->config().prompt, QStringLiteral("prompt with reference"));
    QVERIFY(drivers[1]->config().enhance);

    // setImage(nullopt) likewise preserves the prompt. Clearing only the local
    // cached prompt would make an application-level rotation change semantics.
    signaling.sendClearImage();
    QTRY_COMPARE_WITH_TIMEOUT(drivers[1]->m_clearCount.load(), 1, kWaitMs);
    reconnect(QStringLiteral("control-3"));
    QTRY_COMPARE_WITH_TIMEOUT(drivers[2]->connectionCount(), 1, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(signaling.isConnected(), kWaitMs);
    QVERIFY(drivers[2]->config().image.isEmpty());
    QCOMPARE(drivers[2]->config().prompt, QStringLiteral("prompt with reference"));
    QVERIFY(drivers[2]->config().enhance);

    // An empty per-image prompt is omitted by the native SDK adapter, meaning
    // "preserve", not "clear". Cache exactly what the SDK was asked to do.
    signaling.sendPrompt(QStringLiteral("preserved empty-image prompt"), false);
    QTRY_COMPARE_WITH_TIMEOUT(drivers[2]->promptCallCount(), 1, kWaitMs);
    signaling.sendSetImage(QStringLiteral("BAUG"), QString(), true);
    QTRY_COMPARE_WITH_TIMEOUT(drivers[2]->imageCallCount(), 1, kWaitMs);
    QCOMPARE(drivers[2]->lastImage().prompt, QString());
    reconnect(QStringLiteral("control-4"));
    QTRY_COMPARE_WITH_TIMEOUT(drivers[3]->connectionCount(), 1, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(signaling.isConnected(), kWaitMs);
    QCOMPARE(drivers[3]->config().image, QStringLiteral("BAUG"));
    QCOMPARE(drivers[3]->config().prompt, QStringLiteral("preserved empty-image prompt"));
    QVERIFY(!drivers[3]->config().enhance);
    signaling.disconnectFromProxy();
}

void RealtimeSignalingIntegrationTest::captureAndRemoteFramesAreLatestWins()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    RealtimeSignaling signaling;
    installFake(signaling, fake);
    connectFake(signaling, fake);

    fake->blockNextCapture();
    signaling.pushFrame(QVideoFrame(solidImage(QColor(255, 0, 0))));
    QVERIFY(fake->captureEntered.tryAcquire(1, kWaitMs));
    for (int index = 0; index < 128; ++index)
        signaling.pushFrame(QVideoFrame(solidImage(QColor(index, 255 - index, 17))));
    const QColor newest(12, 34, 56);
    signaling.pushFrame(QVideoFrame(solidImage(newest)));
    fake->releaseCapture.release();
    QTRY_COMPARE_WITH_TIMEOUT(fake->lastCaptureColor(), newest, kWaitMs);
    QVERIFY(fake->m_captureCount.load() < 50);

    QVideoSink auxiliaryA;
    QVideoSink auxiliaryB;
    signaling.addAuxSink(&auxiliaryA);
    signaling.addAuxSink(&auxiliaryA);
    signaling.addAuxSink(&auxiliaryB);
    QSignalSpy frames(&signaling, &RealtimeSignaling::frameReady);
    const DecartDriverCallbacks callbacks = fake->callbacks();
    for (int index = 0; index < 64; ++index)
        callbacks.onFrame(solidImage(QColor(index, 4, 200)));
    const QColor remoteNewest(9, 87, 143);
    callbacks.onFrame(solidImage(remoteNewest));
    QTRY_COMPARE_WITH_TIMEOUT(frames.size(), 1, kWaitMs);
    const QImage delivered = qvariant_cast<QImage>(frames.constLast().constFirst());
    QCOMPARE(delivered.pixelColor(0, 0), remoteNewest);
    QCOMPARE(signaling.videoSink()->videoFrame().toImage().pixelColor(0, 0), remoteNewest);
    QCOMPARE(auxiliaryA.videoFrame().toImage().pixelColor(0, 0), remoteNewest);
    QCOMPARE(auxiliaryB.videoFrame().toImage().pixelColor(0, 0), remoteNewest);

    signaling.removeAuxSink(&auxiliaryA);
    auxiliaryA.setVideoFrame(QVideoFrame());
    callbacks.onFrame(solidImage(QColor(200, 10, 20)));
    QTRY_COMPARE_WITH_TIMEOUT(frames.size(), 2, kWaitMs);
    QVERIFY(!auxiliaryA.videoFrame().isValid());
    QVERIFY(auxiliaryB.videoFrame().isValid());
    signaling.disconnectFromProxy();
}

void RealtimeSignalingIntegrationTest::captureContinuesWhilePromptIsBlocked()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    RealtimeSignaling signaling;
    installFake(signaling, fake);
    connectFake(signaling, fake);
    signaling.pushFrame(QVideoFrame(solidImage(QColor(1, 2, 3))));
    QTRY_VERIFY_WITH_TIMEOUT(fake->m_captureCount.load() > 0, kWaitMs);

    QSignalSpy promptAcks(&signaling, &RealtimeSignaling::promptAck);
    fake->blockNextPrompt();
    signaling.sendPrompt(QStringLiteral("blocking prompt"), false);
    QVERIFY(fake->promptEntered.tryAcquire(1, kWaitMs));
    const int before = fake->m_captureCount.load();
    signaling.pushFrame(QVideoFrame(solidImage(QColor(20, 200, 40))));
    QTRY_VERIFY_WITH_TIMEOUT(fake->m_captureCount.load() > before, kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(fake->lastCaptureColor(), QColor(20, 200, 40), kWaitMs);
    QVERIFY(fake->promptThread() != nullptr);
    QVERIFY(fake->captureThread() != nullptr);
    QVERIFY(fake->promptThread() != fake->captureThread());
    QCOMPARE(promptAcks.size(), 0);

    fake->releasePrompt.release();
    QTRY_COMPARE_WITH_TIMEOUT(promptAcks.size(), 1, kWaitMs);
    signaling.disconnectFromProxy();
}

void RealtimeSignalingIntegrationTest::staleDriverCallbacksAreSuppressed()
{
    auto first = std::make_shared<FakeDecartDriver>();
    auto second = std::make_shared<FakeDecartDriver>();
    RealtimeSignaling signaling;
    std::atomic<int> factoryCalls{0};
    std::atomic<int> providerCalls{0};
    signaling.setDriverFactory([&first, &second, &factoryCalls]() -> std::shared_ptr<DecartDriver> {
        return factoryCalls.fetch_add(1) == 0 ? first : second;
    });
    signaling.setTokenProvider([&providerCalls]() {
        return providerCalls.fetch_add(1) == 0
            ? QStringLiteral("control-credential-one")
            : QStringLiteral("control-credential-two");
    });
    connectFake(signaling, first, QStringLiteral("lucy-2.1"), QStringLiteral("shared-intent"));
    QCOMPARE(first->config().credential, QStringLiteral("control-credential-one"));
    QCOMPARE(providerCalls.load(), 1);
    const DecartDriverCallbacks stale = first->callbacks();

    // Reconnect consumes a newly rotated one-time control credential for the
    // same REST intent. The runtime room session id remains SDK-owned.
    signaling.connectToProxy(QStringLiteral("wss://unit.test/api/v1/realtime"),
                             QStringLiteral("stale-credential-must-not-be-reused"),
                             QStringLiteral("lucy-2.6"), QStringLiteral("standard"),
                             QStringLiteral("shared-intent"), QStringLiteral("device-2"));
    QTRY_VERIFY_WITH_TIMEOUT(second->connectionCount() == 1, kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(signaling.sessionId(), QStringLiteral("session-shared-intent"), kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(first->m_disconnectCount.load(), 1, kWaitMs);
    QCOMPARE(second->config().credential, QStringLiteral("control-credential-two"));
    QCOMPARE(second->config().intentId, QStringLiteral("shared-intent"));
    QCOMPARE(providerCalls.load(), 2);
    QSignalSpy frames(&signaling, &RealtimeSignaling::frameReady);
    QSignalSpy errors(&signaling, &RealtimeSignaling::errorOccurred);
    QSignalSpy reconnects(&signaling, &RealtimeSignaling::reconnecting);

    stale.onSessionId(QStringLiteral("stale-session"));
    stale.onState(QStringLiteral("generating"));
    stale.onGenerationStarted();
    stale.onGenerationTick(99.0);
    stale.onQueuePosition(4, 9);
    stale.onFrame(solidImage(QColor(255, 0, 0)));
    stale.onError(QStringLiteral("stale error"), QStringLiteral("stale_code"));
    QTest::qWait(100);
    QCOMPARE(signaling.sessionId(), QStringLiteral("session-shared-intent"));
    QCOMPARE(signaling.connectionState(), QStringLiteral("connected"));
    QVERIFY(!signaling.isGenerating());
    QCOMPARE(signaling.generationSeconds(), 0.0);
    QCOMPARE(frames.size(), 0);
    QCOMPARE(errors.size(), 0);

    const DecartDriverCallbacks current = second->callbacks();
    current.onGenerationTick(2.5);
    current.onFrame(solidImage(QColor(1, 90, 160)));
    QTRY_COMPARE_WITH_TIMEOUT(signaling.generationSeconds(), 2.5, kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(frames.size(), 1, kWaitMs);
    QVERIFY(signaling.isGenerating());

    // LiveKit's own media reconnect does not redial Decart signaling or consume
    // another single-use credential. Application-level redial remains explicit.
    current.onState(QStringLiteral("reconnecting"));
    QTRY_COMPARE_WITH_TIMEOUT(signaling.connectionState(), QStringLiteral("reconnecting"), kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(reconnects.size(), 1, kWaitMs);
    QCOMPARE(reconnects.constFirst().constFirst().toInt(), 0);
    QCOMPARE(second->connectionCount(), 1);
    QCOMPARE(providerCalls.load(), 2);
    current.onState(QStringLiteral("connected"));
    QTRY_VERIFY_WITH_TIMEOUT(signaling.isConnected(), kWaitMs);

    current.onError(QStringLiteral("Platform budget exhausted"), QStringLiteral("platform_budget"));
    QTRY_COMPARE_WITH_TIMEOUT(errors.size(), 1, kWaitMs);
    QCOMPARE(signaling.lastError(), QStringLiteral("Platform budget exhausted"));
    QCOMPARE(signaling.connectionState(), QStringLiteral("disconnected"));
    QVERIFY(!signaling.isConnected());
    QVERIFY(!signaling.isRunning());
    const int promptCalls = second->promptCallCount();
    signaling.sendPrompt(QStringLiteral("must not cross a terminal boundary"), false);
    QTest::qWait(100);
    QCOMPARE(second->promptCallCount(), promptCalls);

    signaling.stop();
    current.onSessionId(QStringLiteral("after-stop"));
    current.onError(QStringLiteral("after stop"), QStringLiteral("stale_code"));
    QTest::qWait(100);
    QCOMPARE(signaling.sessionId(), QStringLiteral("session-shared-intent"));
    QCOMPARE(errors.size(), 1);
    signaling.disconnectFromProxy();
}

void RealtimeSignalingIntegrationTest::disconnectAndDestructionAreIdempotent()
{
    auto fake = std::make_shared<FakeDecartDriver>();
    RealtimeSignaling signaling;
    installFake(signaling, fake);
    connectFake(signaling, fake);
    signaling.disconnectFromProxy();
    QTRY_COMPARE_WITH_TIMEOUT(fake->m_disconnectCount.load(), 1, kWaitMs);
    signaling.disconnectFromProxy();
    signaling.stop();
    QTest::qWait(100);
    QCOMPARE(fake->m_disconnectCount.load(), 1);
    QVERIFY(!signaling.isRunning());
    QVERIFY(!signaling.isConnected());
    QSignalSpy lastErrorChanges(&signaling, &RealtimeSignaling::lastErrorChanged);
    signaling.start();
    QCOMPARE(signaling.lastError(), QStringLiteral("Realtime session credentials are missing"));
    QCOMPARE(lastErrorChanges.size(), 1);
    signaling.disconnectFromProxy();
    QVERIFY(signaling.lastError().isEmpty());
    QCOMPARE(lastErrorChanges.size(), 2);
    QCOMPARE(fake->m_disconnectCount.load(), 1);

    auto dynamicFake = std::make_shared<FakeDecartDriver>();
    DecartDriverCallbacks retained;
    QPointer<RealtimeSignaling> dynamicGuard;
    QObject observer;
    int adapterNotifications = 0;
    {
        auto dynamic = std::make_unique<RealtimeSignaling>();
        dynamicGuard = dynamic.get();
        installFake(*dynamic, dynamicFake);
        connectFake(*dynamic, dynamicFake, QStringLiteral("lucy-2.1"), QStringLiteral("dynamic"));
        retained = dynamicFake->callbacks();
        connect(dynamic.get(), &RealtimeSignaling::lastErrorChanged, &observer,
                [&adapterNotifications] { ++adapterNotifications; });
    }
    QVERIFY(dynamicGuard.isNull());
    QTRY_COMPARE_WITH_TIMEOUT(dynamicFake->m_disconnectCount.load(), 1, kWaitMs);
    retained.onState(QStringLiteral("connected"));
    retained.onError(QStringLiteral("late adapter failure"), QStringLiteral("late_error"));
    retained.onFrame(solidImage(QColor(7, 8, 9)));
    retained.onGenerationTick(8.0);
    QTest::qWait(30);
    QCOMPARE(adapterNotifications, 0);

    auto errorFake = std::make_shared<FakeDecartDriver>();
    auto errorAdapter = std::make_unique<RealtimeSignaling>();
    QPointer<RealtimeSignaling> errorGuard(errorAdapter.get());
    installFake(*errorAdapter, errorFake);
    connectFake(*errorAdapter, errorFake, QStringLiteral("lucy-2.6"), QStringLiteral("error-delete"));
    bool errorDeleted = false;
    connect(errorAdapter.get(), &RealtimeSignaling::lastErrorChanged, &observer,
            [&errorAdapter, &errorDeleted] {
        if (errorDeleted || !errorAdapter || errorAdapter->lastError().isEmpty())
            return;
        errorDeleted = true;
        errorAdapter.reset();
    });
    errorFake->callbacks().onError(QStringLiteral("delete from adapter notification"),
                                   QStringLiteral("test_error"));
    QTRY_VERIFY_WITH_TIMEOUT(errorDeleted, kWaitMs);
    QVERIFY(errorGuard.isNull());
    QTRY_COMPARE_WITH_TIMEOUT(errorFake->m_disconnectCount.load(), 1, kWaitMs);

    auto pendingFake = std::make_shared<FakeDecartDriver>();
    RealtimeSignaling pending;
    installFake(pending, pendingFake);
    pendingFake->blockNextConnect();
    QSignalSpy pendingErrors(&pending, &RealtimeSignaling::errorOccurred);
    pending.connectToProxy(QStringLiteral("wss://unit.test/api/v1/realtime"),
                           QStringLiteral("cancelled-control-credential"),
                           QStringLiteral("lucy-2.6"), QStringLiteral("standard"),
                           QStringLiteral("cancelled-intent"), QStringLiteral("device-cancel"));
    QVERIFY(pendingFake->connectEntered.tryAcquire(1, kWaitMs));
    const DecartDriverCallbacks cancelledCallbacks = pendingFake->callbacks();
    pending.disconnectFromProxy();
    QCOMPARE(pending.connectionState(), QStringLiteral("disconnected"));
    QVERIFY(!pending.isRunning());
    pendingFake->releaseConnect.release();
    QTRY_COMPARE_WITH_TIMEOUT(pendingFake->m_disconnectCount.load(), 1, kWaitMs);
    cancelledCallbacks.onState(QStringLiteral("connected"));
    cancelledCallbacks.onSessionId(QStringLiteral("late-room-session"));
    cancelledCallbacks.onError(QStringLiteral("late failure"), QStringLiteral("late_error"));
    QTest::qWait(100);
    QVERIFY(!pending.isConnected());
    QVERIFY(!pending.isRunning());
    QVERIFY(pending.sessionId().isEmpty());
    QCOMPARE(pendingErrors.size(), 0);

    // Destruction without a started driver must also be harmless in this
    // explicit fake-transport build (there is no production fallback driver).
    RealtimeSignaling neverStarted;
}

int main(int argc, char **argv)
{
    qputenv("QT_QPA_PLATFORM", QByteArrayLiteral("offscreen"));
    QGuiApplication app(argc, argv);
    RealtimeSignalingIntegrationTest test;
    return QTest::qExec(&test, argc, argv);
}
