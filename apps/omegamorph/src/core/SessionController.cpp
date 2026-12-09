#include "SessionController.h"

#include "MediaController.h"
#include "../models/ModelRegistry.h"
#include "../services/ApiClient.h"
#include "../services/RealtimeSignaling.h"

#include <QDateTime>
#include <QHostAddress>
#include <QRandomGenerator>
#include <QScopeGuard>
#include <QUrl>

#include <cmath>
#include <utility>

namespace {

bool isLoopbackHost(const QString &host)
{
    return host.compare(QStringLiteral("localhost"), Qt::CaseInsensitive) == 0
        || QHostAddress(host).isLoopback();
}

bool sameOriginHost(const QString &left, const QString &right)
{
    const QString first = left.trimmed().toLower();
    const QString second = right.trimmed().toLower();
    if (first == second)
        return true;
    return isLoopbackHost(first) && isLoopbackHost(second);
}

int effectivePort(const QUrl &url, int defaultPort)
{
    const int port = url.port(-1);
    return port < 0 ? defaultPort : port;
}

bool realtimeOriginTrusted(const QString &apiOrigin, const QString &realtimeUrl)
{
    const QUrl api(apiOrigin.trimmed(), QUrl::StrictMode);
    const QUrl realtime(realtimeUrl.trimmed(), QUrl::StrictMode);
    if (!api.isValid() || api.host().isEmpty() || !realtime.isValid()
        || realtime.host().isEmpty())
        return false;
    const bool apiLoopback = isLoopbackHost(api.host());
    const QString apiScheme = api.scheme().toLower();
    const bool secure = apiScheme == QLatin1String("https");
    if (!secure && !(apiLoopback && apiScheme == QLatin1String("http")))
        return false;
    if (realtime.scheme().toLower() != (secure ? QLatin1String("wss") : QLatin1String("ws")))
        return false;
    if (!sameOriginHost(api.host(), realtime.host()))
        return false;
    const int apiPort = secure ? 443 : 80;
    return effectivePort(api, apiPort) == effectivePort(realtime, apiPort);
}

QDateTime handshakeExpiryFrom(const QVariant &value)
{
    const QString text = value.toString().trimmed();
    if (text.isEmpty())
        return {};
    return QDateTime::fromString(text, Qt::ISODate);
}

ModelSpeed realtimeSpeed(bool fastHd)
{
    return fastHd ? ModelSpeed::Fast : ModelSpeed::Standard;
}

const ModelVersion *resolveRealtimeSelection(const QString &modelId, bool fastHd,
                                             const QVariantMap &bootstrap)
{
    return ModelRegistry::resolveRealtimeVersion(
        QStringView{modelId}, realtimeSpeed(fastHd), ModelResolution::Hd720, bootstrap);
}

QString normalizedRealtimeUrl(const QString &value)
{
    QUrl url(value.trimmed(), QUrl::StrictMode);
    if (url.scheme() == QLatin1String("https"))
        url.setScheme(QStringLiteral("wss"));
    else if (url.scheme() == QLatin1String("http"))
        url.setScheme(QStringLiteral("ws"));
    if (!url.isValid() || url.host().isEmpty() || !url.userInfo().isEmpty())
        return {};
    if (url.scheme() != QLatin1String("ws") && url.scheme() != QLatin1String("wss"))
        return {};
    // A non-loopback ws:// origin is syntactically valid here so the caller's
    // origin-trust check can reject it distinctly rather than as a parse error.
    // Preserve the backend-issued origin and proxy path. The Decart SDK appends
    // /v1/stream itself; query and fragment are not part of its base URL.
    url.setQuery(QString());
    url.setFragment(QString());
    return url.toString();
}

}

SessionController::SessionController(ApiClient *api, RealtimeSignaling *signaling,
                                     MediaController *media, QObject *parent)
    : QObject(parent)
    , m_api(api)
    , m_signaling(signaling)
    , m_media(media)
{
    if (m_media && m_signaling)
        m_media->setRealtimeSession(m_signaling);
    configureTimers();
    wireServices();
}

SessionController::~SessionController()
{
    cleanup(QStringLiteral("shutdown"));
}

void SessionController::configureTimers()
{
    m_reconnectTimer.setSingleShot(true);
    connect(&m_reconnectTimer, &QTimer::timeout, this, [this]() {
        requestCredentialRotation();
    });

    m_firstFrameTimer.setSingleShot(true);
    m_firstFrameTimer.setInterval(kFirstFrameTimeoutMs);
    connect(&m_firstFrameTimer, &QTimer::timeout,
            this, &SessionController::onFirstFrameTimeout);

    m_framesChangedTimer.setSingleShot(true);
    m_framesChangedTimer.setInterval(kFramesChangedIntervalMs);
    connect(&m_framesChangedTimer, &QTimer::timeout, this, [this]() {
        if (m_framesReceived == m_notifiedFramesReceived)
            return;
        m_notifiedFramesReceived = m_framesReceived;
        emit framesChanged();
    });

    m_connectTimer.setSingleShot(true);
    m_connectTimer.setInterval(kConnectTimeoutMs);
    connect(&m_connectTimer, &QTimer::timeout,
            this, &SessionController::onConnectTimeout);

    m_handshakeTimer.setSingleShot(true);
    connect(&m_handshakeTimer, &QTimer::timeout,
            this, &SessionController::onHandshakeRotationTimeout);

    m_idleTimer.setInterval(1000);
    m_promptTimer.setSingleShot(true);
    m_promptTimer.setInterval(kPromptDebounceMs);
    connect(&m_promptTimer, &QTimer::timeout, this, [this]() {
        if (m_active && !m_applicationSuspended)
            commitPrompt();
    });

    connect(&m_idleTimer, &QTimer::timeout, this, [this]() {
        if (!m_active || !m_idleConfirmationOpen || m_applicationSuspended) {
            m_idleTimer.stop();
            return;
        }
        const int remaining = qMax(0, m_idleSecondsRemaining - 1);
        setIdleConfirmation(true, remaining);
        if (remaining != 0)
            return;
        const quint64 lifecycle = m_lifecycle;
        QPointer<SessionController> guarded(this);
        emit idleTimedOut();
        if (!guarded)
            return;
        if (m_active && m_lifecycle == lifecycle && m_idleConfirmationOpen
            && !m_applicationSuspended) {
            stopSession(QStringLiteral("idle"));
        } else if (m_lifecycle == lifecycle && m_idleConfirmationOpen) {
            setIdleConfirmation(false);
        }
    });
}

