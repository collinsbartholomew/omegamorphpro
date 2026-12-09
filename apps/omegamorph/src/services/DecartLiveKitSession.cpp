#include "DecartLiveKitSession.h"
#include "DecartCppDriver.h"

#include <QCryptographicHash>
#include <QRegularExpression>
#include <QScopeGuard>
#include <QUrl>

#include <algorithm>
#include <array>
#include <chrono>
#include <stdexcept>

namespace {
QString redactTransportError(QString message, const QString &credential)
{
    if (!credential.isEmpty()) {
        message.replace(credential, QStringLiteral("<redacted>"));
        const QString encoded = QString::fromLatin1(QUrl::toPercentEncoding(credential));
        if (encoded != credential)
            message.replace(encoded, QStringLiteral("<redacted>"));
    }
    static const QRegularExpression querySecret(
        QStringLiteral("(\\b(?:api_key|token)=)([^&\\s#\"'<>]+)"),
        QRegularExpression::CaseInsensitiveOption);
    message.replace(querySecret, QStringLiteral("\\1<redacted>"));
    return message;
}

QByteArray remoteFrameDigest(const QImage &image)
{
    const std::array<qint64, 4> metadata{
        static_cast<qint64>(image.width()), static_cast<qint64>(image.height()),
        static_cast<qint64>(image.format()), static_cast<qint64>(image.bytesPerLine())
    };
    QCryptographicHash hash(QCryptographicHash::Sha256);
    hash.addData(QByteArrayView(reinterpret_cast<const char *>(metadata.data()),
                                static_cast<qsizetype>(sizeof(metadata))));
    if (!image.isNull()) {
        hash.addData(QByteArrayView(reinterpret_cast<const char *>(image.constBits()),
                                    image.sizeInBytes()));
    }
    return hash.result();
}
}

struct DecartLiveKitSession::CallbackLifetime {
    explicit CallbackLifetime(DecartLiveKitSession *session)
        : guard(session)
    {
    }

    bool enter()
    {
        std::lock_guard lock(mutex);
        if (!active)
            return false;
        ++inFlight;
        return true;
    }

    void leave()
    {
        std::lock_guard lock(mutex);
        if (--inFlight == 0)
            condition.notify_all();
    }

    void deactivateAndWait()
    {
        std::unique_lock lock(mutex);
        active = false;
        condition.wait(lock, [this] { return inFlight == 0; });
    }

    QPointer<DecartLiveKitSession> guard;

private:
    std::mutex mutex;
    std::condition_variable condition;
    size_t inFlight = 0;
    bool active = true;
};

struct DecartLiveKitSession::DriverHolder {
    explicit DriverHolder(std::shared_ptr<DecartDriver> value)
        : driver(std::move(value))
    {
    }

    std::shared_ptr<DecartDriver> driver;
    std::atomic<bool> disconnectStarted{false};
};

struct DecartLiveKitSession::ThreadState {
    explicit ThreadState(std::shared_ptr<CallbackLifetime> lifetime)
        : callbackLifetime(std::move(lifetime))
    {
    }

    std::shared_ptr<CallbackLifetime> callbackLifetime;
    std::atomic<bool> connected{false};
    std::atomic<bool> running{false};
    std::atomic<bool> callbackActive{false};
    std::atomic<bool> generating{false};
    std::atomic<double> generationSeconds{0.0};
    std::atomic<quint64> generation{0};
    std::atomic<bool> shuttingDown{false};
    std::atomic<quint64> completedPromptRevision{0};
    std::atomic<quint64> completedImageRevision{0};

    std::mutex driverMutex;
    std::shared_ptr<DriverHolder> driver;
    quint64 driverGeneration = 0;

    std::mutex jobMutex;
    std::condition_variable jobCondition;
    std::deque<QueuedJob> jobs;
    std::deque<OutboundJob> outboundJobs;
    bool workerStarted = false;
    bool workerStop = false;

    std::mutex captureMutex;
    std::condition_variable captureCondition;
    QVideoFrame captureFrame;
    quint64 captureFrameGeneration = 0;
    quint64 captureGeneration = 0;
    bool captureStop = false;
    bool captureRunning = false;
};

DecartLiveKitSession::DecartLiveKitSession(QObject *parent)
    : QObject(parent)
    , m_callbackLifetime(std::make_shared<CallbackLifetime>(this))
    , m_threadState(std::make_shared<ThreadState>(m_callbackLifetime))
#ifdef OMEGAMORPH_WITH_DECART
    , m_factory(makeDecartCppDriver)
#endif
    , m_sink(new QVideoSink(this))
{
}

DecartLiveKitSession::~DecartLiveKitSession()
{
    beginShutdown();
    // SDK closures may be retained by native reader threads or test drivers.
    // Drain callbacks that are already posting work, then make all retained
    // closures inert before QObject tears down the QPointer control block.
    m_callbackLifetime->deactivateAndWait();
    stop();
    const auto state = m_threadState;
    {
        std::lock_guard lock(state->jobMutex);
        state->workerStop = true;
    }
    state->jobCondition.notify_all();

    // A driver may be blocked in connect(), captureFrame(), or disconnect().
    // Its published holder is cancelled once, away from the GUI thread. The
    // detached workers own only ThreadState/DriverHolder and QPointer guards,
    // so they can finish after this QObject is gone without dereferencing it.
    disconnectDriver(takeDriver(state), true);
}

