#include "DecartLiveKitSession.h"
#include "DecartCppDriver.h"

#include <QRegularExpression>
#include <QUrl>

#include <chrono>

namespace {
using namespace std::chrono_literals;

constexpr auto kCaptureStaleAfter = 500ms;
constexpr auto kRemoteStallAfter = 3s;
constexpr int kRemoteMonitorIntervalMs = 250;
const QString kRedacted = QStringLiteral("<redacted>");

QString redactTransportError(QString message, const QString &credential)
{
    if (!credential.isEmpty()) {
        message.replace(credential, kRedacted);
        const QString encodedCredential = QString::fromLatin1(QUrl::toPercentEncoding(credential));
        if (encodedCredential != credential)
            message.replace(encodedCredential, kRedacted);
    }

    // Errors can contain a complete realtime URL with either the configured
    // credential or another sensitive query token. Preserve the URL and key
    // names for diagnostics while removing only their values.
    static const QRegularExpression querySecret(
        QStringLiteral("(\\b(?:api_key|token)=)([^&\\s#\"'<>]+)"),
        QRegularExpression::CaseInsensitiveOption);
    message.replace(querySecret, QStringLiteral("\\1<redacted>"));
    return message;
}

class UnavailableDriver final : public DecartDriver
{
public:
    void connect(const DecartConnectConfig &, const DecartDriverCallbacks &callbacks) override
    {
        if (callbacks.onError)
            callbacks.onError(QStringLiteral("Decart C++ SDK support is not built"),
                              QStringLiteral("decart_sdk_unavailable"));
    }
    void disconnect() override {}
    void setPrompt(const QString &, bool) override {}
    void setImage(const QString &, const QString &, bool) override {}
    void clearImage() override {}
    void captureFrame(const QImage &) override {}
};

std::shared_ptr<DecartDriver> makeUnavailableDriver()
{
    return std::make_shared<UnavailableDriver>();
}
}

DecartLiveKitSession::DecartLiveKitSession(QObject *parent)
    : QObject(parent)
    , m_factory(makeDecartCppDriver)
    , m_sink(new QVideoSink(this))
{
    m_remoteMonitorTimer.setInterval(kRemoteMonitorIntervalMs);
    connect(&m_remoteMonitorTimer, &QTimer::timeout,
            this, &DecartLiveKitSession::monitorRemoteFrames);
}

DecartLiveKitSession::~DecartLiveKitSession()
{
    beginShutdown();
    stop();
    {
        std::lock_guard lock(m_jobMutex);
        m_workerStop = true;
    }
    m_jobCondition.notify_all();
    if (m_worker.joinable())
        m_worker.join();
}

void DecartLiveKitSession::setDriverFactory(DriverFactory factory)
{
    if (m_running.load())
        return;
    m_factory = factory ? std::move(factory) : DriverFactory(makeUnavailableDriver);
}

std::shared_ptr<DecartDriver> DecartLiveKitSession::defaultDriver()
{
    return makeUnavailableDriver();
}

void DecartLiveKitSession::addAuxSink(QVideoSink *sink)
{
    if (!sink)
        return;
    std::lock_guard lock(m_sinkMutex);
    if (!m_auxSinks.contains(sink))
        m_auxSinks.append(sink);
}

void DecartLiveKitSession::removeAuxSink(QVideoSink *sink)
{
    std::lock_guard lock(m_sinkMutex);
    m_auxSinks.removeAll(sink);
}

void DecartLiveKitSession::setQualityPreset(const QString &preset)
{
    m_qualityPreset = preset;
}