void SessionController::wireServices()
{
    if (m_api) {
        connect(m_api, &ApiClient::requestFinished,
                this, &SessionController::onRequestFinished);
        connect(m_api, &QObject::destroyed, this, [this]() {
            m_api.clear();
            onServiceDestroyed();
        });
    }
    if (m_media) {
        connect(m_media, &QObject::destroyed, this, [this]() {
            m_media.clear();
            onServiceDestroyed();
        });
    }
    if (!m_signaling)
        return;

    connect(m_signaling, &QObject::destroyed, this, [this]() {
        m_signaling.clear();
        onServiceDestroyed();
    });
    m_signaling->setAutoReconnect(false);
    connect(m_signaling, &RealtimeSignaling::connectedChanged,
            this, &SessionController::onSignalingConnectedChanged);
    connect(m_signaling, &RealtimeSignaling::errorOccurred,
            this, &SessionController::onSignalingError);
    connect(m_signaling, &RealtimeSignaling::generationStarted,
            this, &SessionController::onGenerationStarted);
    connect(m_signaling, &RealtimeSignaling::generationTick,
            this, &SessionController::onGenerationTick);
    connect(m_signaling, &RealtimeSignaling::generationEnded,
            this, &SessionController::onGenerationEnded);
    connect(m_signaling, &RealtimeSignaling::queuePositionChanged,
            this, &SessionController::onQueuePositionChanged);
    connect(m_signaling, &RealtimeSignaling::promptAck, this,
            [this](bool success, const QString &message) {
        if (!m_active || !m_signalingConnected || !m_answerReceived)
            return;
        if (success) {
            if (m_errorCode == QLatin1String("prompt_rejected"))
                clearErrorState();
            return;
        }
        const QString effectiveMessage = message.isEmpty()
            ? tr("The prompt was rejected") : message;
        setError(effectiveMessage, QStringLiteral("prompt_rejected"));
        emit commandRejected(QStringLiteral("prompt"), effectiveMessage);
        emit errorOccurred(effectiveMessage, m_errorCode);
    });
    connect(m_signaling, &RealtimeSignaling::setImageAck, this,
            [this](bool success, const QString &message) {
        if (!m_active || !m_signalingConnected || !m_answerReceived)
            return;
        if (success) {
            if (m_errorCode == QLatin1String("reference_rejected"))
                clearErrorState();
            return;
        }
        const QString effectiveMessage = message.isEmpty()
            ? tr("The reference image was rejected") : message;
        setError(effectiveMessage, QStringLiteral("reference_rejected"));
        emit commandRejected(QStringLiteral("set_image"), effectiveMessage);
        emit errorOccurred(effectiveMessage, m_errorCode);
    });
    connect(m_signaling, &RealtimeSignaling::reconnecting, this, [this](int delayMs) {
        if (!m_active || m_startPending || m_intentSessionId.isEmpty())
            return;
        const quint64 lifecycle = m_lifecycle;
        m_dialActive = false;
        setState(State::Reconnecting,
                 tr("Reconnecting in %1 seconds").arg(qMax(0, delayMs) / 1000));
        if (!m_active || m_lifecycle != lifecycle)
            return;
        scheduleReconnect();
    });
    connect(m_signaling, &RealtimeSignaling::sessionIdChanged, this, [this]() {
        const QString sessionId = m_signaling ? m_signaling->sessionId() : QString();
        if (!m_active && !sessionId.isEmpty())
            return;
        if (m_realtimeSessionId == sessionId)
            return;
        m_realtimeSessionId = sessionId;
        emit realtimeSessionIdChanged();
    });
    if (!m_media)
        return;

    connect(m_media, &MediaController::remoteFrameReady,
            this, [this](const QImage &) { notifyFirstFrame(); });
    connect(m_media, &MediaController::connectionStateChanged,
            this, &SessionController::onMediaConnectionChanged);
    connect(m_media, &MediaController::statsUpdated,
            this, &SessionController::onMediaStats);
    connect(m_media, &MediaController::stallDetected, this, [this]() {
        if (!m_active)
            return;
        const quint64 lifecycle = m_lifecycle;
        m_dialActive = false;
        m_answerReceived = false;
        m_targetsDirty = true;
        m_firstFrameTimer.stop();
        setState(State::Reconnecting, tr("Media stalled"));
        if (!m_active || m_lifecycle != lifecycle)
            return;
        scheduleReconnect();
    });
    connect(m_media, &MediaController::peerErrorOccurred, this,
            [this](const QString &message) {
        if (!m_active)
            return;
        const QString effectiveMessage = message.isEmpty()
            ? tr("The realtime media peer failed")
            : tr("The realtime media peer failed: %1").arg(message);
        const quint64 lifecycle = m_lifecycle;
        setError(effectiveMessage, QStringLiteral("peer_error"));
        if (!m_active || m_lifecycle != lifecycle)
            return;
        m_dialActive = false;
        m_answerReceived = false;
        m_targetsDirty = true;
        m_firstFrameTimer.stop();
        setState(State::Reconnecting, effectiveMessage);
        if (!m_active || m_lifecycle != lifecycle)
            return;
        scheduleReconnect();
    });
}

void SessionController::onServiceDestroyed()
{
    if (!m_active || m_cleaningUp)
        return;
    terminate(State::Error, tr("Realtime services are unavailable"),
              QStringLiteral("service_unavailable"), QStringLiteral("service_unavailable"));
}

QString SessionController::stateName() const
{
    return nameForState(m_state);
}

QString SessionController::nameForState(State state)
{
    switch (state) {
    case State::Idle:
        return QStringLiteral("idle");
    case State::Connecting:
        return QStringLiteral("connecting");
    case State::Connected:
        return QStringLiteral("connected");
    case State::Generating:
        return QStringLiteral("generating");
    case State::Reconnecting:
        return QStringLiteral("reconnecting");
    case State::InsufficientCredits:
        return QStringLiteral("insufficient_credits");
    case State::Error:
        return QStringLiteral("error");
    case State::Maintenance:
        return QStringLiteral("maintenance");
    }
    return QStringLiteral("idle");
}

void SessionController::setState(State state, const QString &statusText)
{
    const bool transitionChanged = m_state != state;
    QString nextStatus = statusText;
    if (nextStatus.isEmpty()) {
        if (!transitionChanged && !m_statusText.isEmpty()) {
            nextStatus = m_statusText;
        } else {
            switch (state) {
            case State::Idle:
                nextStatus = tr("Ready");
                break;
            case State::Connecting:
                nextStatus = tr("Connecting");
                break;
            case State::Connected:
                nextStatus = tr("Connected");
                break;
            case State::Generating:
                nextStatus = tr("Generating");
                break;
            case State::Reconnecting:
                nextStatus = tr("Reconnecting");
                break;
            case State::InsufficientCredits:
                nextStatus = tr("Insufficient credits");
                break;
            case State::Error:
                nextStatus = tr("Session error");
                break;
            case State::Maintenance:
                nextStatus = tr("Realtime generation is under maintenance");
                break;
            }
        }
    }

    const bool statusChanged = m_statusText != nextStatus;
    if (!transitionChanged && !statusChanged)
        return;
    m_state = state;
    m_statusText = nextStatus;
    if (transitionChanged)
        emit stateChanged();
    if (statusChanged)
        emit statusTextChanged();
}

void SessionController::setError(const QString &message, const QString &code)
{
    if (m_lastError == message && m_errorCode == code)
        return;
    m_lastError = message;
    m_errorCode = code;
    emit errorChanged();
}

void SessionController::clearErrorState()
{
    setError({}, {});
}

void SessionController::setReconnectAttempt(int attempt)
{
    if (m_reconnectAttempt == attempt)
        return;
    m_reconnectAttempt = attempt;
    emit reconnectAttemptChanged();
}

void SessionController::updateReconnectAvailability()
{
    const bool available = m_active && !m_cleaningUp && !m_startPending
        && !m_applicationSuspended && !m_intentSessionId.isEmpty();
    if (m_canReconnectNow == available)
        return;
    m_canReconnectNow = available;
    emit reconnectAvailabilityChanged();
}

void SessionController::setIdleConfirmation(bool open, int seconds)
{
    const int remaining = open ? qBound(0, seconds, kIdleTimeoutSeconds) : 0;
    if (m_idleConfirmationOpen == open && m_idleSecondsRemaining == remaining)
        return;
    m_idleConfirmationOpen = open;
    m_idleSecondsRemaining = remaining;
    if (!open)
        m_idleTimer.stop();
    emit idleConfirmationChanged();
}

void SessionController::setQueue(int position, int size)
{
    const int nextPosition = qMax(0, position);
    const int nextSize = qMax(0, size);
    if (m_queuePosition == nextPosition && m_queueSize == nextSize)
        return;
    m_queuePosition = nextPosition;
    m_queueSize = nextSize;
    emit queueChanged();
}

void SessionController::setGenerationSeconds(double seconds)
{
    if (!std::isfinite(seconds) || seconds < 0.0 || m_generationSeconds == seconds)
        return;
    m_generationSeconds = seconds;
    emit generationChanged();
}

void SessionController::resetTelemetry()
{
    m_framesChangedTimer.stop();
    setQueue(0, 0);
    setGenerationSeconds(0.0);
    const bool hadFrames = m_framesReceived > 0;
    m_framesReceived = 0;
    m_notifiedFramesReceived = 0;
    if (hadFrames) {
        emit framesChanged();
        emit firstFrameChanged();
    }
    if (m_roundTripTimeMs != -1.0 || m_connectionQuality != QLatin1String("unknown")) {
        m_roundTripTimeMs = -1.0;
        m_connectionQuality = QStringLiteral("unknown");
        emit statsChanged();
    }
}

void SessionController::clearError()
{
    if (m_active || m_cleaningUp)
        return;
    clearErrorState();
    setState(State::Idle, tr("Ready"));
}

void SessionController::setAccessToken(const QString &token)
{
    if (m_api) {
        if (token.isEmpty())
            m_api->clearBearerToken();
        else
            m_api->setBearerToken(token);
    }
}

void SessionController::setAvailableCredits(double credits)
{
    if (!std::isfinite(credits) || credits < 0.0)
        return;
    if (qFuzzyCompare(m_availableCredits, credits))
        return;
    m_availableCredits = credits;
    emit billingChanged();
}

void SessionController::setModel(const QString &model)
{
    if (m_active)
        return;
    const QString value = model.trimmed();
    if (value.isEmpty() || value.size() > 64 || m_model == value)
        return;
    m_model = value;
    emit modelChanged();
}

void SessionController::setCharacterId(const QString &characterId)
{
    const QString value = characterId.trimmed().left(64);
    if (m_characterId == value)
        return;
    m_characterId = value;
    m_targetsDirty = true;
    emit characterIdChanged();
    if (m_active)
        applyTargets();
}

void SessionController::setTier(const QString &tier)
{
    const QString value = tier.trimmed().toLower();
    if (value == QLatin1String("hd"))
        setFastHd(true);
    else if (value == QLatin1String("standard"))
        setFastHd(false);
}

void SessionController::setFastMode(bool enabled)
{
    setFastHd(enabled);
}