bool DecartLiveKitSession::isConnected() const
{
    return m_threadState->connected.load();
}

bool DecartLiveKitSession::isRunning() const
{
    return m_threadState->running.load();
}

bool DecartLiveKitSession::isGenerating() const
{
    return m_threadState->generating.load();
}

double DecartLiveKitSession::generationSeconds() const
{
    return m_threadState->generationSeconds.load();
}

void DecartLiveKitSession::beginShutdown()
{
    m_threadState->callbackActive.store(false);
    m_threadState->shuttingDown.store(true);
}

void DecartLiveKitSession::setDriverFactory(DriverFactory factory)
{
    std::lock_guard lock(m_factoryMutex);
    if (m_threadState->running.load() || m_threadState->shuttingDown.load())
        return;
    m_factory = std::move(factory);
}

void DecartLiveKitSession::addAuxSink(QVideoSink *sink)
{
    if (!sink)
        return;
    std::lock_guard lock(m_sinkMutex);
    m_auxSinks.erase(std::remove_if(m_auxSinks.begin(), m_auxSinks.end(),
                                    [](const QPointer<QVideoSink> &entry) { return entry.isNull(); }),
                     m_auxSinks.end());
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
    QPointer<DecartLiveKitSession> self(this);
    const auto state = m_threadState;
    if (state->shuttingDown.load() || state->running.load())
        return;
    if (m_config.credential.isEmpty() || m_config.baseUrl.isEmpty()) {
        setError(QStringLiteral("Realtime session credentials are missing"), QStringLiteral("missing_credentials"));
        return;
    }

    const quint64 generation = state->generation.fetch_add(1) + 1;
    state->callbackActive.store(true);
    requestCaptureStop(generation);
    DriverFactory factory;
    {
        std::lock_guard lock(m_factoryMutex);
        factory = m_factory;
    }
    {
        std::lock_guard lock(state->jobMutex);
        if (!state->workerStarted) {
            std::thread worker([state] { workerMain(state); });
            worker.detach();
            state->workerStarted = true;
        }
    }
    state->running.store(true);
    const DecartConnectConfig config = m_config;
    setState(QStringLiteral("connecting"), generation);
    if (!self || generation != state->generation.load() || state->shuttingDown.load())
        return;
    postLifecycle(generation, [state, generation, config, factory]() {
        if (generation == state->generation.load() && !state->shuttingDown.load())
            connectDriver(state, config, generation, factory);
    });
}

void DecartLiveKitSession::stop()
{
    QPointer<DecartLiveKitSession> self(this);
    const auto state = m_threadState;
    const quint64 generation = state->generation.fetch_add(1) + 1;
    state->callbackActive.store(false);
    state->running.store(false);
    state->connected.store(false);
    state->generating.store(false);
    requestCaptureStop(generation);
    clearPendingFrames(generation);
    setState(QStringLiteral("disconnected"), generation);
    if (!self)
        return;
    {
        std::lock_guard lock(state->jobMutex);
        if (!state->workerStarted)
            return; // no queued self-retaining stop job without a worker
    }
    postLifecycle(generation, [state, generation]() {
        // A delayed stop must never tear down a driver from a newer start.
        {
            std::lock_guard lock(state->driverMutex);
            if (state->driver && state->driverGeneration >= generation)
                return;
        }
        stopCapture(state);
        disconnectDriver(takeDriver(state), false);
    });
}

void DecartLiveKitSession::postLifecycle(quint64 generation, Job job)
{
    const auto state = m_threadState;
    {
        std::lock_guard lock(state->jobMutex);
        if (state->workerStop || generation != state->generation.load())
            return;

        // Only the newest lifecycle operation can be pending. Its connect path
        // disposes of any previous driver, so coalescing an older stop is safe.
        state->jobs.clear();
        state->jobs.push_back({std::move(job), generation});
        state->outboundJobs.erase(
            std::remove_if(state->outboundJobs.begin(), state->outboundJobs.end(),
                           [generation](const OutboundJob &outbound) {
                               return outbound.queued.generation <= generation;
                           }),
            state->outboundJobs.end());
    }
    state->jobCondition.notify_one();
}

void DecartLiveKitSession::postOutbound(OutboundKind kind, quint64 generation, Job job)
{
    const auto state = m_threadState;
    {
        std::lock_guard lock(state->jobMutex);
        if (state->workerStop || state->shuttingDown.load() || !state->callbackActive.load()
            || generation != state->generation.load())
            return;

        // Replacing and moving a command to the back preserves the order of the
        // latest requests. Image and clear-image requests supersede each other;
        // prompt state remains independent. At most two jobs can be pending.
        state->outboundJobs.erase(
            std::remove_if(state->outboundJobs.begin(), state->outboundJobs.end(),
                           [kind](const OutboundJob &outbound) {
                               return outbound.kind == kind
                                   || (kind == OutboundKind::SetImage
                                       && outbound.kind == OutboundKind::ClearImage)
                                   || (kind == OutboundKind::ClearImage
                                       && outbound.kind == OutboundKind::SetImage);
                           }),
            state->outboundJobs.end());
        state->outboundJobs.push_back({kind, {std::move(job), generation}});
    }
    state->jobCondition.notify_one();
}