void DecartLiveKitSession::start()
{
    if (m_running.load())
        return;
    if (m_config.credential.isEmpty() || m_config.baseUrl.isEmpty()) {
        setError(QStringLiteral("Realtime session credentials are missing"), QStringLiteral("missing_credentials"));
        return;
    }
    m_generation.fetch_add(1);
    requestCaptureStop();
    {
        std::lock_guard lock(m_captureMutex);
        m_captureFrame = QVideoFrame();
        m_captureFrameUpdated = {};
    }
    resetRemoteActivity();
    if (!m_worker.joinable())
        m_worker = std::thread(&DecartLiveKitSession::workerMain, this);
    m_running.store(true);
    setState(QStringLiteral("connecting"));
    const quint64 generation = m_generation.load();
    const DecartConnectConfig config = m_config;
    post([this, generation, config]() {
        if (generation == m_generation.load())
            connectDriver(config, generation);
    });
}

void DecartLiveKitSession::stop()
{
    m_remoteMonitorTimer.stop();
    m_generation.fetch_add(1);
    m_running.store(false);
    m_generating.store(false);
    requestCaptureStop();
    {
        std::lock_guard lock(m_captureMutex);
        m_captureFrame = QVideoFrame();
        m_captureFrameUpdated = {};
    }
    setState(QStringLiteral("disconnected"));
    post([this]() {
        stopCapture();
        if (m_driver) {
            m_driver->disconnect();
            m_driver.reset();
        }
    });
}

void DecartLiveKitSession::post(Job job)
{
    {
        std::lock_guard lock(m_jobMutex);
        if (m_workerStop)
            return;
        m_jobs.push_back({std::move(job), m_generation.load(), m_config.credential});
    }
    m_jobCondition.notify_one();
}

void DecartLiveKitSession::workerMain()
{
    for (;;) {
        QueuedJob job;
        {
            std::unique_lock lock(m_jobMutex);
            m_jobCondition.wait(lock, [this] { return m_workerStop || !m_jobs.empty(); });
            if (m_workerStop && m_jobs.empty())
                break;
            job = std::move(m_jobs.front());
            m_jobs.pop_front();
        }
        try {
            job.callback();
        } catch (const std::exception &error) {
            reportError(QString::fromUtf8(error.what()), QStringLiteral("connection_failed"),
                        job.generation, job.credential);
        } catch (...) {
            reportError(QStringLiteral("Unknown Decart driver error"),
                        QStringLiteral("connection_failed"), job.generation, job.credential);
        }
    }
}