void SessionController::setFastHd(bool enabled)
{
    if (m_active || m_fastHd == enabled)
        return;
    m_fastHd = enabled;
    emit tierChanged();
}

void SessionController::setPrompt(const QString &prompt)
{
    if (prompt.size() > kMaxPromptCharacters) {
        const QString message = tr("Prompts are limited to %1 characters").arg(kMaxPromptCharacters);
        setError(message, QStringLiteral("prompt_too_long"));
        emit commandRejected(QStringLiteral("prompt"), message);
        emit errorOccurred(message, m_errorCode);
        return;
    }
    if (m_prompt == prompt)
        return;
    m_prompt = prompt;
    m_targetsDirty = true;
    if (m_errorCode == QLatin1String("prompt_too_long"))
        clearErrorState();
    emit promptChanged();
    if (m_active && m_referenceImage.isEmpty())
        m_promptTimer.start();
    else
        m_promptTimer.stop();
}

QString SessionController::normalizedReferenceImage(const QString &image)
{
    QString value = image.trimmed();
    if (!value.startsWith(QLatin1String("data:"), Qt::CaseInsensitive))
        return value;

    const int marker = value.indexOf(QLatin1String(";base64,"), 0, Qt::CaseInsensitive);
    if (marker < 0)
        return {};
    const QString mediaType = value.mid(5, marker - 5).toLower();
    if (mediaType != QLatin1String("image/png")
        && mediaType != QLatin1String("image/jpeg")
        && mediaType != QLatin1String("image/jpg")
        && mediaType != QLatin1String("image/webp"))
        return {};
    return value.mid(marker + 8);
}

void SessionController::setReferenceImage(const QString &base64Image)
{
    if (base64Image.trimmed().isEmpty()) {
        clearReferenceImage();
        return;
    }

    const QString value = normalizedReferenceImage(base64Image);
    bool valid = !value.isEmpty() && value.size() <= kMaxReferenceCharacters
        && value.size() % 4 == 0;
    int padding = 0;
    for (qsizetype i = 0; valid && i < value.size(); ++i) {
        const QChar c = value.at(i);
        const bool alphabet = (c >= QLatin1Char('A') && c <= QLatin1Char('Z'))
            || (c >= QLatin1Char('a') && c <= QLatin1Char('z'))
            || (c >= QLatin1Char('0') && c <= QLatin1Char('9'))
            || c == QLatin1Char('+') || c == QLatin1Char('/');
        if (alphabet && padding == 0)
            continue;
        if (c == QLatin1Char('=') && i >= value.size() - 2) {
            ++padding;
            continue;
        }
        valid = false;
    }
    if (!valid) {
        const QString message = value.size() > kMaxReferenceCharacters
            ? tr("The reference image is too large")
            : tr("The reference image must be bounded PNG, JPEG, or WebP base64 data");
        setError(message, QStringLiteral("invalid_reference"));
        emit commandRejected(QStringLiteral("set_image"), message);
        emit errorOccurred(message, m_errorCode);
        return;
    }
    if (m_referenceImage == value)
        return;

    m_promptTimer.stop();
    m_referenceImage = value;
    m_targetsDirty = true;
    if (m_errorCode == QLatin1String("invalid_reference"))
        clearErrorState();
    emit referenceImageChanged();
    if (m_active)
        applyTargets();
}

void SessionController::clearReferenceImage()
{
    m_promptTimer.stop();
    if (m_referenceImage.isEmpty())
        return;
    m_referenceImage.clear();
    m_targetsDirty = true;
    emit referenceImageChanged();
    if (m_active && m_signaling && m_signalingConnected && m_answerReceived) {
        m_signaling->sendClearImage();
        if (!m_prompt.trimmed().isEmpty())
            m_signaling->sendPrompt(m_prompt.trimmed(), m_enhancePrompt);
        m_targetsDirty = false;
    }
}

void SessionController::setEnhancePrompt(bool enabled)
{
    if (m_enhancePrompt == enabled)
        return;
    m_enhancePrompt = enabled;
    m_targetsDirty = true;
    emit enhancePromptChanged();
}

bool SessionController::commitPrompt()
{
    m_promptTimer.stop();
    if (!m_active || !m_signaling || !m_signalingConnected || !m_answerReceived)
        return false;
    const QString prompt = m_prompt.trimmed();
    if (prompt.isEmpty())
        return false;
    m_signaling->sendPrompt(prompt, m_enhancePrompt);
    m_targetsDirty = false;
    return true;
}

bool SessionController::commitPrompt(const QString &prompt)
{
    if (prompt.size() > kMaxPromptCharacters) {
        setPrompt(prompt);
        return false;
    }
    setPrompt(prompt);
    return commitPrompt();
}

bool SessionController::submitPrompt()
{
    return commitPrompt();
}

bool SessionController::submitPrompt(const QString &prompt)
{
    return commitPrompt(prompt);
}

void SessionController::applyTargets()
{
    if (m_targetsDirty)
        sendPromptNow();
}

bool SessionController::sendPromptNow()
{
    if (!m_active || !m_signaling || !m_signalingConnected)
        return false;
    if (!m_answerReceived) {
        m_targetsDirty = true;
        return false;
    }

    const QString prompt = m_prompt.trimmed();
    if (!m_referenceImage.isEmpty()) {
        m_signaling->sendSetImage(m_referenceImage, prompt, m_enhancePrompt);
        m_targetsDirty = false;
        return true;
    }
    if (prompt.isEmpty())
        return false;
    m_signaling->sendPrompt(prompt, m_enhancePrompt);
    m_targetsDirty = false;
    return true;
}

void SessionController::rejectRealtimeSelection(const QString &modelId, bool fastHd,
                                                const QString &reason)
{
    if (m_cleaningUp)
        return;
    const ModelValidationResult validation = ModelRegistry::validateRealtimeSelection(
        QStringView{modelId}, realtimeSpeed(fastHd), ModelResolution::Hd720, m_bootstrap);
    const QString message = validation.message.isEmpty()
        ? tr("The selected realtime model, resolution, or speed is unavailable")
        : validation.message;
    QString code;
    switch (validation.error) {
    case ModelValidationError::ModelNotAllowed:
    case ModelValidationError::NoModelsAllowed:
    case ModelValidationError::DefaultModelNotAllowed:
        code = QStringLiteral("model_not_allowed");
        break;
    case ModelValidationError::ResolutionUnsupported:
        code = QStringLiteral("resolution_unsupported");
        break;
    case ModelValidationError::SpeedUnsupported:
        code = QStringLiteral("speed_unsupported");
        break;
    default:
        code = QStringLiteral("invalid_model");
        break;
    }

    if (m_active) {
        terminate(State::Error, message, code, reason);
        return;
    }
    clearErrorState();
    setState(State::Idle, tr("Ready"));
    setError(message, code);
    setState(State::Error, message);
    emit errorOccurred(message, m_errorCode);
}

bool SessionController::start()
{
    return startSession();
}

bool SessionController::startSession(const QString &model, const QString &characterId,
                                     const QString &requestedTier)
{
    if (m_active || m_cleaningUp || m_starting)
        return false;

    QPointer<SessionController> guarded(this);
    m_starting = true;
    const auto startingGuard = qScopeGuard([guarded]() {
        if (guarded)
            guarded->m_starting = false;
    });

    const QString selectedModel = model.trimmed().isEmpty() ? m_model : model.trimmed();
    const QString selectedTier = requestedTier.trimmed().isEmpty()
        ? tier() : requestedTier.trimmed().toLower();
    if (selectedModel.isEmpty() || selectedModel.size() > 64) {
        const QString message = tr("A valid model must be selected");
        clearErrorState();
        setState(State::Idle, tr("Ready"));
        setError(message, QStringLiteral("invalid_model"));
        setState(State::Error, message);
        emit errorOccurred(message, m_errorCode);
        return false;
    }
    if (selectedTier != QLatin1String("standard") && selectedTier != QLatin1String("hd")) {
        const QString message = tr("The session tier must be standard or HD");
        clearErrorState();
        setState(State::Idle, tr("Ready"));
        setError(message, QStringLiteral("invalid_tier"));
        setState(State::Error, message);
        emit errorOccurred(message, m_errorCode);
        return false;
    }
    const bool hd = selectedTier == QLatin1String("hd");
    const ModelVersion *selectedVersion = resolveRealtimeSelection(selectedModel, hd, m_bootstrap);
    if (!selectedVersion) {
        rejectRealtimeSelection(selectedModel, hd, QStringLiteral("selection_rejected"));
        return false;
    }
    const QString canonicalModel = selectedVersion->id;
    if (!m_api || !m_signaling || !m_media) {
        const QString message = tr("Realtime services are unavailable");
        clearErrorState();
        setState(State::Idle, tr("Ready"));
        setError(message, QStringLiteral("service_unavailable"));
        setState(State::Error, message);
        emit errorOccurred(message, m_errorCode);
        return false;
    }

    if (m_model != canonicalModel) {
        m_model = canonicalModel;
        emit modelChanged();
    }
    if (!characterId.trimmed().isEmpty())
        setCharacterId(characterId);
    if (m_fastHd != hd) {
        m_fastHd = hd;
        emit tierChanged();
    }

    ++m_lifecycle;
    const quint64 lifecycle = m_lifecycle;
    clearErrorState();
    m_reconnectTimer.stop();
    stopHandshakeRotation();
    m_firstFrameTimer.stop();
    m_connectTimer.stop();
    setIdleConfirmation(false);
    resetTelemetry();
    m_intentSessionId.clear();
    m_realtimeSessionId.clear();
    m_realtimeUrl.clear();
    m_realtimeCredential.clear();
    m_startOperation = 0;
    m_startPending = false;
    m_reconnectOnResume = false;
    m_answerReceived = false;
    m_sessionAnnounced = false;
    m_targetsDirty = true;
    m_dialActive = false;
    m_signalingConnected = false;
    m_active = true;
    updateReconnectAvailability();
    setReconnectAttempt(0);
    setState(State::Connecting, tr("Creating realtime session"));
    emit sessionIdChanged();
    emit realtimeSessionIdChanged();
    emit connectedChanged();
    emit activeChanged();
    if (!m_active || m_lifecycle != lifecycle)
        return false;

    if (m_applicationSuspended) {
        m_reconnectOnResume = true;
        setState(State::Connecting, tr("The session will start when the application resumes"));
        return true;
    }
    if (!m_applicationActive) {
        requestIdleConfirmation();
        if (!m_active || m_lifecycle != lifecycle)
            return false;
    }
    return requestInitialCredential();
}