void DecartLiveKitSession::workerMain(std::shared_ptr<ThreadState> state)
{
    for (;;) {
        QueuedJob job;
        {
            std::unique_lock lock(state->jobMutex);
            state->jobCondition.wait(lock, [&state] {
                return state->workerStop || !state->jobs.empty() || !state->outboundJobs.empty();
            });
            if (state->workerStop) {
                state->outboundJobs.clear();
                if (state->jobs.empty())
                    break;
            }
            if (!state->jobs.empty()) {
                job = std::move(state->jobs.front());
                state->jobs.pop_front();
            } else {
                job = std::move(state->outboundJobs.front().queued);
                state->outboundJobs.pop_front();
            }
        }
        try {
            job.callback();
        } catch (const std::exception &error) {
            reportError(state, QString::fromUtf8(error.what()), QStringLiteral("connection_failed"),
                        job.generation);
        } catch (...) {
            reportError(state, QStringLiteral("Unknown Decart driver error"),
                        QStringLiteral("connection_failed"), job.generation);
        }
    }
}

void DecartLiveKitSession::connectDriver(const std::shared_ptr<ThreadState> &state,
                                         const DecartConnectConfig &config, quint64 generation,
                                         const DriverFactory &factory)
{
    stopCapture(state);
    if (generation != state->generation.load() || !state->running.load()
        || state->shuttingDown.load())
        return;
    if (currentDriver(state, generation))
        return;
    disconnectDriver(takeDriver(state), false);
    if (!factory)
        throw std::runtime_error("Decart driver factory is not configured");
    auto transport = factory();
    if (!transport)
        throw std::runtime_error("Decart driver factory returned no driver");
    auto driver = std::make_shared<DriverHolder>(std::move(transport));
    {
        // Publish before connect(): teardown can cancel this exact in-flight
        // driver even while the worker is blocked in the SDK call.
        std::lock_guard lock(state->driverMutex);
        state->driver = driver;
        state->driverGeneration = generation;
    }
    if (generation != state->generation.load() || !state->running.load()
        || state->shuttingDown.load()) {
        takeDriver(state);
        disconnectDriver(driver, false);
        return;
    }

    auto connectFailed = std::make_shared<std::atomic<bool>>(false);
    auto connectionClosed = std::make_shared<std::atomic<bool>>(false);
    const auto lifetime = state->callbackLifetime;
    DecartDriverCallbacks callbacks;
    callbacks.onState = [state, lifetime, generation, connectionClosed](const QString &connectionState) {
        if (!state->callbackActive.load())
            return;
        connectionClosed->store(connectionState == QLatin1String("disconnected"));
        if (!lifetime->enter())
            return;
        const auto leave = qScopeGuard([&lifetime] { lifetime->leave(); });
        QPointer<DecartLiveKitSession> guard = lifetime->guard;
        if (!guard)
            return;
        QMetaObject::invokeMethod(guard, [guard, state, generation, connectionState]() {
            if (guard && generation == state->generation.load() && state->callbackActive.load()
                && state->running.load())
                guard->setState(connectionState, generation);
        }, Qt::QueuedConnection);
    };
    callbacks.onError = [state, lifetime, generation, connectFailed, connectionClosed](
                            const QString &message, const QString &code) {
        // The pinned SDK documents onError as non-fatal. Its recoverable track
        // subscription failure is WEBRTC_MEDIA_ERROR while still connected;
        // WEBRTC_SERVER_ERROR/WEBRTC_WEBSOCKET_ERROR are terminal, and a media
        // error following Disconnected is terminal as well.
        const bool mediaError = code.compare(QLatin1String("WEBRTC_MEDIA_ERROR"),
                                             Qt::CaseInsensitive) == 0;
        const bool terminal = connectionClosed->load() || !mediaError;
        if (terminal) {
            connectFailed->store(true);
            if (generation != state->generation.load() || !state->callbackActive.exchange(false))
                return;
        } else if (!state->callbackActive.load()) {
            return;
        }
        if (!lifetime->enter())
            return;
        const auto leave = qScopeGuard([&lifetime] { lifetime->leave(); });
        QPointer<DecartLiveKitSession> guard = lifetime->guard;
        if (!guard)
            return;
        QMetaObject::invokeMethod(guard, [guard, state, generation, message, code, terminal]() {
            if (guard && generation == state->generation.load()
                && (terminal || state->callbackActive.load()))
                guard->setError(message, code, generation, terminal);
        }, Qt::QueuedConnection);
    };
    callbacks.onSessionId = [state, lifetime, generation](const QString &sessionId) {
        if (!state->callbackActive.load() || !state->running.load() || !lifetime->enter())
            return;
        const auto leave = qScopeGuard([&lifetime] { lifetime->leave(); });
        QPointer<DecartLiveKitSession> guard = lifetime->guard;
        if (!guard)
            return;
        QMetaObject::invokeMethod(guard, [guard, state, generation, sessionId]() {
            if (!guard || generation != state->generation.load() || !state->callbackActive.load()
                || !state->running.load())
                return;
            guard->m_sessionId = sessionId;
            emit guard->sessionIdChanged();
        }, Qt::QueuedConnection);
    };
    callbacks.onFrame = [lifetime, generation](const QImage &image) {
        if (!lifetime->enter())
            return;
        const auto leave = qScopeGuard([&lifetime] { lifetime->leave(); });
        QPointer<DecartLiveKitSession> guard = lifetime->guard;
        if (guard)
            guard->deliverFrame(image, generation);
    };
    callbacks.onQueuePosition = [state, lifetime, generation](int position, int queueSize) {
        if (!state->callbackActive.load() || !state->running.load() || !lifetime->enter())
            return;
        const auto leave = qScopeGuard([&lifetime] { lifetime->leave(); });
        QPointer<DecartLiveKitSession> guard = lifetime->guard;
        if (!guard)
            return;
        QMetaObject::invokeMethod(guard, [guard, state, generation, position, queueSize]() {
            if (guard && generation == state->generation.load() && state->callbackActive.load()
                && state->running.load())
                emit guard->queuePositionChanged(position, queueSize);
        }, Qt::QueuedConnection);
    };
    callbacks.onGenerationStarted = [state, lifetime, generation]() {
        if (!state->callbackActive.load() || !state->running.load() || !lifetime->enter())
            return;
        const auto leave = qScopeGuard([&lifetime] { lifetime->leave(); });
        QPointer<DecartLiveKitSession> guard = lifetime->guard;
        if (!guard)
            return;
        QMetaObject::invokeMethod(guard, [guard, state, generation]() {
            if (guard && generation == state->generation.load() && state->callbackActive.load()
                && state->running.load())
                emit guard->generationStarted();
        }, Qt::QueuedConnection);
    };
    callbacks.onGenerationTick = [state, lifetime, generation](double seconds) {
        if (!state->callbackActive.load() || !state->running.load() || !lifetime->enter())
            return;
        const auto leave = qScopeGuard([&lifetime] { lifetime->leave(); });
        QPointer<DecartLiveKitSession> guard = lifetime->guard;
        if (!guard)
            return;
        QMetaObject::invokeMethod(guard, [guard, state, generation, seconds]() {
            if (!guard || generation != state->generation.load() || !state->callbackActive.load()
                || !state->running.load())
                return;
            guard->m_threadState->generationSeconds.store(seconds);
            guard->m_threadState->generating.store(true);
            emit guard->generationTick(seconds);
            if (!guard)
                return;
            emit guard->generationSecondsChanged();
            if (!guard)
                return;
            emit guard->generatingChanged();
        }, Qt::QueuedConnection);
    };
    callbacks.onGenerationEnded = [state, lifetime, generation](double seconds, const QString &reason) {
        if (!state->callbackActive.load() || !state->running.load() || !lifetime->enter())
            return;
        const auto leave = qScopeGuard([&lifetime] { lifetime->leave(); });
        QPointer<DecartLiveKitSession> guard = lifetime->guard;
        if (!guard)
            return;
        QMetaObject::invokeMethod(guard, [guard, state, generation, seconds, reason]() {
            if (!guard || generation != state->generation.load() || !state->callbackActive.load()
                || !state->running.load())
                return;
            guard->m_threadState->generationSeconds.store(seconds);
            guard->m_threadState->generating.store(false);
            emit guard->generationEnded(seconds, redactTransportError(reason, guard->m_config.credential));
            if (!guard)
                return;
            emit guard->generationSecondsChanged();
            if (!guard)
                return;
            emit guard->generatingChanged();
        }, Qt::QueuedConnection);
    };
    try {
        driver->driver->connect(config, callbacks);
    } catch (...) {
        takeDriver(state);
        disconnectDriver(driver, false);
        throw;
    }
    if (connectFailed->load() || generation != state->generation.load()
        || !state->running.load() || state->shuttingDown.load()) {
        takeDriver(state);
        disconnectDriver(driver, false);
        return;
    }
    startCapture(state, driver, generation);
}