void DecartLiveKitSession::connectDriver(const DecartConnectConfig &config, quint64 generation)
{
    stopCapture();
    if (generation != m_generation.load() || !m_running.load())
        return;
    m_driver = m_factory ? m_factory() : defaultDriver();
    auto connectFailed = std::make_shared<std::atomic<bool>>(false);
    DecartDriverCallbacks callbacks;
    callbacks.onState = [this, generation](const QString &state) {
        QPointer<DecartLiveKitSession> guard(this);
        QMetaObject::invokeMethod(guard, [guard, generation, state]() {
            if (guard && generation == guard->m_generation.load())
                guard->setState(state);
        }, Qt::QueuedConnection);
    };
    callbacks.onError = [this, generation, connectFailed,
                         credential = config.credential](const QString &message, const QString &code) {
        connectFailed->store(true);
        reportError(message, code, generation, credential);
    };
    callbacks.onSessionId = [this, generation](const QString &sessionId) {
        QPointer<DecartLiveKitSession> guard(this);
        QMetaObject::invokeMethod(guard, [guard, generation, sessionId]() {
            if (!guard || generation != guard->m_generation.load())
                return;
            guard->m_sessionId = sessionId;
            emit guard->sessionIdChanged();
        }, Qt::QueuedConnection);
    };
    callbacks.onFrame = [this, generation](const QImage &image) {
        deliverFrame(image, generation);
    };
    callbacks.onQueuePosition = [this, generation](int position, int queueSize) {
        QPointer<DecartLiveKitSession> guard(this);
        QMetaObject::invokeMethod(guard, [guard, generation, position, queueSize]() {
            if (guard && generation == guard->m_generation.load())
                emit guard->queuePositionChanged(position, queueSize);
        }, Qt::QueuedConnection);
    };
    callbacks.onGenerationStarted = [this, generation]() {
        QPointer<DecartLiveKitSession> guard(this);
        QMetaObject::invokeMethod(guard, [guard, generation]() {
            if (guard && generation == guard->m_generation.load())
                emit guard->generationStarted();
        }, Qt::QueuedConnection);
    };
    callbacks.onGenerationTick = [this, generation](double seconds) {
        QPointer<DecartLiveKitSession> guard(this);
        QMetaObject::invokeMethod(guard, [guard, generation, seconds]() {
            if (!guard || generation != guard->m_generation.load())
                return;
            guard->m_generationSeconds.store(seconds);
            guard->m_generating.store(true);
            emit guard->generationTick(seconds);
            emit guard->generationSecondsChanged();
            emit guard->generatingChanged();
        }, Qt::QueuedConnection);
    };
    callbacks.onGenerationEnded = [this, generation,
                                   credential = config.credential](double seconds, const QString &reason) {
        const QString safeReason = redactTransportError(reason, credential);
        QPointer<DecartLiveKitSession> guard(this);
        QMetaObject::invokeMethod(guard, [guard, generation, seconds, safeReason]() {
            if (!guard || generation != guard->m_generation.load())
                return;
            guard->m_generationSeconds.store(seconds);
            guard->m_generating.store(false);
            emit guard->generationEnded(seconds, safeReason);
            emit guard->generationSecondsChanged();
            emit guard->generatingChanged();
        }, Qt::QueuedConnection);
    };
    m_driver->connect(config, callbacks);
    if (!connectFailed->load() && generation == m_generation.load() && m_running.load())
        startCapture(m_driver, generation, config.credential);
}

void DecartLiveKitSession::connectToProxy(const QString &wsBaseUrl, const QString &token,
                                          const QString &model, const QString &tier,
                                          const QString &intentSessionId)
{
    stop();
    m_config.baseUrl = wsBaseUrl;
    m_config.credential = m_tokenProvider ? m_tokenProvider() : token;
    if (m_config.credential.isEmpty())
        m_config.credential = token;
    m_config.model = model;
    m_config.tier = tier;
    m_config.intentId = intentSessionId;
    {
        std::lock_guard lock(m_targetMutex);
        m_config.prompt = m_pendingPrompt;
        m_config.image = m_pendingImage;
        m_config.enhance = m_pendingImage.isEmpty() ? m_pendingEnhance : m_pendingImageEnhance;
        m_lastPrompt.clear();
        m_lastImage.clear();
        ++m_targetRevision;
    }
    if (model == QLatin1String("lucy-2.1")) {
        m_config.width = 1088;
        m_config.height = 624;
    } else if (model == QLatin1String("lucy-restyle-2") || model == QLatin1String("lucy-restyle-latest")) {
        m_config.width = 1280;
        m_config.height = 704;
    } else {
        m_config.width = 1280;
        m_config.height = 720;
    }
    m_config.fps = 30;
    m_generationSeconds.store(0.0);
    start();
}

void DecartLiveKitSession::disconnectFromProxy()
{
    stop();
    m_sessionId.clear();
    m_generationSeconds.store(0.0);
    m_lastError.clear();
    emit sessionIdChanged();
    emit generationSecondsChanged();
    emit generatingChanged();
}

void DecartLiveKitSession::setAutoReconnect(bool)
{
}

void DecartLiveKitSession::setTokenProvider(std::function<QString()> provider)
{
    m_tokenProvider = std::move(provider);
}