bool SessionController::requestInitialCredential()
{
    if (!m_active || m_applicationSuspended)
        return false;
    const quint64 lifecycle = m_lifecycle;
    if (!m_api || !m_signaling || !m_media) {
        terminate(State::Error, tr("Realtime services are unavailable"),
                  QStringLiteral("service_unavailable"), QStringLiteral("service_unavailable"));
        return false;
    }
    if (!m_intentSessionId.isEmpty() || m_startPending || m_dialActive)
        return false;

    const ModelVersion *selectedVersion = resolveRealtimeSelection(m_model, m_fastHd, m_bootstrap);
    if (!selectedVersion) {
        rejectRealtimeSelection(m_model, m_fastHd, QStringLiteral("selection_rejected"));
        return false;
    }
    if (m_model != selectedVersion->id) {
        m_model = selectedVersion->id;
        emit modelChanged();
        if (!m_active || m_lifecycle != lifecycle || m_applicationSuspended)
            return false;
    }

    m_startPending = true;
    m_answerReceived = false;
    m_targetsDirty = true;
    setState(State::Connecting, tr("Creating realtime session"));
    if (!m_active || m_lifecycle != lifecycle || m_applicationSuspended || !m_startPending)
        return false;
    m_startOperation = m_api->startStreamingSession(m_model, m_characterId, tier());
    if (m_startOperation == 0) {
        terminate(State::Error, tr("The session intent could not be created"),
                  QStringLiteral("intent_rejected"), QStringLiteral("intent_rejected"));
        return false;
    }
    m_connectTimer.start();
    return true;
}

void SessionController::cancelStartRequest()
{
    QPointer<SessionController> guarded(this);
    // Invalidate the old ticket before notifying observers. An observer may
    // immediately create its replacement, whose enqueue can complete the old
    // operation synchronously as stale.
    const quint64 operation = std::exchange(m_startOperation, quint64(0));
    m_startPending = false;
    updateReconnectAvailability();
    if (!guarded)
        return;
    if (operation != 0 && m_api)
        m_api->cancelOperation(operation);
}

void SessionController::endIntent(const QString &sessionId, const QString &reason)
{
    const QString id = sessionId.trimmed();
    if (id.isEmpty() || id.size() > 128 || m_endedIntentIds.contains(id))
        return;
    if (m_endedIntentIds.size() >= 32)
        m_endedIntentIds.erase(m_endedIntentIds.begin());
    m_endedIntentIds.insert(id);
    if (m_api)
        m_api->endStreamingSession(id, reason);
}

void SessionController::discardSupersededIntent(const ApiResult &result)
{
    if (!result.ok || !isSessionStartResult(result))
        return;
    const QString sessionId = result.data.value(QStringLiteral("session_id")).toString().trimmed();
    // A late rotation response carries the currently live intent. Its credential
    // is stale, but ending that intent would tear down the replacement dial.
    if (!sessionId.isEmpty() && (!m_active || sessionId != m_intentSessionId))
        endIntent(sessionId, QStringLiteral("superseded"));
}

bool SessionController::isSessionStartResult(const ApiResult &result)
{
    return result.path.endsWith(QLatin1String("/streaming/session-start"))
        || result.operation == QLatin1String("streaming.session-start")
        || result.operation == QLatin1String("streaming.session_start")
        || result.operation == QLatin1String("session-start")
        || result.operation == QLatin1String("startStreamingSession");
}

void SessionController::onRequestFinished(quint64 operationId, const ApiResult &result)
{
    if (operationId != m_startOperation || !m_startPending) {
        discardSupersededIntent(result);
        return;
    }

    QPointer<SessionController> guarded(this);
    const quint64 lifecycle = m_lifecycle;
    const QString expectedSessionId = m_intentSessionId;
    const QString expectedModel = m_model;
    const bool expectedFastHd = m_fastHd;
    const bool rotatingCredential = !expectedSessionId.isEmpty();
    m_startPending = false;
    m_startOperation = 0;
    const auto resultIsCurrent = [this, &guarded, lifecycle]() {
        return guarded && m_active && m_lifecycle == lifecycle
            && !m_startPending && m_startOperation == 0 && !m_dialActive;
    };
    updateReconnectAvailability();
    if (!resultIsCurrent()) {
        if (guarded)
            discardSupersededIntent(result);
        return;
    }
    if (!result.ok) {
        const QString message = !result.message.isEmpty()
            ? result.message
            : rotatingCredential ? tr("Realtime credentials could not be refreshed")
                                 : tr("The realtime session could not be created");
        if (isMaintenance(result.code, message)) {
            terminate(State::Maintenance, message, result.code, QStringLiteral("maintenance"));
        } else if (isTerminalError(result.code, message) || result.httpStatus == 429) {
            terminate(State::Error, message, result.code, QStringLiteral("intent_failed"));
        } else if (result.httpStatus == 402 || isInsufficientCredits(result.code, message)) {
            terminate(State::InsufficientCredits, message, result.code, QStringLiteral("credits"));
        } else if (rotatingCredential) {
            m_dialActive = false;
            m_answerReceived = false;
            m_targetsDirty = true;
            m_realtimeCredential.clear();
            setError(message, result.code.isEmpty() ? QStringLiteral("credential_refresh_failed")
                                                   : result.code);
            if (!resultIsCurrent())
                return;
            setState(State::Reconnecting, message);
            if (!resultIsCurrent())
                return;
            scheduleReconnect();
        } else {
            terminate(State::Error, message, result.code, QStringLiteral("intent_failed"));
        }
        return;
    }
    const QString sessionId = result.data.value(QStringLiteral("session_id")).toString().trimmed();
    QString suppliedRealtimeUrl = result.data.value(QStringLiteral("realtime_base_url")).toString();
    if (suppliedRealtimeUrl.isEmpty())
        suppliedRealtimeUrl = result.data.value(QStringLiteral("realtime_url")).toString();
    const QString realtimeUrl = normalizedRealtimeUrl(suppliedRealtimeUrl);
    const QString credential = result.data.value(QStringLiteral("api_key")).toString().trimmed();
    const QString resolvedModel = result.data.value(QStringLiteral("model")).toString().trimmed();
    const ModelVersion *resolvedVersion = resolvedModel.size() <= 64
        ? resolveRealtimeSelection(resolvedModel.isEmpty() ? expectedModel : resolvedModel,
                                   expectedFastHd, m_bootstrap)
        : nullptr;
    if (sessionId.isEmpty() || sessionId.size() > 128 || realtimeUrl.isEmpty()
        || credential.isEmpty() || credential.size() > 16384
        || (rotatingCredential && sessionId != expectedSessionId)
        || !resolvedVersion
        || (rotatingCredential && resolvedVersion->id != expectedModel)) {
        if (!sessionId.isEmpty() && sessionId.size() <= 128 && sessionId != expectedSessionId)
            endIntent(sessionId, QStringLiteral("invalid_intent"));
        terminate(State::Error, tr("The session intent returned an invalid response"),
                  QStringLiteral("invalid_response"), QStringLiteral("invalid_intent"));
        return;
    }
    // The backend reports no tier, so the selection is always resolved locally.
    // A realtime origin that is not the configured API origin must never be
    // dialed: a hostile or misconfigured backend would otherwise receive the
    // single-use handshake credential.
    if (!realtimeOriginTrusted(m_api ? m_api->baseUrl() : QString(), realtimeUrl)) {
        endIntent(sessionId, QStringLiteral("invalid_intent"));
        terminate(State::Error, tr("The realtime origin is not trusted"),
                  QStringLiteral("untrusted_realtime_url"), QStringLiteral("invalid_intent"));
        return;
    }

    const bool sessionIdChanged = m_intentSessionId != sessionId;
    m_intentSessionId = sessionId;
    m_realtimeUrl = realtimeUrl;
    m_realtimeCredential = credential;
    updateReconnectAvailability();
    if (!resultIsCurrent()) {
        discardSupersededIntent(result);
        return;
    }
    if (sessionIdChanged) {
        emit this->sessionIdChanged();
        if (!resultIsCurrent())
            return;
    }

    if (resolvedVersion->id != m_model) {
        m_model = resolvedVersion->id;
        emit modelChanged();
        if (!resultIsCurrent())
            return;
    }

    bool rateValid = false;
    const double rate = result.data.contains(QStringLiteral("credits_per_second"))
        ? result.data.value(QStringLiteral("credits_per_second")).toDouble(&rateValid) : 0.0;
    const QVariantMap credits = result.data.value(QStringLiteral("credits")).toMap();
    QVariant balanceValue;
    if (credits.contains(QStringLiteral("total")))
        balanceValue = credits.value(QStringLiteral("total"));
    else if (credits.contains(QStringLiteral("remaining")))
        balanceValue = credits.value(QStringLiteral("remaining"));
    else if (result.data.contains(QStringLiteral("available_credits")))
        balanceValue = result.data.value(QStringLiteral("available_credits"));
    bool balanceValid = false;
    const double balance = balanceValue.isValid() ? balanceValue.toDouble(&balanceValid) : 0.0;
    rateValid = rateValid && std::isfinite(rate) && rate >= 0.0;
    balanceValid = balanceValid && std::isfinite(balance) && balance >= 0.0;
    const bool rateChanged = rateValid && m_creditsPerSecond != rate;
    const bool balanceChanged = balanceValid && m_availableCredits != balance;
    if (rateChanged)
        m_creditsPerSecond = rate;
    if (balanceChanged)
        m_availableCredits = balance;
    if (rateChanged || balanceChanged) {
        emit billingChanged();
        if (!resultIsCurrent())
            return;
    }

    if (m_applicationSuspended) {
        m_dialActive = false;
        m_reconnectOnResume = true;
        m_realtimeCredential.clear();
        setState(rotatingCredential ? State::Reconnecting : State::Connecting,
                 tr("The connection will resume with fresh realtime credentials"));
        return;
    }

    setState(rotatingCredential ? State::Reconnecting : State::Connecting,
             tr("Connecting realtime signaling"));
    if (!resultIsCurrent())
        return;
    scheduleHandshakeRotation(
        handshakeExpiryFrom(result.data.value(QStringLiteral("handshake_expires_at"))));
    if (!resultIsCurrent())
        return;
    m_dialActive = true;
    openSignaling();
}