void DecartLiveKitSession::connectToProxy(const QString &wsBaseUrl, const QString &token,
                                          const QString &model, const QString &tier,
                                          const QString &intentSessionId)
{
    QPointer<DecartLiveKitSession> self(this);
    const auto state = m_threadState;
    if (state->shuttingDown.load())
        return;
    const quint64 previousGeneration = state->generation.load();
    stop();
    if (!self)
        return;
    const quint64 lifecycle = previousGeneration + 1;
    if (state->generation.load() != lifecycle)
        return;
    DecartConnectConfig config = m_config;
    config.baseUrl = wsBaseUrl;
    const auto provider = m_tokenProvider;
    // An installed provider is the credential boundary: an empty rotation must
    // fail closed rather than sending the caller's user JWT or stale credential.
    config.credential = provider ? provider() : token;
    if (!self || state->generation.load() != lifecycle || state->shuttingDown.load())
        return;
    config.model = model;
    config.tier = tier;
    config.intentId = intentSessionId;
    config.prompt = m_pendingPrompt;
    config.image = m_pendingImage;
    config.enhance = m_pendingImage.isEmpty() ? m_pendingEnhance : m_pendingImageEnhance;
    if (model == QLatin1String("lucy-2.1")) {
        config.width = 1088;
        config.height = 624;
    } else if (model == QLatin1String("lucy-restyle-2") || model == QLatin1String("lucy-restyle-latest")) {
        config.width = 1280;
        config.height = 704;
    } else {
        config.width = 1280;
        config.height = 720;
    }
    config.fps = 30;
    if (lifecycle != state->generation.load() || state->shuttingDown.load())
        return;

    m_config = std::move(config);
    state->generationSeconds.store(0.0);
    m_promptRevision = ++m_revision;
    m_imageRevision = ++m_revision;
    state->completedPromptRevision.store(0);
    state->completedImageRevision.store(0);
    start();
}