void DecartLiveKitSession::sendPrompt(const QString &prompt, bool enhancePrompt)
{
    quint64 targetRevision = 0;
    {
        std::lock_guard lock(m_targetMutex);
        const bool targetChanged = m_pendingPrompt != prompt
            || m_pendingEnhance != enhancePrompt || !m_pendingImage.isEmpty();
        m_pendingPrompt = prompt;
        m_pendingEnhance = enhancePrompt;
        m_pendingImage.clear();
        if (!m_connected.load()) {
            if (targetChanged)
                ++m_targetRevision;
            return;
        }
        // Do not let a repeat of the current target restart generation. If a
        // different request is still blocked, however, targetChanged is true
        // and this request must be queued to restore the latest target.
        if (!targetChanged && prompt == m_lastPrompt)
            return;
        targetRevision = ++m_targetRevision;
    }
    const quint64 generation = m_generation.load();
    const QString credential = m_config.credential;
    post([this, generation, targetRevision, prompt, enhancePrompt, credential]() {
        if (generation != m_generation.load() || !m_driver
            || !isCurrentTarget(generation, targetRevision))
            return;
        try {
            // The driver can block. No target lock is held here, and all state
            // and acknowledgement decisions are fenced again on completion.
            m_driver->setPrompt(prompt, enhancePrompt);
            {
                std::lock_guard lock(m_targetMutex);
                if (generation != m_generation.load() || targetRevision != m_targetRevision)
                    return;
                m_lastPrompt = prompt;
            }
            queueTargetAck(false, true, {}, generation, targetRevision);
        } catch (const std::exception &error) {
            if (!isCurrentTarget(generation, targetRevision))
                return;
            const QString message = redactTransportError(QString::fromUtf8(error.what()), credential);
            queueTargetAck(false, false, message, generation, targetRevision);
        }
    });
}

void DecartLiveKitSession::sendSetImage(const QString &base64Image, const QString &prompt,
                                        bool enhancePrompt)
{
    if (base64Image.size() > 6 * 1024 * 1024) {
        setError(QStringLiteral("Reference image too large — not sent"), QStringLiteral("outbound_backpressure"));
        return;
    }
    quint64 targetRevision = 0;
    {
        std::lock_guard lock(m_targetMutex);
        const bool targetChanged = m_pendingImage != base64Image
            || m_pendingPrompt != prompt || m_pendingImageEnhance != enhancePrompt;
        m_pendingImage = base64Image;
        m_pendingPrompt = prompt;
        m_pendingImageEnhance = enhancePrompt;
        if (!m_connected.load()) {
            if (targetChanged)
                ++m_targetRevision;
            return;
        }
        if (!targetChanged && base64Image == m_lastImage && prompt == m_lastPrompt)
            return;
        targetRevision = ++m_targetRevision;
    }
    const quint64 generation = m_generation.load();
    const QString credential = m_config.credential;
    post([this, generation, targetRevision, base64Image, prompt, enhancePrompt, credential]() {
        if (generation != m_generation.load() || !m_driver
            || !isCurrentTarget(generation, targetRevision))
            return;
        try {
            m_driver->setImage(base64Image, prompt, enhancePrompt);
            {
                std::lock_guard lock(m_targetMutex);
                if (generation != m_generation.load() || targetRevision != m_targetRevision)
                    return;
                m_lastImage = base64Image;
                m_lastPrompt = prompt;
            }
            queueTargetAck(true, true, {}, generation, targetRevision);
        } catch (const std::exception &error) {
            if (!isCurrentTarget(generation, targetRevision))
                return;
            const QString message = redactTransportError(QString::fromUtf8(error.what()), credential);
            queueTargetAck(true, false, message, generation, targetRevision);
        }
    });
}