void SessionController::requestCredentialRotation()
{
    if (!m_active || m_cleaningUp || m_startPending || m_intentSessionId.isEmpty()
        || m_dialActive)
        return;
    const quint64 lifecycle = m_lifecycle;
    m_reconnectTimer.stop();
    m_handshakeTimer.stop();
    m_answerReceived = false;
    m_targetsDirty = true;
    m_realtimeCredential.clear();
    if (m_applicationSuspended) {
        m_reconnectOnResume = true;
        setState(State::Reconnecting, tr("Reconnection is paused while the application is suspended"));
        return;
    }
    if (!m_api || !m_signaling || !m_media) {
        terminate(State::Error, tr("Realtime services are unavailable"),
                  QStringLiteral("service_unavailable"), QStringLiteral("reconnect_failed"));
        return;
    }
    const ModelVersion *selectedVersion = resolveRealtimeSelection(m_model, m_fastHd, m_bootstrap);
    if (!selectedVersion) {
        rejectRealtimeSelection(m_model, m_fastHd, QStringLiteral("selection_rejected"));
        return;
    }
    if (m_model != selectedVersion->id) {
        m_model = selectedVersion->id;
        emit modelChanged();
        if (!m_active || m_lifecycle != lifecycle || m_applicationSuspended)
            return;
    }

    m_startPending = true;
    updateReconnectAvailability();
    if (!m_active || m_lifecycle != lifecycle || m_applicationSuspended || !m_startPending)
        return;
    setState(State::Reconnecting, tr("Refreshing realtime credentials"));
    if (!m_active || m_lifecycle != lifecycle || m_applicationSuspended || !m_startPending)
        return;
    m_startOperation = m_api->startStreamingSession(m_model, m_characterId, tier(),
                                                    m_intentSessionId);
    if (m_startOperation == 0) {
        terminate(State::Error, tr("Realtime credentials could not be refreshed"),
                  QStringLiteral("credential_refresh_failed"), QStringLiteral("reconnect_failed"));
        return;
    }
    m_connectTimer.start();
}

void SessionController::scheduleHandshakeRotation(const QDateTime &expiry)
{
    stopHandshakeRotation();
    if (!expiry.isValid() || expiry < QDateTime::currentDateTime())
        return;
    m_handshakeExpiry = expiry;
    const qint64 remainingMs = QDateTime::currentDateTime().msecsTo(expiry);
    const qint64 intervalMs = qBound(static_cast<qint64>(kMinimumHandshakeRotationMs),
                                     remainingMs * kHandshakeRotationPercent / 100,
                                     static_cast<qint64>(kMaximumHandshakeRotationMs));
    m_handshakeTimer.start(static_cast<int>(intervalMs));
}

void SessionController::stopHandshakeRotation()
{
    m_handshakeTimer.stop();
    m_handshakeExpiry = QDateTime();
}

void SessionController::onHandshakeRotationTimeout()
{
    if (!m_active || m_cleaningUp || m_intentSessionId.isEmpty())
        return;
    if (m_dialActive || m_startPending || m_applicationSuspended) {
        // A dial or an in-flight rotation owns the credential. Defer the
        // rotation instead of dropping the pending handshake expiry.
        m_handshakeTimer.start(kHandshakeDeferMs);
        return;
    }
    m_handshakeTimer.stop();
    requestCredentialRotation();
}

void SessionController::openSignaling()
{
    if (!m_active || !m_signaling || m_intentSessionId.isEmpty()
        || m_realtimeCredential.isEmpty())
        return;
    if (m_applicationSuspended) {
        m_dialActive = false;
        m_reconnectOnResume = true;
        m_realtimeCredential.clear();
        return;
    }

    m_connectTimer.start();
    m_signaling->setAutoReconnect(false);
    QPointer<SessionController> guarded(this);
    const QString credential = std::exchange(m_realtimeCredential, QString());
    m_ignoreSignalingDisconnect = true;
    // The REST credential is single-use. A later dial must rotate it through
    // session-start for this same intent; never retry this value or use a JWT.
    static_cast<DecartLiveKitSession *>(m_signaling)->connectToProxy(
        m_realtimeUrl, credential, m_model, tier(), m_intentSessionId);
    if (guarded)
        m_ignoreSignalingDisconnect = false;
}

void SessionController::disconnectSignaling()
{
    if (!m_signaling)
        return;
    QPointer<SessionController> guarded(this);
    m_ignoreSignalingDisconnect = true;
    m_signaling->disconnectFromProxy();
    if (guarded)
        m_ignoreSignalingDisconnect = false;
}

void SessionController::scheduleReconnect()
{
    if (!m_active || m_cleaningUp || m_intentSessionId.isEmpty())
        return;
    if (m_applicationSuspended) {
        m_reconnectOnResume = true;
        m_answerReceived = false;
        m_targetsDirty = true;
        m_realtimeCredential.clear();
        m_firstFrameTimer.stop();
        m_connectTimer.stop();
        setState(State::Reconnecting, tr("Reconnection is paused while the application is suspended"));
        return;
    }
    if (m_startPending || m_reconnectTimer.isActive() || m_dialActive)
        return;
    const quint64 lifecycle = m_lifecycle;
    m_connectTimer.stop();
    if (m_reconnectAttempt >= maxReconnectAttempts()) {
        terminate(State::Error,
                  tr("Reconnection failed after %1 attempts").arg(maxReconnectAttempts()),
                  QStringLiteral("reconnect_failed"), QStringLiteral("reconnect_failed"));
        return;
    }

    m_answerReceived = false;
    m_targetsDirty = true;
    m_realtimeCredential.clear();
    m_firstFrameTimer.stop();
    const int attempt = m_reconnectAttempt + 1;
    setReconnectAttempt(attempt);
    if (!m_active || m_lifecycle != lifecycle)
        return;
    const int baseDelay = qMin(10000, 1000 << (attempt - 1));
    const int jitter = QRandomGenerator::global()->bounded(qMax(1, baseDelay * 3 / 10));
    setState(State::Reconnecting,
             tr("Reconnecting, attempt %1 of %2").arg(attempt).arg(maxReconnectAttempts()));
    if (!m_active || m_lifecycle != lifecycle || m_applicationSuspended)
        return;
    m_reconnectTimer.start(baseDelay + jitter);
}