void DecartLiveKitSession::disconnectFromProxy()
{
    QPointer<DecartLiveKitSession> self(this);
    const auto state = m_threadState;
    const quint64 previousGeneration = state->generation.load();
    stop();
    if (!self || state->generation.load() != previousGeneration + 1)
        return;
    m_config.baseUrl.clear();
    m_config.credential.clear();
    m_config.intentId.clear();
    m_sessionId.clear();
    state->generationSeconds.store(0.0);
    m_lastError.clear();
    emit sessionIdChanged();
    if (!self)
        return;
    emit generationSecondsChanged();
    if (!self)
        return;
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
    const auto state = m_threadState;
    if (state->shuttingDown.load())
        return;
    const bool previousEnhance = m_pendingImage.isEmpty() ? m_pendingEnhance : m_pendingImageEnhance;
    const bool unchanged = prompt == m_pendingPrompt && enhancePrompt == previousEnhance;
    if (!unchanged)
        m_promptRevision = ++m_revision;
    m_pendingPrompt = prompt;
    m_pendingEnhance = enhancePrompt;
    if (!m_pendingImage.isEmpty())
        m_pendingImageEnhance = enhancePrompt;
    // RealtimeSession::setPrompt preserves the active reference image.
    const quint64 revision = m_promptRevision;
    if (!state->connected.load()
        || (unchanged && state->completedPromptRevision.load() == revision))
        return;
    const quint64 generation = state->generation.load();
    QPointer<DecartLiveKitSession> guard(this);
    postOutbound(OutboundKind::Prompt, generation,
                 [state, guard, generation, revision, prompt, enhancePrompt]() {
        if (generation != state->generation.load() || !state->running.load())
            return;
        const auto driver = currentDriver(state, generation);
        if (!driver)
            return;
        try {
            driver->driver->setPrompt(prompt, enhancePrompt);
            state->completedPromptRevision.store(revision);
            QMetaObject::invokeMethod(guard, [guard, state, generation]() {
                if (guard && generation == state->generation.load())
                    emit guard->promptAck(true, {});
            }, Qt::QueuedConnection);
        } catch (const std::exception &error) {
            const QString message = QString::fromUtf8(error.what());
            QMetaObject::invokeMethod(guard, [guard, state, generation, message]() {
                if (guard && generation == state->generation.load())
                    emit guard->promptAck(false, redactTransportError(message, guard->m_config.credential));
            }, Qt::QueuedConnection);
        }
    });
}

void DecartLiveKitSession::sendSetImage(const QString &base64Image, const QString &prompt,
                                        bool enhancePrompt)
{
    const auto state = m_threadState;
    if (state->shuttingDown.load())
        return;
    if (base64Image.size() > 6 * 1024 * 1024) {
        setError(QStringLiteral("Reference image too large — not sent"), QStringLiteral("outbound_backpressure"));
        return;
    }
    const bool preservePrompt = prompt.isEmpty();
    const QString nextPrompt = preservePrompt ? m_pendingPrompt : prompt;
    const bool previousEnhance = m_pendingImage.isEmpty() ? m_pendingEnhance : m_pendingImageEnhance;
    const bool nextEnhance = preservePrompt ? previousEnhance : enhancePrompt;
    const bool promptUnchanged = nextPrompt == m_pendingPrompt && nextEnhance == previousEnhance;
    const bool unchanged = base64Image == m_pendingImage && promptUnchanged;
    if (!promptUnchanged)
        m_promptRevision = ++m_revision;
    if (!unchanged)
        m_imageRevision = ++m_revision;
    m_pendingImage = base64Image;
    m_pendingPrompt = nextPrompt;
    m_pendingEnhance = nextEnhance;
    m_pendingImageEnhance = nextEnhance;
    const quint64 promptRevision = m_promptRevision;
    const quint64 imageRevision = m_imageRevision;
    if (!state->connected.load()
        || (unchanged && state->completedImageRevision.load() == imageRevision))
        return;
    const quint64 generation = state->generation.load();
    QPointer<DecartLiveKitSession> guard(this);
    postOutbound(OutboundKind::SetImage, generation,
                 [state, guard, generation, promptRevision, imageRevision, base64Image, prompt,
                  enhancePrompt]() {
        if (generation != state->generation.load() || !state->running.load())
            return;
        const auto driver = currentDriver(state, generation);
        if (!driver)
            return;
        try {
            driver->driver->setImage(base64Image, prompt, enhancePrompt);
            state->completedPromptRevision.store(promptRevision);
            state->completedImageRevision.store(imageRevision);
            QMetaObject::invokeMethod(guard, [guard, state, generation]() {
                if (guard && generation == state->generation.load())
                    emit guard->setImageAck(true, {});
            }, Qt::QueuedConnection);
        } catch (const std::exception &error) {
            const QString message = QString::fromUtf8(error.what());
            QMetaObject::invokeMethod(guard, [guard, state, generation, message]() {
                if (guard && generation == state->generation.load())
                    emit guard->setImageAck(false, redactTransportError(message, guard->m_config.credential));
            }, Qt::QueuedConnection);
        }
    });
}