void DecartLiveKitSession::sendClearImage()
{
    quint64 targetRevision = 0;
    {
        std::lock_guard lock(m_targetMutex);
        m_pendingImage.clear();
        m_pendingPrompt.clear();
        m_lastImage.clear();
        m_lastPrompt.clear();
        targetRevision = ++m_targetRevision;
    }
    if (!m_connected.load())
        return;
    const quint64 generation = m_generation.load();
    const QString credential = m_config.credential;
    post([this, generation, targetRevision, credential]() {
        if (generation != m_generation.load() || !m_driver
            || !isCurrentTarget(generation, targetRevision))
            return;
        try {
            m_driver->clearImage();
            queueTargetAck(true, true, {}, generation, targetRevision);
        } catch (const std::exception &error) {
            if (!isCurrentTarget(generation, targetRevision))
                return;
            const QString message = redactTransportError(QString::fromUtf8(error.what()), credential);
            queueTargetAck(true, false, message, generation, targetRevision);
        }
    });
}

void DecartLiveKitSession::pushFrame(const QVideoFrame &frame)
{
    if (!m_running.load())
        return;
    {
        std::lock_guard lock(m_captureMutex);
        m_captureFrame = frame;
        m_captureFrameUpdated = frame.isValid() ? std::chrono::steady_clock::now()
                                                : std::chrono::steady_clock::time_point{};
    }
    m_captureCondition.notify_all();
}

void DecartLiveKitSession::startCapture(const std::shared_ptr<DecartDriver> &driver, quint64 generation,
                                         const QString &credential)
{
    if (!driver)
        return;
    stopCapture();
    {
        std::lock_guard lock(m_captureMutex);
        if (generation != m_generation.load() || !m_running.load())
            return;
        m_captureStop = false;
    }
    m_captureThread = std::thread(&DecartLiveKitSession::captureMain, this, driver, generation,
                                  credential);
}

void DecartLiveKitSession::captureMain(std::shared_ptr<DecartDriver> driver, quint64 generation,
                                       QString credential)
{
    const auto interval = std::chrono::duration_cast<std::chrono::steady_clock::duration>(
        std::chrono::microseconds(1000000 / 30));
    auto nextCapture = std::chrono::steady_clock::now();
    QString captureError;
    try {
        for (;;) {
            QVideoFrame frame;
            {
                std::unique_lock lock(m_captureMutex);
                const auto stopped = [this, generation] {
                    return m_captureStop || generation != m_generation.load() || !m_running.load();
                };
                if (m_captureCondition.wait_until(lock, nextCapture, stopped) || stopped())
                    break;
                const auto now = std::chrono::steady_clock::now();
                if (m_captureFrameUpdated != std::chrono::steady_clock::time_point{}
                    && now - m_captureFrameUpdated >= kCaptureStaleAfter) {
                    m_captureFrame = QVideoFrame();
                    m_captureFrameUpdated = {};
                }
                frame = m_captureFrame;
            }
            const QImage image = frame.toImage();
            if (generation != m_generation.load() || !m_running.load())
                break;
            if (!image.isNull())
                driver->captureFrame(image);

            nextCapture += interval;
            const auto now = std::chrono::steady_clock::now();
            if (nextCapture <= now)
                nextCapture = now + interval;
        }
    } catch (const std::exception &error) {
        captureError = QString::fromUtf8(error.what());
        if (captureError.isEmpty())
            captureError = QStringLiteral("Frame capture failed");
    } catch (...) {
        captureError = QStringLiteral("Unknown frame capture error");
    }
    if (!captureError.isEmpty()) {
        requestCaptureStop();
        reportError(captureError, QStringLiteral("capture_failed"), generation, credential);
    }
}

void DecartLiveKitSession::requestCaptureStop()
{
    {
        std::lock_guard lock(m_captureMutex);
        m_captureStop = true;
    }
    m_captureCondition.notify_all();
}

void DecartLiveKitSession::stopCapture()
{
    requestCaptureStop();
    if (m_captureThread.joinable())
        m_captureThread.join();
}

bool DecartLiveKitSession::isCurrentTarget(quint64 generation, quint64 targetRevision) const
{
    if (generation != m_generation.load())
        return false;
    std::lock_guard lock(m_targetMutex);
    return targetRevision == m_targetRevision;
}