void SessionController::reconnect()
{
    if (!m_active || m_cleaningUp || m_startPending || m_intentSessionId.isEmpty())
        return;
    const ModelVersion *selectedVersion = resolveRealtimeSelection(m_model, m_fastHd, m_bootstrap);
    if (!selectedVersion) {
        rejectRealtimeSelection(m_model, m_fastHd, QStringLiteral("selection_rejected"));
        return;
    }
    if (m_model != selectedVersion->id) {
        const quint64 selectionLifecycle = m_lifecycle;
        m_model = selectedVersion->id;
        emit modelChanged();
        if (!m_active || m_cleaningUp || m_lifecycle != selectionLifecycle)
            return;
    }
    const bool skipBackoff = m_reconnectTimer.isActive();
    QPointer<SessionController> guarded(this);
    // A manual reconnect supersedes the current dial as well as its callbacks.
    // In particular, an older connectedChanged invocation must not complete
    // after an observer reconnects from that same notification.
    const quint64 lifecycle = ++m_lifecycle;
    m_reconnectTimer.stop();
    m_firstFrameTimer.stop();
    m_connectTimer.stop();
    m_dialActive = false;
    m_answerReceived = false;
    m_targetsDirty = true;
    disconnectSignaling();
    if (!guarded || !m_active || m_lifecycle != lifecycle)
        return;
    if (m_signalingConnected) {
        m_signalingConnected = false;
        emit connectedChanged();
        if (!guarded || !m_active || m_lifecycle != lifecycle)
            return;
    }
    setState(State::Reconnecting, tr("Reconnecting"));
    if (!guarded || !m_active || m_lifecycle != lifecycle)
        return;
    if (skipBackoff) {
        // The user chose the pending retry, so keep its attempt and intent but
        // replace the remaining backoff with an immediate credential rotation.
        requestCredentialRotation();
        return;
    }
    scheduleReconnect();
}

void SessionController::onConnectTimeout()
{
    if (!m_active || m_applicationSuspended)
        return;
    const quint64 lifecycle = m_lifecycle;
    const QString message = tr("The realtime connection timed out");
    const bool startPending = m_startPending;
    if (startPending) {
        if (m_intentSessionId.isEmpty()) {
            terminate(State::Error, message, QStringLiteral("connection_timeout"),
                      QStringLiteral("connect_timeout"));
            return;
        }
        // A rotation timeout is recoverable. Invalidate the old operation before
        // cancelling so a late same-intent response cannot consume or end it.
        cancelStartRequest();
        if (!m_active || m_lifecycle != lifecycle || m_applicationSuspended)
            return;
        setError(message, QStringLiteral("connection_timeout"));
        if (!m_active || m_lifecycle != lifecycle || m_applicationSuspended)
            return;
    }
    if (m_signalingConnected && !startPending)
        return;
    m_dialActive = false;
    m_answerReceived = false;
    m_targetsDirty = true;
    m_realtimeCredential.clear();
    disconnectSignaling();
    if (!m_active || m_lifecycle != lifecycle)
        return;
    setState(State::Reconnecting, message);
    if (!m_active || m_lifecycle != lifecycle)
        return;
    scheduleReconnect();
}

void SessionController::onSignalingConnectedChanged()
{
    if (!m_active)
        return;
    const quint64 lifecycle = m_lifecycle;

    const bool connected = m_signaling && m_signaling->isConnected();
    if (m_signalingConnected != connected) {
        m_signalingConnected = connected;
        emit connectedChanged();
        if (!m_active || m_lifecycle != lifecycle)
            return;
    }

    if (m_applicationSuspended) {
        m_answerReceived = false;
        m_targetsDirty = true;
        m_reconnectOnResume = true;
        if (connected)
            disconnectSignaling();
        return;
    }

    if (!connected) {
        m_answerReceived = false;
        m_targetsDirty = true;
        setQueue(0, 0);
        if (!m_active || m_lifecycle != lifecycle || m_ignoreSignalingDisconnect)
            return;
        m_dialActive = false;
        m_firstFrameTimer.stop();
        if (!m_startPending)
            m_connectTimer.stop();
        setState(State::Reconnecting, tr("Realtime signaling disconnected"));
        if (!m_active || m_lifecycle != lifecycle)
            return;
        scheduleReconnect();
        return;
    }

    if (m_startPending || m_intentSessionId.isEmpty() || !m_media) {
        disconnectSignaling();
        return;
    }

    if (m_answerReceived)
        return;

    m_dialActive = false;
    m_reconnectTimer.stop();
    m_connectTimer.stop();
    m_answerReceived = true;
    m_targetsDirty = true;
    setReconnectAttempt(0);
    if (!m_active || m_lifecycle != lifecycle)
        return;
    clearErrorState();
    if (!m_active || m_lifecycle != lifecycle)
        return;
    setQueue(0, 0);
    if (!m_active || m_lifecycle != lifecycle)
        return;
    if (!m_media->startPeer(m_fastHd ? QStringLiteral("high") : QStringLiteral("standard"))) {
        terminate(State::Error, tr("The realtime media peer could not be started"),
                  QStringLiteral("peer_start_failed"), QStringLiteral("media_failed"));
        return;
    }
    if (!m_active || m_lifecycle != lifecycle)
        return;

    m_framesChangedTimer.stop();
    const bool hadFrames = m_framesReceived > 0;
    m_framesReceived = 0;
    m_notifiedFramesReceived = 0;
    if (hadFrames) {
        emit framesChanged();
        if (!m_active || m_lifecycle != lifecycle)
            return;
        emit firstFrameChanged();
        if (!m_active || m_lifecycle != lifecycle)
            return;
    }
    if (m_roundTripTimeMs != -1.0 || m_connectionQuality != QLatin1String("unknown")) {
        m_roundTripTimeMs = -1.0;
        m_connectionQuality = QStringLiteral("unknown");
        emit statsChanged();
        if (!m_active || m_lifecycle != lifecycle)
            return;
    }
    m_firstFrameTimer.start();
    setState(State::Connected, tr("Connected"));
    if (!m_active || m_lifecycle != lifecycle)
        return;
    applyTargets();
    if (!m_active || m_lifecycle != lifecycle)
        return;
    emit sessionReady();
    if (!m_active || m_lifecycle != lifecycle)
        return;
    if (!m_applicationActive) {
        requestIdleConfirmation();
        if (!m_active || m_lifecycle != lifecycle)
            return;
    }
    if (!m_sessionAnnounced) {
        m_sessionAnnounced = true;
        emit sessionStarted(m_intentSessionId);
    }
}

void SessionController::onGenerationStarted()
{
    if (!m_active || !m_signalingConnected || m_state == State::Reconnecting)
        return;
    setState(State::Generating, tr("Generating"));
}

void SessionController::onGenerationTick(double seconds)
{
    if (!m_active || !m_signalingConnected || m_state == State::Reconnecting
        || !std::isfinite(seconds) || seconds < 0.0)
        return;
    setGenerationSeconds(seconds);
    const bool transientBillingError = m_errorCode.compare(
        QLatin1String("billing_error"), Qt::CaseInsensitive) == 0
        || m_lastError.trimmed().compare(QLatin1String("billing_error"),
                                        Qt::CaseInsensitive) == 0;
    if (transientBillingError)
        clearErrorState();
    if (m_state == State::Connected || m_state == State::Connecting)
        setState(State::Generating, tr("Generating"));
}

void SessionController::onGenerationEnded(double seconds, const QString &reason)
{
    if (!m_active || !m_signalingConnected || m_state == State::Reconnecting
        || !std::isfinite(seconds) || seconds < 0.0)
        return;
    setGenerationSeconds(seconds);
    if (m_state == State::Generating || m_state == State::Connected)
        setState(State::Connected, reason.isEmpty() ? tr("Generation complete") : reason);
}

void SessionController::onQueuePositionChanged(int position, int queueSize)
{
    if (!m_active || !m_signalingConnected || m_startPending
        || m_state == State::Reconnecting)
        return;
    setQueue(position, queueSize);
    if (position > 0) {
        if (m_state != State::Reconnecting) {
            setState(State::Connecting,
                     tr("Queued at position %1 of %2").arg(m_queuePosition).arg(m_queueSize));
        }
    } else if (m_state == State::Connecting && m_signalingConnected) {
        setState(State::Connected, tr("Connected"));
    }
}