void DecartLiveKitSession::sendClearImage()
{
    const auto state = m_threadState;
    if (state->shuttingDown.load())
        return;
    if (!m_pendingImage.isEmpty())
        m_pendingEnhance = m_pendingImageEnhance;
    m_pendingImage.clear();
    m_pendingImageEnhance = m_pendingEnhance;
    m_imageRevision = ++m_revision;
    // RealtimeSession::setImage(std::nullopt) clears only the image, not the
    // active prompt or its enhance option.
    state->completedImageRevision.store(0);
    if (!state->connected.load())
        return;
    const quint64 generation = state->generation.load();
    const quint64 revision = m_imageRevision;
    QPointer<DecartLiveKitSession> guard(this);
    postOutbound(OutboundKind::ClearImage, generation,
                 [state, guard, generation, revision]() {
        if (generation != state->generation.load() || !state->running.load())
            return;
        const auto driver = currentDriver(state, generation);
        if (!driver)
            return;
        try {
            driver->driver->clearImage();
            state->completedImageRevision.store(revision);
            QMetaObject::invokeMethod(guard, [guard, state, generation]() {
                if (guard && generation == state->generation.load())
                    emit guard->setImageAck(true, {});
            }, Qt::QueuedConnection);
        } catch (const std::exception &error) {
            const QString message = QString::fromUtf8(error.what());
            QMetaObject::invokeMethod(guard, [guard, state, generation, message]() {
                if (guard && generation == state->generation.load())
                    emit guard->setImageAck(false, redactTransportError(message, guard->m_config.credential));
            }, Qt::QueuedConnection);
        }
    });
}

void DecartLiveKitSession::pushFrame(const QVideoFrame &frame)
{
    const auto state = m_threadState;
    const quint64 generation = state->generation.load();
    if (state->shuttingDown.load() || !state->running.load() || !state->callbackActive.load())
        return;
    {
        std::lock_guard lock(state->captureMutex);
        // Recheck under the mailbox lock: stop() may have invalidated and
        // cleared the previous generation after the first cheap check.
        if (state->shuttingDown.load() || !state->running.load() || !state->callbackActive.load()
            || generation != state->generation.load())
            return;
        state->captureFrame = frame;
        state->captureFrameGeneration = generation;
    }
    state->captureCondition.notify_all();
}

void DecartLiveKitSession::startCapture(const std::shared_ptr<ThreadState> &state,
                                        const std::shared_ptr<DriverHolder> &driver,
                                        quint64 generation)
{
    if (!driver)
        return;
    stopCapture(state);
    {
        std::lock_guard lock(state->captureMutex);
        if (generation != state->generation.load() || !state->running.load()
            || state->shuttingDown.load())
            return;
        if (state->captureFrameGeneration != generation) {
            state->captureFrame = QVideoFrame();
            state->captureFrameGeneration = generation;
        }
        state->captureGeneration = generation;
        state->captureStop = false;
        state->captureRunning = true;
    }
    try {
        std::thread capture([state, driver, generation] { captureMain(state, driver, generation); });
        capture.detach();
    } catch (...) {
        {
            std::lock_guard lock(state->captureMutex);
            state->captureRunning = false;
        }
        state->captureCondition.notify_all();
        throw;
    }
}