void DecartLiveKitSession::queueTargetAck(bool setImage, bool success, const QString &error,
                                          quint64 generation, quint64 targetRevision)
{
    QPointer<DecartLiveKitSession> guard(this);
    QMetaObject::invokeMethod(guard, [guard, setImage, success, error, generation, targetRevision]() {
        if (!guard || generation != guard->m_generation.load())
            return;
        {
            std::lock_guard lock(guard->m_targetMutex);
            if (targetRevision != guard->m_targetRevision)
                return;
        }
        // Never invoke external slots while holding m_targetMutex. In
        // particular, a slot may synchronously queue a replacement target.
        if (setImage)
            emit guard->setImageAck(success, error);
        else
            emit guard->promptAck(success, error);
    }, Qt::QueuedConnection);
}

void DecartLiveKitSession::reportError(const QString &message, const QString &code,
                                       quint64 generation, const QString &credential)
{
    const QString safeMessage = redactTransportError(message, credential);
    QPointer<DecartLiveKitSession> guard(this);
    QMetaObject::invokeMethod(guard, [guard, generation, safeMessage, code]() {
        if (guard && generation == guard->m_generation.load())
            guard->setError(safeMessage, code);
    }, Qt::QueuedConnection);
}

void DecartLiveKitSession::deliverFrame(const QImage &image, quint64 generation)
{
    {
        std::lock_guard lock(m_remoteFrameMutex);
        if (generation != m_generation.load() || generation < m_remoteFrameGeneration)
            return;
        if (!image.isNull()) {
            const auto now = std::chrono::steady_clock::now();
            if (m_remoteFramesTotal == 0) {
                m_remoteStatsFrames = 0;
                m_remoteStatsAt = now;
            }
            ++m_remoteFramesTotal;
            m_lastRemoteFrameAt = now;
        }
        m_remoteFrame = image;
        m_remoteFrameGeneration = generation;
        m_remoteFramePending = true;
        if (m_remoteFrameQueued)
            return;
        m_remoteFrameQueued = true;
    }
    QPointer<DecartLiveKitSession> guard(this);
    QMetaObject::invokeMethod(guard, [guard]() {
        if (guard)
            guard->flushRemoteFrame();
    }, Qt::QueuedConnection);
}

void DecartLiveKitSession::flushRemoteFrame()
{
    QImage image;
    quint64 generation = 0;
    {
        std::lock_guard lock(m_remoteFrameMutex);
        if (!m_remoteFramePending) {
            m_remoteFrameQueued = false;
            return;
        }
        image = std::move(m_remoteFrame);
        m_remoteFrame = QImage();
        generation = m_remoteFrameGeneration;
        m_remoteFramePending = false;
        m_remoteFrameQueued = false;
    }
    if (generation != m_generation.load())
        return;
    const QVideoFrame frame(image);
    m_sink->setVideoFrame(frame);
    QList<QPointer<QVideoSink>> sinks;
    {
        std::lock_guard lock(m_sinkMutex);
        sinks = m_auxSinks;
    }
    // Sink notifications can synchronously remove or rebind sinks. Never hold
    // the list mutex across those external callbacks.
    for (const auto &sink : sinks) {
        if (sink)
            sink->setVideoFrame(frame);
    }
    emit frameReady(image);
}

void DecartLiveKitSession::resetRemoteActivity()
{
    std::lock_guard lock(m_remoteFrameMutex);
    m_remoteFramesTotal = 0;
    m_remoteStatsFrames = 0;
    m_lastRemoteFrameAt = {};
    m_remoteStatsAt = std::chrono::steady_clock::now();
    m_remoteStallEmitted = false;
}