void SessionController::notifyFirstFrame()
{
    if (!m_active || !m_signalingConnected || !m_answerReceived
        || m_state == State::Reconnecting)
        return;
    const quint64 lifecycle = m_lifecycle;
    const bool first = m_framesReceived == 0;
    ++m_framesReceived;
    if (first) {
        m_firstFrameTimer.stop();
        m_reconnectTimer.stop();
        emit firstFrameChanged();
        if (!m_active || m_lifecycle != lifecycle)
            return;
        m_framesChangedTimer.stop();
        m_notifiedFramesReceived = m_framesReceived;
        emit framesChanged();
        if (!m_active || m_lifecycle != lifecycle)
            return;
    } else if (!m_framesChangedTimer.isActive()) {
        m_framesChangedTimer.start();
    }
    if (m_state == State::Connected || m_state == State::Connecting
        || m_state == State::Reconnecting)
        setState(State::Generating, tr("Generating"));
}

void SessionController::onFirstFrameTimeout()
{
    if (!m_active || m_applicationSuspended || !m_signalingConnected || m_framesReceived != 0)
        return;
    terminate(State::Error, tr("No video was received within 35 seconds"),
              QStringLiteral("no_output"), QStringLiteral("no_output"));
}

void SessionController::onMediaConnectionChanged()
{
    if (!m_active || !m_media || m_media->connectionState() != QLatin1String("failed"))
        return;
    const quint64 lifecycle = m_lifecycle;
    m_dialActive = false;
    m_answerReceived = false;
    m_targetsDirty = true;
    m_firstFrameTimer.stop();
    setState(State::Reconnecting, tr("The media connection failed"));
    if (!m_active || m_lifecycle != lifecycle)
        return;
    scheduleReconnect();
}

void SessionController::onMediaStats(const QVariantMap &stats)
{
    if (!m_active)
        return;
    bool valid = false;
    const double rtt = stats.value(QStringLiteral("rtt_ms")).toDouble(&valid);
    const double nextRtt = valid && std::isfinite(rtt) && rtt >= 0.0 ? rtt : -1.0;
    QString quality = stats.value(QStringLiteral("quality")).toString();
    if (quality.isEmpty()) {
        if (nextRtt < 0.0)
            quality = QStringLiteral("unknown");
        else if (nextRtt >= 500.0)
            quality = QStringLiteral("critical");
        else if (nextRtt >= 250.0)
            quality = QStringLiteral("poor");
        else if (nextRtt >= 120.0)
            quality = QStringLiteral("fair");
        else
            quality = QStringLiteral("good");
    }
    if (m_roundTripTimeMs != nextRtt || m_connectionQuality != quality) {
        m_roundTripTimeMs = nextRtt;
        m_connectionQuality = quality;
        emit statsChanged();
    }
}

bool SessionController::isInsufficientCredits(const QString &code, const QString &message)
{
    const QString normalizedCode = code.trimmed().toLower();
    return normalizedCode == QLatin1String("insufficient_credits")
        || normalizedCode == QLatin1String("credits_exhausted")
        || normalizedCode == QLatin1String("payment_required")
        || message.contains(QStringLiteral("insufficient_credits"), Qt::CaseInsensitive)
        || message.contains(QStringLiteral("insufficient credits"), Qt::CaseInsensitive)
        || message.contains(QStringLiteral("credits exhausted"), Qt::CaseInsensitive);
}

bool SessionController::isMaintenance(const QString &code, const QString &message)
{
    const QString normalizedCode = code.trimmed().toLower();
    const QString normalizedMessage = message.trimmed().toLower();
    const auto isCode = [&normalizedCode, &normalizedMessage](const char *candidate) {
        const QLatin1String value(candidate);
        // Decart reports a server error as WEBRTC_SERVER_ERROR and places the
        // server's machine-readable error field in message.
        return normalizedCode == value || normalizedMessage == value;
    };
    return isCode("maintenance")
        || isCode("maintenance_mode")
        || isCode("streaming_maintenance")
        || isCode("streaming_unavailable")
        || isCode("service_unavailable")
        || message.contains(QStringLiteral("maintenance"), Qt::CaseInsensitive);
}

bool SessionController::isTerminalError(const QString &code, const QString &message)
{
    const QString normalizedCode = code.trimmed().toLower();
    const QString normalizedMessage = message.trimmed().toLower();
    const auto isCode = [&normalizedCode, &normalizedMessage](const char *candidate) {
        const QLatin1String value(candidate);
        // Decart's parser maps {"type":"error","error":"..."} to
        // WEBRTC_SERVER_ERROR and moves the machine code into message. Match
        // exact machine tokens in either field without making handshake prose
        // such as "already-used realtime credential" terminal: that failure is
        // precisely what same-intent credential rotation retries.
        return normalizedCode == value || normalizedMessage == value;
    };
    return isCode("session_revoked")
        || isCode("session_ended")
        || isCode("intent_ended")
        || isCode("intent_expired")
        || isCode("intent_not_found")
        || isCode("session_expired")
        || isCode("session_not_found")
        || isCode("invalid_token")
        || isCode("authentication_expired")
        || isCode("authentication_required")
        || isCode("unauthorized")
        || isCode("forbidden")
        || isCode("invalid_configuration")
        || isCode("invalid_argument")
        || isCode("bad_request")
        || isCode("not_found")
        || isCode("invalid_url")
        || isCode("invalid_base_url")
        || isCode("insecure_url")
        || isCode("invalid_api_key")
        || isCode("invalid_input")
        || isCode("model_not_found")
        || isCode("reconnect_exhausted")
        || isCode("platform_budget")
        || isCode("platform_budget_exhausted")
        || isCode("upstream_backpressure")
        || isCode("outbound_backpressure")
        || isCode("moderation_violation")
        || isCode("video_input_timeout")
        || isCode("rate_limited")
        || isCode("too_many_requests")
        || message.contains(QStringLiteral("platform_budget"), Qt::CaseInsensitive)
        || message.contains(QStringLiteral("429"))
        || message.contains(QStringLiteral("too many requests"), Qt::CaseInsensitive);
}

void SessionController::onSignalingError(const QString &message, const QString &code)
{
    if (!m_active || m_intentSessionId.isEmpty())
        return;
    const quint64 lifecycle = m_lifecycle;
    const QString effectiveMessage = message.isEmpty() ? tr("Realtime signaling failed") : message;
    if (isInsufficientCredits(code, effectiveMessage)) {
        terminate(State::InsufficientCredits, effectiveMessage, code, QStringLiteral("credits"));
        return;
    }
    if (isMaintenance(code, effectiveMessage)) {
        terminate(State::Maintenance, effectiveMessage, code, QStringLiteral("maintenance"));
        return;
    }
    if (code.trimmed().compare(QLatin1String("billing_error"), Qt::CaseInsensitive) == 0
        || effectiveMessage.trimmed().compare(QLatin1String("billing_error"),
                                              Qt::CaseInsensitive) == 0) {
        setError(effectiveMessage, code);
        emit errorOccurred(effectiveMessage, code);
        return;
    }
    if (isTerminalError(code, effectiveMessage)) {
        terminate(State::Error, effectiveMessage, code, QStringLiteral("signaling_failed"));
        return;
    }
    m_dialActive = false;
    m_answerReceived = false;
    m_targetsDirty = true;
    m_firstFrameTimer.stop();
    if (!m_startPending)
        m_connectTimer.stop();
    setError(effectiveMessage, code);
    if (!m_active || m_lifecycle != lifecycle)
        return;
    setState(State::Reconnecting, effectiveMessage);
    if (!m_active || m_lifecycle != lifecycle)
        return;
    scheduleReconnect();
}

void SessionController::setApplicationActive(bool active)
{
    updateApplicationLifecycle(active, m_applicationSuspended);
}

void SessionController::setBackgrounded(bool backgrounded)
{
    setApplicationActive(!backgrounded);
}

void SessionController::setApplicationState(Qt::ApplicationState state)
{
    switch (state) {
    case Qt::ApplicationActive:
    case Qt::ApplicationInactive:
        // ApplicationInactive also covers ordinary desktop focus loss. It is
        // not an OS suspension and must not needlessly cycle paid realtime media.
        updateApplicationLifecycle(true, false);
        break;
    case Qt::ApplicationHidden:
        updateApplicationLifecycle(false, false);
        break;
    case Qt::ApplicationSuspended:
        updateApplicationLifecycle(false, true);
        break;
    }
}

void SessionController::setSuspended(bool suspended)
{
    updateApplicationLifecycle(suspended ? false : m_applicationActive, suspended);
}