void DecartLiveKitSession::captureMain(std::shared_ptr<ThreadState> state,
                                       std::shared_ptr<DriverHolder> driver, quint64 generation)
{
    const auto finished = qScopeGuard([&state] {
        {
            std::lock_guard lock(state->captureMutex);
            state->captureRunning = false;
        }
        state->captureCondition.notify_all();
    });
    const auto interval = std::chrono::duration_cast<std::chrono::steady_clock::duration>(
        std::chrono::microseconds(1000000 / 30));
    auto nextCapture = std::chrono::steady_clock::now();
    QString captureError;
    try {
        for (;;) {
            QVideoFrame frame;
            {
                std::unique_lock lock(state->captureMutex);
                const auto stopped = [&state, generation] {
                    return state->captureStop || generation != state->generation.load()
                        || !state->running.load() || state->shuttingDown.load();
                };
                if (state->captureCondition.wait_until(lock, nextCapture, stopped) || stopped())
                    break;
                if (state->captureFrameGeneration == generation) {
                    frame = state->captureFrame;
                } else {
                    state->captureFrame = QVideoFrame();
                    frame = QVideoFrame();
                }
            }
            if (generation != state->generation.load() || !state->running.load()
                || state->shuttingDown.load())
                break;
            const QImage image = frame.toImage();
            if (generation != state->generation.load() || !state->running.load()
                || state->shuttingDown.load())
                break;
            if (!image.isNull())
                driver->driver->captureFrame(image);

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
        requestCaptureStop(state, generation + 1);
        reportError(state, captureError, QStringLiteral("capture_failed"), generation);
    }
}

void DecartLiveKitSession::requestCaptureStop(quint64 generation)
{
    requestCaptureStop(m_threadState, generation);
}

void DecartLiveKitSession::requestCaptureStop(const std::shared_ptr<ThreadState> &state,
                                              quint64 generation)
{
    {
        std::lock_guard lock(state->captureMutex);
        if (generation != 0 && state->captureGeneration >= generation)
            return;
        state->captureStop = true;
    }
    state->captureCondition.notify_all();
}

void DecartLiveKitSession::stopCapture(const std::shared_ptr<ThreadState> &state)
{
    requestCaptureStop(state, 0);
    std::unique_lock lock(state->captureMutex);
    state->captureCondition.wait(lock, [&state] { return !state->captureRunning; });
}

std::shared_ptr<DecartLiveKitSession::DriverHolder> DecartLiveKitSession::currentDriver(
    const std::shared_ptr<ThreadState> &state, quint64 generation)
{
    std::lock_guard lock(state->driverMutex);
    if (!state->driver || (generation != 0 && state->driverGeneration != generation)
        || state->driver->disconnectStarted.load())
        return {};
    return state->driver;
}

std::shared_ptr<DecartLiveKitSession::DriverHolder> DecartLiveKitSession::takeDriver(
    const std::shared_ptr<ThreadState> &state)
{
    std::lock_guard lock(state->driverMutex);
    auto driver = std::move(state->driver);
    state->driver.reset();
    state->driverGeneration = 0;
    return driver;
}

void DecartLiveKitSession::disconnectDriver(const std::shared_ptr<DriverHolder> &driver,
                                            bool asynchronous)
{
    if (!driver || driver->disconnectStarted.exchange(true))
        return;
    const auto transport = driver->driver;
    if (!transport)
        return;
    if (!asynchronous) {
        transport->disconnect();
        return;
    }
    std::thread([transport] {
        try {
            transport->disconnect();
        } catch (...) {
            // Teardown cannot surface a new error on a destroyed session.
        }
    }).detach();
}

void DecartLiveKitSession::reportError(const std::shared_ptr<ThreadState> &state,
                                       const QString &message, const QString &code,
                                       quint64 generation)
{
    if (generation != state->generation.load())
        return;
    state->callbackActive.store(false);
    const auto lifetime = state->callbackLifetime;
    if (!lifetime->enter())
        return;
    const auto leave = qScopeGuard([&lifetime] { lifetime->leave(); });
    QPointer<DecartLiveKitSession> guard = lifetime->guard;
    if (!guard)
        return;
    QMetaObject::invokeMethod(guard, [guard, state, generation, message, code]() {
        if (guard && generation == state->generation.load())
            guard->setError(message, code, generation);
    }, Qt::QueuedConnection);
}

void DecartLiveKitSession::deliverFrame(const QImage &image, quint64 generation)
{
    const auto state = m_threadState;
    if (image.isNull() || generation != state->generation.load() || !state->callbackActive.load()
        || !state->running.load())
        return;
    const QByteArray digest = remoteFrameDigest(image);
    {
        std::lock_guard lock(m_remoteFrameMutex);
        if (generation != state->generation.load() || generation < m_remoteFrameGeneration
            || !state->callbackActive.load() || !state->running.load())
            return;
        if (generation > m_remoteFrameGeneration) {
            m_remoteFrameDigest.clear();
            m_pendingRemoteFrameDigest.clear();
            m_remoteFramePending = false;
        }
        if (m_remoteFramePending && digest == m_pendingRemoteFrameDigest)
            return;
        // An older duplicate can arrive after a newer frame is pending. It is
        // already represented by the last delivered digest and must not cancel
        // that newer latest-wins update.
        if (!m_remoteFrameDigest.isEmpty() && digest == m_remoteFrameDigest)
            return;
        m_remoteFrame = image;
        m_pendingRemoteFrameDigest = digest;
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
    QPointer<DecartLiveKitSession> guard(this);
    const auto state = m_threadState;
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
        m_remoteFrameDigest = m_pendingRemoteFrameDigest;
        m_pendingRemoteFrameDigest.clear();
        generation = m_remoteFrameGeneration;
        m_remoteFramePending = false;
        // Keep the queue marked active across external sink callbacks. A frame
        // submitted reentrantly is delivered by one trailing flush, never by a
        // nested flush that could reverse main/auxiliary sink ordering.
    }

    // Every exit after an external callback must release or trail the mailbox.
    // Otherwise a reentrant stop/reconnect could leave the next generation
    // waiting on a queue flag owned by this stale flush.
    const auto finalize = qScopeGuard([guard]() {
        if (!guard)
            return;
        bool queueTrailingFlush = false;
        {
            std::lock_guard lock(guard->m_remoteFrameMutex);
            queueTrailingFlush = guard->m_remoteFramePending;
            if (!queueTrailingFlush)
                guard->m_remoteFrameQueued = false;
        }
        if (queueTrailingFlush) {
            QMetaObject::invokeMethod(guard, [guard]() {
                if (guard)
                    guard->flushRemoteFrame();
            }, Qt::QueuedConnection);
        }
    });
    const auto valid = [&guard, &state, generation] {
        return guard && generation == state->generation.load() && state->callbackActive.load()
            && state->running.load();
    };
    if (!valid())
        return;

    const QVideoFrame frame(image);
    QPointer<QVideoSink> mainSink = m_sink;
    if (mainSink)
        mainSink->setVideoFrame(frame);
    if (!valid())
        return;

    QList<QPointer<QVideoSink>> sinks;
    {
        std::lock_guard lock(m_sinkMutex);
        m_auxSinks.erase(std::remove_if(m_auxSinks.begin(), m_auxSinks.end(),
                                        [](const QPointer<QVideoSink> &entry) {
                                            return entry.isNull();
                                        }),
                         m_auxSinks.end());
        sinks = m_auxSinks;
    }
    // Sink notifications can synchronously add/remove/destroy sinks, stop or
    // reconnect the session, or destroy the session itself. Never hold the list
    // mutex across external callbacks, and never continue an old generation's
    // fanout after such a lifecycle transition.
    for (const auto &sink : sinks) {
        if (sink)
            sink->setVideoFrame(frame);
        if (!valid())
            return;
    }
    if (!valid())
        return;
    emit frameReady(image);
}

void DecartLiveKitSession::clearPendingFrames(quint64 generation)
{
    const auto state = m_threadState;
    {
        std::lock_guard lock(state->captureMutex);
        state->captureFrame = QVideoFrame();
        state->captureFrameGeneration = generation;
    }
    {
        std::lock_guard lock(m_remoteFrameMutex);
        m_remoteFrame = QImage();
        m_remoteFrameDigest.clear();
        m_pendingRemoteFrameDigest.clear();
        m_remoteFrameGeneration = generation;
        m_remoteFramePending = false;
    }
}

void DecartLiveKitSession::setState(const QString &state, quint64 generation)
{
    QPointer<DecartLiveKitSession> self(this);
    const auto threadState = m_threadState;
    const auto valid = [&self, &threadState, generation] {
        return self && (generation == 0 || generation == threadState->generation.load());
    };
    if (!valid())
        return;
    if (state == QLatin1String("disconnected")) {
        requestCaptureStop(generation == 0 ? 0 : generation + 1);
        clearPendingFrames(generation == 0 ? threadState->generation.load() : generation);
    }
    if (threadState->shuttingDown.load()) {
        m_state = state;
        threadState->connected.store(false);
        threadState->generating.store(false);
        threadState->running.store(false);
        return;
    }
    m_state = state;
    threadState->connected.store(state == QLatin1String("connected")
                                 || state == QLatin1String("generating"));
    threadState->generating.store(state == QLatin1String("generating"));
    threadState->running.store(state != QLatin1String("disconnected"));
    emit connectedChanged();
    if (!valid())
        return;
    emit runningChanged();
    if (!valid())
        return;
    emit generatingChanged();
    if (!valid())
        return;
    emit connectionStateChanged();
    if (valid() && state == QLatin1String("reconnecting"))
        emit reconnecting(0);
}

void DecartLiveKitSession::setError(const QString &message, const QString &code,
                                    quint64 generation, bool terminal)
{
    QPointer<DecartLiveKitSession> self(this);
    const auto threadState = m_threadState;
    const quint64 actualGeneration = threadState->generation.load();
    const auto valid = [&self, &threadState, generation, actualGeneration] {
        const quint64 expected = generation == 0 ? actualGeneration : generation;
        return self && expected == threadState->generation.load();
    };
    if (!valid())
        return;
    const QString safeMessage = redactTransportError(message, m_config.credential);
    if (!terminal && !threadState->shuttingDown.load()) {
        // ConnectOptions::onError also reports recoverable media subscription
        // failures. Surface those without stopping capture or tearing down the
        // otherwise healthy SDK session.
        m_lastError = safeMessage;
        emit errorOccurred(safeMessage, code);
        return;
    }

    threadState->callbackActive.store(false);
    requestCaptureStop(generation == 0 ? 0 : generation + 1);
    clearPendingFrames(actualGeneration);
    if (threadState->shuttingDown.load()) {
        m_lastError = safeMessage;
        threadState->connected.store(false);
        threadState->generating.store(false);
        threadState->running.store(false);
        m_state = QStringLiteral("disconnected");
        return;
    }
    m_lastError = safeMessage;
    threadState->connected.store(false);
    threadState->generating.store(false);
    threadState->running.store(false);
    m_state = QStringLiteral("disconnected");

    bool workerAvailable = false;
    {
        std::lock_guard lock(threadState->jobMutex);
        workerAvailable = threadState->workerStarted && !threadState->workerStop;
    }
    if (workerAvailable) {
        postLifecycle(actualGeneration, [threadState, actualGeneration]() {
            if (actualGeneration != threadState->generation.load())
                return;
            stopCapture(threadState);
            disconnectDriver(takeDriver(threadState), false);
        });
    }

    emit errorOccurred(safeMessage, code);
    if (!valid())
        return;
    emit connectedChanged();
    if (!valid())
        return;
    emit runningChanged();
    if (!valid())
        return;
    emit generatingChanged();
    if (!valid())
        return;
    emit connectionStateChanged();
}