void DecartLiveKitSession::monitorRemoteFrames()
{
    const quint64 generation = m_generation.load();
    if (!m_running.load())
        return;

    const auto now = std::chrono::steady_clock::now();
    QVariantMap stats;
    bool notifyStall = false;
    {
        std::lock_guard lock(m_remoteFrameMutex);
        // The first decoded frame arms the watchdog. A connected session still
        // negotiating its initial media handshake is deliberately not stalled.
        if (m_remoteFramesTotal == 0) {
            m_remoteStatsFrames = 0;
            m_remoteStatsAt = now;
            return;
        }

        const auto sampleMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                                  now - m_remoteStatsAt)
                                  .count();
        const quint64 sampledFrames = m_remoteFramesTotal - m_remoteStatsFrames;
        const double fps = sampleMs > 0
            ? static_cast<double>(sampledFrames) * 1000.0 / static_cast<double>(sampleMs)
            : 0.0;
        const auto ageMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                               now - m_lastRemoteFrameAt)
                               .count();
        const bool stalled = ageMs >= std::chrono::duration_cast<std::chrono::milliseconds>(
                                          kRemoteStallAfter)
                                          .count();
        notifyStall = stalled && !m_remoteStallEmitted;
        m_remoteStallEmitted = stalled;
        m_remoteStatsFrames = m_remoteFramesTotal;
        m_remoteStatsAt = now;

        stats.insert(QStringLiteral("rtt_ms"), -1.0); // RTT is not exposed by this driver.
        stats.insert(QStringLiteral("fps_in"), fps);
        stats.insert(QStringLiteral("frames_decoded"),
                     QVariant::fromValue<qulonglong>(m_remoteFramesTotal));
        stats.insert(QStringLiteral("remote_frame_age_ms"), QVariant::fromValue<qint64>(ageMs));
        stats.insert(QStringLiteral("stalled"), stalled);
    }

    if (generation != m_generation.load() || !m_running.load())
        return;
    emit statsUpdated(stats);
    // statsUpdated is an external callback too: do not let an old probe emit a
    // stall after an observer has synchronously replaced the session.
    if (notifyStall && generation == m_generation.load() && m_running.load())
        emit stallDetected();
}

void DecartLiveKitSession::setState(const QString &state)
{
    if (state == QLatin1String("disconnected")) {
        m_remoteMonitorTimer.stop();
        resetRemoteActivity();
        requestCaptureStop();
    }
    if (m_shuttingDown) {
        m_state = state;
        m_connected.store(false);
        m_generating.store(false);
        m_running.store(false);
        return;
    }
    if (state != QLatin1String("disconnected")) {
        if (state == QLatin1String("connecting") || state == QLatin1String("reconnecting"))
            resetRemoteActivity();
        if (!m_remoteMonitorTimer.isActive())
            m_remoteMonitorTimer.start();
    }
    m_state = state;
    const bool connected = state == QLatin1String("connected") || state == QLatin1String("generating");
    const bool wasConnected = m_connected.exchange(connected);
    m_generating.store(state == QLatin1String("generating"));
    m_running.store(state != QLatin1String("disconnected"));
    if (wasConnected != connected)
        emit connectedChanged();
    emit runningChanged();
    emit generatingChanged();
    emit connectionStateChanged();
    emit iceStateChanged();
    if (state == QLatin1String("reconnecting"))
        emit reconnecting(0);
}

void DecartLiveKitSession::setError(const QString &message, const QString &code)
{
    const QString safeMessage = redactTransportError(message, m_config.credential);
    m_remoteMonitorTimer.stop();
    requestCaptureStop();
    if (m_shuttingDown) {
        m_lastError = safeMessage;
        m_connected.store(false);
        m_generating.store(false);
        m_running.store(false);
        m_state = QStringLiteral("disconnected");
        return;
    }
    m_lastError = safeMessage;
    const bool wasConnected = m_connected.exchange(false);
    m_generating.store(false);
    m_running.store(false);
    m_state = QStringLiteral("disconnected");
    emit errorOccurred(m_lastError, code);
    if (wasConnected)
        emit connectedChanged();
    emit runningChanged();
    emit generatingChanged();
    emit connectionStateChanged();
    emit iceStateChanged();
}