void SessionController::updateApplicationLifecycle(bool active, bool suspended)
{
    if (m_applicationActive == active && m_applicationSuspended == suspended)
        return;
    const bool wasSuspended = m_applicationSuspended;
    m_applicationActive = active;
    m_applicationSuspended = suspended;
    updateReconnectAvailability();
    emit applicationLifecycleChanged();
    if (m_applicationActive != active || m_applicationSuspended != suspended || m_cleaningUp)
        return;

    if (suspended) {
        if (!wasSuspended)
            suspendSession();
        return;
    }

    if (active)
        confirmActive();
    if (wasSuspended) {
        resumeSession();
        if (m_cleaningUp)
            return;
    }
    if (!active)
        requestIdleConfirmation();
}

void SessionController::suspendSession()
{
    if (!m_active || m_cleaningUp)
        return;
    QPointer<SessionController> guarded(this);
    const quint64 lifecycle = m_lifecycle;
    m_reconnectOnResume = true;
    m_reconnectTimer.stop();
    stopHandshakeRotation();
    m_firstFrameTimer.stop();
    m_connectTimer.stop();
    m_promptTimer.stop();
    setIdleConfirmation(false);
    if (!guarded || !m_active || m_lifecycle != lifecycle)
        return;

    // Do not leave a dial or REST rotation alive across an OS suspension. The
    // logical intent survives; its consumed or potentially stale credential does not.
    cancelStartRequest();
    if (!guarded)
        return;
    m_dialActive = false;
    m_answerReceived = false;
    m_targetsDirty = true;
    m_realtimeCredential.clear();
    setQueue(0, 0);
    if (!guarded || !m_active || m_lifecycle != lifecycle)
        return;
    disconnectSignaling();
    if (!guarded)
        return;
    if (std::exchange(m_signalingConnected, false))
        emit connectedChanged();
    if (!guarded || !m_active || m_lifecycle != lifecycle)
        return;
    stopMediaForTeardown(QStringLiteral("application_suspended"));
    if (!guarded || !m_active || m_lifecycle != lifecycle)
        return;
    setState(m_intentSessionId.isEmpty() ? State::Connecting : State::Reconnecting,
             tr("Session paused while the application is suspended"));
}

void SessionController::resumeSession()
{
    if (!m_active || m_applicationSuspended || m_cleaningUp || !m_reconnectOnResume)
        return;
    const quint64 lifecycle = m_lifecycle;
    m_reconnectOnResume = false;
    m_reconnectTimer.stop();
    m_firstFrameTimer.stop();
    m_connectTimer.stop();
    setReconnectAttempt(0);
    if (!m_active || m_lifecycle != lifecycle || m_applicationSuspended)
        return;

    if (m_intentSessionId.isEmpty())
        requestInitialCredential();
    else
        requestCredentialRotation();
    if (m_active && m_lifecycle == lifecycle && !m_applicationActive && !m_applicationSuspended)
        requestIdleConfirmation();
}

void SessionController::requestIdleConfirmation()
{
    if (!m_active || m_applicationSuspended)
        return;
    if (!m_idleConfirmationOpen) {
        setIdleConfirmation(true, kIdleTimeoutSeconds);
        if (!m_active || m_applicationSuspended || !m_idleConfirmationOpen)
            return;
    }
    if (!m_idleTimer.isActive())
        m_idleTimer.start();
}

void SessionController::confirmActive()
{
    setIdleConfirmation(false);
}

void SessionController::notifyUserActivity()
{
    if (m_applicationActive && !m_applicationSuspended)
        confirmActive();
}

void SessionController::reportError(const QString &message, const QString &code)
{
    if (m_cleaningUp)
        return;
    const QString effectiveMessage = message.isEmpty() ? tr("The session failed") : message;
    if (m_active) {
        const State target = isInsufficientCredits(code, effectiveMessage)
            ? State::InsufficientCredits
            : isMaintenance(code, effectiveMessage) ? State::Maintenance : State::Error;
        terminate(target, effectiveMessage, code, QStringLiteral("error"));
        return;
    }
    setError(effectiveMessage, code);
    setState(isInsufficientCredits(code, effectiveMessage)
                 ? State::InsufficientCredits
                 : isMaintenance(code, effectiveMessage) ? State::Maintenance : State::Error,
             effectiveMessage);
    emit errorOccurred(effectiveMessage, code);
}

void SessionController::stop()
{
    stopSession(QStringLiteral("user"));
}

void SessionController::stopSession(const QString &reason)
{
    if (m_cleaningUp)
        return;
    if (!m_active && !m_startPending && m_intentSessionId.isEmpty()) {
        if (m_state != State::Error && m_state != State::InsufficientCredits
            && m_state != State::Maintenance) {
            clearErrorState();
            setState(State::Idle, tr("Ready"));
        }
        return;
    }
    const quint64 lifecycle = m_lifecycle;
    clearErrorState();
    if (m_cleaningUp || m_lifecycle != lifecycle)
        return;
    cleanup(reason.isEmpty() ? QStringLiteral("client") : reason.trimmed().left(256));
}

void SessionController::stopMediaForTeardown(const QString &reason)
{
    // MediaController is non-owned. recordingStopRequested has direct observers
    // that may destroy it synchronously, so never carry a raw pointer across the
    // stopRecording() callback into stopPeer().
    QPointer<MediaController> media(m_media);
    if (!media)
        return;
    if (media->isRecording()) {
        media->stopRecording(reason);
        if (!media)
            return;
    }
    media->stopPeer();
}

void SessionController::cleanup(const QString &reason)
{
    if (m_cleaningUp)
        return;
    QPointer<SessionController> guarded(this);
    const bool hadSession = m_active || m_startPending || !m_intentSessionId.isEmpty()
        || m_signalingConnected || !m_realtimeSessionId.isEmpty();
    m_cleaningUp = true;
    updateReconnectAvailability();
    if (!guarded)
        return;
    ++m_lifecycle;
    m_reconnectTimer.stop();
    stopHandshakeRotation();
    m_firstFrameTimer.stop();
    m_framesChangedTimer.stop();
    m_connectTimer.stop();
    m_promptTimer.stop();
    setIdleConfirmation(false);
    if (!guarded)
        return;
    const bool wasActive = std::exchange(m_active, false);
    m_startPending = false;
    m_dialActive = false;
    m_answerReceived = false;
    m_targetsDirty = false;
    if (wasActive)
        emit activeChanged();
    if (!guarded)
        return;

    cancelStartRequest();
    if (!guarded)
        return;

    const QString intentSessionId = std::exchange(m_intentSessionId, QString());
    const QString realtimeSessionId = std::exchange(m_realtimeSessionId, QString());
    m_realtimeUrl.clear();
    m_realtimeCredential.clear();
    if (!intentSessionId.isEmpty())
        emit sessionIdChanged();
    if (!guarded)
        return;
    if (!realtimeSessionId.isEmpty())
        emit realtimeSessionIdChanged();
    if (!guarded)
        return;

    if (m_signaling)
        m_signaling->setAutoReconnect(false);
    if (!guarded)
        return;
    disconnectSignaling();
    if (!guarded)
        return;
    if (std::exchange(m_signalingConnected, false))
        emit connectedChanged();
    if (!guarded)
        return;

    stopMediaForTeardown(reason);
    if (!guarded)
        return;

    if (!intentSessionId.isEmpty())
        endIntent(intentSessionId, reason);
    if (!guarded)
        return;

    m_sessionAnnounced = false;
    m_reconnectOnResume = false;
    setReconnectAttempt(0);
    if (!guarded)
        return;
    resetTelemetry();
    if (!guarded)
        return;
    if (m_state != State::Error && m_state != State::InsufficientCredits
        && m_state != State::Maintenance)
        setState(State::Idle, tr("Ready"));
    if (!guarded)
        return;
    if (hadSession)
        emit sessionStopped(reason);
    if (guarded)
        m_cleaningUp = false;
}

void SessionController::terminate(State state, const QString &message,
                                  const QString &code, const QString &reason)
{
    QPointer<SessionController> guarded(this);
    const quint64 lifecycle = m_lifecycle;
    const QString effectiveCode = code.isEmpty()
        ? (state == State::InsufficientCredits ? QStringLiteral("insufficient_credits")
             : state == State::Maintenance ? QStringLiteral("maintenance")
                                           : QStringLiteral("session_error"))
        : code;
    setError(message, effectiveCode);
    if (!guarded || m_lifecycle != lifecycle)
        return;
    setState(state, message);
    if (!guarded || m_lifecycle != lifecycle)
        return;
    cleanup(reason);
    if (!guarded)
        return;

    // Terminal notifications are part of the teardown critical section. In
    // particular, observer stop/clear/start calls must not erase this state or
    // start another intent before the credits notification has been delivered.
    m_cleaningUp = true;
    emit errorOccurred(message, effectiveCode);
    if (!guarded)
        return;
    if (state == State::InsufficientCredits) {
        emit insufficientCredits(message);
        if (!guarded)
            return;
    }
    m_cleaningUp = false;
}
