#include "SessionManager.h"
#include "AuthManager.h"
#include "ConfigManager.h"
#include "CameraManager.h"
#include "ThreadLifetime.h"
#include "services/BackendClient.h"
#include "services/DecartLiveKitSession.h"

#include <QJsonObject>
#include <QUrl>
#include <QFile>
#include <QFileInfo>
#include <QBuffer>
#include <QImage>
#include <QDir>
#include <QStandardPaths>
#include <QtGlobal>
#include <QtConcurrent>
#include <QFutureWatcher>
#include <QNetworkAccessManager>
#include <QNetworkRequest>
#include <QNetworkReply>
#include <QThread>
#include <QDebug>
#include <QRegularExpression>
#include <QRandomGenerator>

namespace {
const QString kDirectDecartRealtimeUrl = QStringLiteral("wss://api.decart.ai");

bool isRetryableSessionStartFailure(int status, const QString &code)
{
    return status == 0 || status == 408 || status == 425 || status == 429 || status >= 500
        || code == QLatin1String("rate_limited")
        || code == QLatin1String("timeout")
        || code == QLatin1String("temporarily_unavailable");
}

// Only bundled resources and files inside the user's own directories may be
// read and sent to the signaling provider. Anything else (/etc, other users'
// homes, system dirs) is rejected at the C++ boundary, so a compromised QML
// layer cannot exfiltrate arbitrary local files via set_image. On top of the
// path check, imageToBase64DataUrl only proceeds when the file decodes as an
// image, which also rejects non-image secrets.
bool isAllowedLocalImagePath(const QString &canonicalPath)
{
    if (canonicalPath.startsWith(QLatin1Char(':')))
        return true; // qrc resource
    const QStringList roots = {
        QStandardPaths::writableLocation(QStandardPaths::HomeLocation),
        QStandardPaths::writableLocation(QStandardPaths::PicturesLocation),
        QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation),
        QStandardPaths::writableLocation(QStandardPaths::DownloadLocation),
        QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation),
        QStandardPaths::writableLocation(QStandardPaths::TempLocation),
    };
    for (const QString &root : roots) {
        if (!root.isEmpty()
            && (canonicalPath == root || canonicalPath.startsWith(root + QLatin1Char('/'))))
            return true;
    }
    return false;
}

bool isTrustedRealtimeUrl(const QString &candidate, const QUrl &apiUrl)
{
    const QUrl url(candidate);
    if (!url.isValid() || !url.userInfo().isEmpty() || !url.fragment().isEmpty() || !url.query().isEmpty())
        return false;
    const QString scheme = url.scheme();
    if (scheme != QLatin1String("wss") && scheme != QLatin1String("ws"))
        return false;
    const QString host = url.host();
    if (host.isEmpty() || apiUrl.host().isEmpty()
        || host.compare(apiUrl.host(), Qt::CaseInsensitive) != 0)
        return false;
    const bool loopback = host == QLatin1String("localhost") || host == QLatin1String("127.0.0.1")
        || host == QLatin1String("::1");
    if (!loopback && scheme != QLatin1String("wss"))
        return false;
    if (url.path() != QLatin1String("/api/v1/realtime"))
        return false;
    const int apiPort = apiUrl.port(apiUrl.scheme() == QLatin1String("https") ? 443 : 80);
    const int candidatePort = url.port(scheme == QLatin1String("wss") ? 443 : 80);
    return candidatePort == apiPort;
}

QString imageToBase64DataUrl(const QString &pathOrUrl)
{
    if (pathOrUrl.startsWith(QLatin1String("https://"))
        || pathOrUrl.startsWith(QLatin1String("http://")))
        return QString(); // remote images are fetched async by fetchRemoteImage
    QString filePath = pathOrUrl;
    if (pathOrUrl.startsWith(QLatin1String("qrc:"))) {
        filePath = QStringLiteral(":") + pathOrUrl.mid(4);
    } else {
        // Plain path OR file:// URL: canonicalize (resolves symlinks) and enforce
        // containment so a catalog entry / deep link cannot exfiltrate an
        // arbitrary local file via set_image. The file:// branch used to skip
        // this check entirely.
        if (pathOrUrl.startsWith(QLatin1String("file://")))
            filePath = QUrl(pathOrUrl).toLocalFile();
        const QString canonical = QFileInfo(filePath).canonicalFilePath();
        if (canonical.isEmpty() || !isAllowedLocalImagePath(canonical))
            return QString();
        filePath = canonical;
    }

    // Hard byte cap on the source file, AND a cap on the encoded data URL:
    // the proxy rejects WS frames above MAX_BODY_BYTES (8 MiB default) and
    // base64 inflates ~33%, so an 8 MiB file would become an ~11 MiB frame.
    // Downscale until the encoded payload fits well under the frame cap.
    const QFileInfo fi(filePath);
    if (!fi.exists() || fi.size() > 8 * 1024 * 1024)
        return QString();

    QImage img;
    if (!img.load(filePath))
        return QString();

    constexpr int kMaxEncoded = 6 * 1024 * 1024; // chars of the data URL
    const bool wantPng = filePath.toLower().endsWith(QLatin1String(".png"));
    const int sides[] = {1024, 768, 576, 432, 324, 243, 182, 128};
    for (int side : sides) {
        QImage scaled = (img.width() > side || img.height() > side)
            ? img.scaled(side, side, Qt::KeepAspectRatio, Qt::SmoothTransformation)
            : img;
        // PNG only while it stays small — photos blow up as PNG.
        const bool png = wantPng && scaled.width() * scaled.height() <= 512 * 512;
        QByteArray buf;
        QBuffer buffer(&buf);
        buffer.open(QIODevice::WriteOnly);
        if (!scaled.save(&buffer, png ? "PNG" : "JPEG", png ? -1 : 80))
            return QString();
        const QByteArray b64 = buf.toBase64();
        const int prefixLen = png ? 22 : 23; // "data:image/png;base64," / "...jpeg..."
        if (prefixLen + b64.size() <= kMaxEncoded)
            return (png ? QStringLiteral("data:image/png;base64,")
                        : QStringLiteral("data:image/jpeg;base64,"))
                   + QString::fromLatin1(b64);
    }
    return QString();
}
} // namespace

SessionManager::SessionManager(AuthManager *auth, ConfigManager *config, BackendClient *backend,
                               DecartLiveKitSession *signaling,
                               QObject *parent)
    : QObject(parent)
    , m_auth(auth)
    , m_config(config)
    , m_backend(backend)
    , m_transport(signaling)
{
    m_tickTimer.setInterval(100);
    connect(&m_tickTimer, &QTimer::timeout, this, &SessionManager::tickFrame);

    m_cooldownTimer.setInterval(1000);
    connect(&m_cooldownTimer, &QTimer::timeout, this, [this]() {
        if (m_cooldownSec > 0) {
            --m_cooldownSec;
            emit cooldownChanged();
            if (m_cooldownSec == 0) {
                m_cooldownTimer.stop();
                // Only clear a Cooldown status — never clobber an Error /
                // InsufficientCredits that landed while the countdown ran.
                if (m_status == Status::Cooldown)
                    setStatus(Status::Idle, tr("READY"));
            } else {
                setStatus(Status::Cooldown, tr("COOLDOWN %1S").arg(m_cooldownSec));
            }
        }
    });

    // Auto-reconnect: Electron ladder — 5 attempts, 1000ms × 2^(n-1) + 0–30%
    // jitter, capped at 10s. Interval is computed per attempt in
    // scheduleReconnect(); the fixed 3s re-arm on ANY close fed back into
    // itself and killed in-flight handshakes on slow networks.
    m_reconnectTimer.setSingleShot(true);
    connect(&m_reconnectTimer, &QTimer::timeout, this, [this]() {
        const quint64 generation = m_reconnectGeneration;
        if (generation == 0 || generation != m_sessionGeneration || !m_wantReconnect
            || m_reconnectAttempts > kMaxReconnectAttempts || !m_active)
            return;
        m_reconnectGeneration = 0;
        setStatus(Status::Connecting, tr("RECONNECTING… ATTEMPT %1/%2").arg(m_reconnectAttempts).arg(kMaxReconnectAttempts));
        m_reconnectTimer.stop();
        if (m_directSession)
            connectDirectDecart();
        else
            startRestSession(true);
    });

    // The SDK allows 60s for socket-open + room-join and extends that deadline
    // on queue updates. Never arm this timer for the REST request itself: a
    // short watchdog used to supersede valid slow handshakes at 15s.
    m_connectWatchdog.setSingleShot(true);
    connect(&m_connectWatchdog, &QTimer::timeout, this, [this]() {
        if (m_active && !m_signalingConnected && !m_sessionStartPending
            && m_transport && !m_transport->isConnected()) {
            qWarning() << "SessionManager: connect timeout — scheduling reconnect";
            scheduleReconnect();
        }
    });

    if (m_backend) {
        connect(m_backend, &BackendClient::bootstrapChanged, this, &SessionManager::updateRates);
        connect(m_backend, &BackendClient::streamingSessionStarted, this,
                [this](quint64 requestId, const QVariantMap &result) {
            const QString sessionId = result.value(QStringLiteral("session_id")).toString();
            if (!m_sessionStartPending || requestId != m_sessionStartRequestId
                || m_sessionStartGeneration != m_sessionGeneration || !m_active || m_directSession) {
                // This response belongs to a normal-mode REST intent even when
                // a newer direct SDK session is now active. End exactly the
                // returned intent ID; never substitute direct-session state.
                if (!sessionId.isEmpty())
                    m_backend->endStreamingSession(sessionId, QStringLiteral("superseded"));
                return;
            }
            const bool rotation = m_restRotationPending;
            m_sessionStartPending = false;
            m_restRotationPending = false;
            m_sessionStartRequestId = 0;
            m_sessionStartGeneration = 0;

            // Rotation is only a credential refresh. If the previous SDK dial
            // recovered, connected, or reported queue progress while REST was
            // in flight, keep that valid dial instead of tearing it down with
            // a late rotation response.
            if (rotation && (m_dialProgressed || m_signalingConnected
                             || (m_transport && m_transport->isConnected()))) {
                m_connectingProactively = false;
                if (!sessionId.isEmpty() && sessionId != m_restSessionId)
                    m_backend->endStreamingSession(sessionId, QStringLiteral("superseded"));
                if (m_transport && m_transport->isConnected())
                    m_connectWatchdog.stop();
                return;
            }

            m_restSessionId = sessionId;
            QString model = sessionModel();
            if (!rotation) {
                model = result.value(QStringLiteral("model")).toString();
                if (model.isEmpty())
                    model = sessionModel();
                m_establishedModel = model;
            }
            const QString credential = result.value(QStringLiteral("api_key")).toString();
            if (credential.isEmpty()) {
                setStatus(Status::Error, tr("REALTIME CREDENTIAL MISSING"), ErrorKind::Connection);
                emit error(tr("REALTIME CREDENTIAL MISSING"));
                stopSession();
                return;
            }
            const QString baseUrl = result.value(QStringLiteral("realtime_base_url")).toString();
            const QString candidate = baseUrl.isEmpty() ? wsBaseUrl() : baseUrl;
            // Normal proxy mode retains strict same-origin validation. Direct
            // mode never enters this branch and uses only the static SDK host.
            if (!isTrustedRealtimeUrl(candidate, QUrl(m_backend ? m_backend->baseUrl() : QString()))) {
                setStatus(Status::Error, tr("REFUSING UNTRUSTED REALTIME ENDPOINT"), ErrorKind::Connection);
                emit error(tr("REFUSING UNTRUSTED REALTIME ENDPOINT"));
                stopSession();
                return;
            }
            m_connectingProactively = true;
            m_dialProgressed = false;
            m_reconnectGeneration = 0;
            m_reconnectTimer.stop();
            m_transport->connectToProxy(candidate, credential, model, m_tier, m_restSessionId);
            m_connectWatchdog.start(kConnectTimeoutMs);
        });
        connect(m_backend, &BackendClient::requestFailedWithStatus, this,
                [this](const QString &endpoint, int status, const QString &code, const QString &message, quint64 requestId) {
            if (endpoint != QLatin1String("/api/v1/streaming/session-start")
                || !m_sessionStartPending || requestId != m_sessionStartRequestId
                || m_sessionStartGeneration != m_sessionGeneration || !m_active || m_directSession)
                return;
            const bool rotation = m_restRotationPending;
            m_sessionStartPending = false;
            m_restRotationPending = false;
            m_sessionStartRequestId = 0;
            m_sessionStartGeneration = 0;
            m_connectingProactively = false;

            if (rotation && (m_dialProgressed || m_signalingConnected
                             || (m_transport && m_transport->isConnected()))) {
                // Failure of an optional rotation must not displace a dial that
                // recovered or made queue progress while REST was in flight.
                m_connectingProactively = false;
                if (m_transport && m_transport->isConnected())
                    m_connectWatchdog.stop();
                return;
            }
            // A transient credential-rotation failure is one reconnect attempt,
            // not the end of the session. The same bounded exponential ladder
            // issues a freshly fenced request; terminal admission errors stop.
            if (rotation && isRetryableSessionStartFailure(status, code)
                && m_active && m_wantReconnect) {
                setStatus(Status::Connecting, tr("REALTIME CREDENTIAL REFRESH FAILED — RETRYING…"));
                scheduleReconnect();
                return;
            }
            const QString safeMessage = safeErrorMessage(message);
            if (status == 402 || code == QLatin1String("insufficient_credits")
                || code == QLatin1String("payment_required")) {
                setStatus(Status::InsufficientCredits, safeMessage, ErrorKind::Credits);
            } else {
                setStatus(Status::Error, safeMessage, ErrorKind::Connection);
            }
            emit error(safeMessage);
            stopSession();
        });
    }

    if (m_config) {
        connect(m_config, &ConfigManager::directDecartModeChanged, this, [this]() {
            updateRates();
            // Switching billing/trust modes always tears down the old transport
            // synchronously; reconnect can never silently cross that boundary.
            if (m_active)
                stopSession();
        });
        connect(m_config, &ConfigManager::customDecartKeyChanged, this, [this]() {
            if (m_active && m_directSession)
                stopSession();
        });
    }
    if (m_auth) {
        // Own force-disconnect teardown here so every SessionManager instance
        // applies the same billing boundary as the production wiring. Only a
        // LiveMorph credit event is irrelevant to a direct custom-key session;
        // admin/security and platform-capacity disconnects still stop it.
        connect(m_auth, &AuthManager::forceDisconnected, this, [this](const QString &) {
            const QString code = m_auth->lastForceDisconnectCode();
            const bool credits = code == QLatin1String("insufficient_credits")
                || code == QLatin1String("credits_exhausted")
                || code == QLatin1String("credits_depleted");
            if (m_directSession && credits)
                return;
            if (m_active)
                stopSession();
        });
        connect(m_auth, &AuthManager::signingOut, this, [this]() {
            if (m_active)
                stopSession();
        });
        connect(m_auth, &AuthManager::signedOut, this, [this]() {
            if (m_active)
                stopSession();
        });
    }

    updateRates(); // initialize creditsPerSecond + minCreditsToStart from bootstrap
    wireSignaling();
}

// Electron parity: exponential backoff 1000×2^(n-1) + 0–30% jitter (cap 10s),
// 5 attempts max, then the session fails.
void SessionManager::scheduleReconnect()
{
    if (!m_active || !m_wantReconnect || m_sessionStartPending)
        return;
    // One failure can produce both connectedChanged(false) AND errorOccurred,
    // which would each call this — without the guard a single drop burns 2 of
    // the 5 attempt budget and restarts the timer.
    if (m_reconnectTimer.isActive())
        return;
    // Per-session cap: m_reconnectAttempts resets on every successful WS
    // connect, so it alone would let a persistently stalling engine loop
    // forever. m_sessionReconnects only resets in startSession().
    if (m_sessionReconnects >= kMaxReconnectAttempts) {
        m_wantReconnect = false;
        ++m_consecutiveSwapFailures;
        setStatus(Status::Error, tr("RECONNECTION FAILED"), ErrorKind::Connection);
        emit error(tr("RECONNECTION FAILED AFTER %1 ATTEMPTS").arg(kMaxReconnectAttempts));
        stopSession();
        return;
    }
    ++m_reconnectAttempts;
    ++m_sessionReconnects;
    if (!m_reconnecting) {
        m_reconnecting = true;
        emit reconnectingChanged();
    }
    if (m_status != Status::Connecting)
        setStatus(Status::Connecting, tr("RECONNECTING…"));
    // Start at 3s (not 1s): every successful handshake opens a new upstream
    // connection, so a tight first retry hammers the provider and trips its
    // rate limiter. Exponential 3s×2^(n-1) + 0–30% jitter, cap 30s.
    const int base = qMin(30000, 3000 << (m_reconnectAttempts - 1));
    const int jitter = QRandomGenerator::global()->bounded(qMax(1, int(base * 0.3)));
    qInfo() << "SessionManager: reconnect attempt" << m_reconnectAttempts << "in" << base + jitter << "ms";
    m_reconnectGeneration = m_sessionGeneration;
    m_reconnectTimer.start(base + jitter);
}

void SessionManager::wireSignaling()
{
    if (!m_transport)
        return;

    connect(m_transport, &DecartLiveKitSession::connectedChanged, this, [this]() {
        const bool wasConnected = m_signalingConnected;
        const bool nowConnected = m_transport->isConnected();
        m_signalingConnected = nowConnected;
        if (wasConnected != nowConnected)
            emit signalingConnectedChanged();

        // connectedChanged is also emitted for connected→generating and other
        // state notifications. Only a real disconnected→connected edge may
        // recreate peer state, reset frames, restart watchdogs, or re-push the
        // target; generation transitions must preserve the current session.
        if (nowConnected && !wasConnected && m_active) {
            qInfo() << "SessionManager: signaling connected, creating peer";
            if (m_reconnecting) {
                m_reconnecting = false;
                emit reconnectingChanged();
            }
            setStatus(Status::Connected, tr("SIGNALING LIVE · %1").arg(engineLabel()));
            m_reconnectAttempts = 0;
            m_wantReconnect = true; // stay armed for future drops
            m_connectingProactively = false;
            m_dialProgressed = false;
            m_reconnectGeneration = 0;
            m_reconnectTimer.stop();
            m_connectWatchdog.stop();
            createNativePeer();
            m_frames = 0;
            // Only the first-frame watchdog restarts. The billable/session
            // elapsed clock remains independent across a real reconnect.
            m_watchdogTimer.restart();
            emit firstFrameChanged();
            pushActiveTargetsToProvider();
            if (!m_sessionAnnounced) {
                m_sessionAnnounced = true;
                emit sessionStarted();
            }
        } else if (!nowConnected && m_active && m_wantReconnect) {
            // Unexpected drop — unless WE closed the socket to reconnect.
            if (m_connectingProactively)
                return;
            qWarning() << "SessionManager: signaling disconnected unexpectedly";
            if (!m_reconnecting) {
                m_reconnecting = true;
                emit reconnectingChanged();
            }
            // Publish backoff immediately; leaving Connected/Generating here
            // made the stage incorrectly retain "Swap Active" for seconds.
            setStatus(Status::Connecting, tr("SIGNALING DISCONNECTED — RECONNECTING…"));
            scheduleReconnect();
        }
    });

    connect(m_transport, &DecartLiveKitSession::sessionIdChanged, this, [this]() {
        m_realtimeSessionId = m_transport->sessionId();
        emit realtimeSessionIdChanged();
    });

    // Electron stage.characterSwitchFailed: a rejected live character update
    // keeps the previous look running — warn, don't tear down.
    connect(m_transport, &DecartLiveKitSession::promptAck, this,
            [this](bool ok, const QString &err) {
        if (!ok && m_active) {
            if (!err.isEmpty())
                qWarning() << "SessionManager: prompt rejected:" << safeErrorMessage(err);
            emit characterSwitchFailed();
        }
    });

    connect(m_transport, &DecartLiveKitSession::setImageAck, this,
            [this](bool ok, const QString &err) {
        if (!ok && m_active) {
            if (!err.isEmpty())
                qWarning() << "SessionManager: set_image rejected:" << safeErrorMessage(err);
            emit characterSwitchFailed();
        }
    });

    // Transient auto-reconnect notice (not a real error) — drive the status line
    // from the dedicated signal instead of sniffing the error prose.
    connect(m_transport, &DecartLiveKitSession::reconnecting, this,
            [this](int delayMs) {
        if (m_active) {
            m_reconnecting = true;
            emit reconnectingChanged();
            setStatus(Status::Connecting,
                      tr("SIGNALING DISCONNECTED — RECONNECTING IN %1S…").arg(delayMs / 1000));
        }
    });

    connect(m_transport, &DecartLiveKitSession::errorOccurred, this,
            [this](const QString &msg, const QString &code) {
        if (!m_active)
            return; // stale callback from a stopped/superseded session
        // This build cannot ever complete an SDK dial. Older adapters returned
        // the code/message in reverse order, so accept either position and fail
        // terminally rather than entering five meaningless reconnect attempts.
        if (msg == QLatin1String("decart_sdk_unavailable")
            || code == QLatin1String("decart_sdk_unavailable")) {
            const QString message = tr("DECART SDK SUPPORT IS UNAVAILABLE IN THIS BUILD");
            m_wantReconnect = false;
            m_reconnectTimer.stop();
            setStatus(Status::Error, message, ErrorKind::Connection);
            emit error(message);
            stopSession();
            return;
        }
        const QString safeMessage = safeErrorMessage(msg);
        // Structured code match first (proxy sends "code"), prose fallback for
        // proxies that only stringify the error.
        const bool insufficient = code == QLatin1String("insufficient_credits")
            || code == QLatin1String("credits_exhausted")
            || code == QLatin1String("platform_budget")
            || msg.contains(QStringLiteral("insufficient_credits"), Qt::CaseInsensitive)
            || msg.contains(QStringLiteral("platform_budget"), Qt::CaseInsensitive);
        if (insufficient && m_directSession) {
            const QString message = tr("YOUR DECART ACCOUNT REJECTED THE REQUEST OR HAS INSUFFICIENT QUOTA");
            setStatus(Status::Error, message, ErrorKind::Connection);
            stopSession();
            emit error(message);
            return;
        }
        if (insufficient) {
            const bool budget = code == QLatin1String("platform_budget")
                || msg.contains(QStringLiteral("platform_budget"), Qt::CaseInsensitive);
            if (budget) {
                m_wantReconnect = false;
                setStatus(Status::Error, tr("SERVICE CAPACITY EXHAUSTED — TRY AGAIN LATER"), ErrorKind::Connection);
                stopSession();
                emit error(tr("SERVICE CAPACITY EXHAUSTED — TRY AGAIN LATER"));
                return;
            }
            setStatus(Status::InsufficientCredits, tr("OUT OF CREDITS"), ErrorKind::Credits);
            stopSession();
            emit error(tr("INSUFFICIENT CREDITS — SESSION ENDED"));
            return;
        }
        if (code == QLatin1String("upstream_backpressure") || code == QLatin1String("outbound_backpressure")
            || code == QLatin1String("session_revoked") || code == QLatin1String("intent_ended")
            || msg.contains(QStringLiteral("upstream_backpressure"))) {
            m_wantReconnect = false;
            setStatus(Status::Error, safeMessage, ErrorKind::Connection);
            emit error(safeMessage);
            stopSession();
            return;
        }
        // Terminal upstream/rate-limit errors: the session is dead server-side.
        // Reconnecting here would open another upstream connection per retry and
        // trip the rate limiter ("too many requests" storm), so stop instead.
        const bool terminal = msg.contains(QStringLiteral("video_input_timeout"), Qt::CaseInsensitive)
            || msg.contains(QStringLiteral("moderation_violation"), Qt::CaseInsensitive)
            || msg.contains(QStringLiteral("too many requests"), Qt::CaseInsensitive)
            || msg.contains(QStringLiteral("rate limit"), Qt::CaseInsensitive)
            || msg.contains(QStringLiteral("rate_limit"), Qt::CaseInsensitive)
            || msg.contains(QStringLiteral("429"));
        if (terminal && m_active) {
            m_wantReconnect = false;
            setStatus(Status::Error, safeMessage, ErrorKind::Connection);
            emit error(safeMessage);
            stopSession();
            return;
        }
        // Transient reconnect notices — do not tear down the session
        if (msg.contains(QStringLiteral("reconnect"), Qt::CaseInsensitive)) {
            setStatus(Status::Connecting, safeMessage);
            return;
        }
        // A 401 on the WS handshake means the access token expired mid-session
        // (15 min TTL). Refresh it, then let the normal reconnect ladder retry
        // with the fresh token instead of 401-looping forever.
        if (!m_directSession && msg.contains(QStringLiteral("401"), Qt::CaseInsensitive)
            && m_auth && !m_auth->accessToken().isEmpty()) {
            qInfo() << "SessionManager: WS 401 — refreshing access token before retry";
            m_auth->refreshTokens();
        }
        // Connect-attempt failure (socket never opened) while a session is
        // active: the reconnect ladder owns this — keep the status at
        // Connecting and don't fire a toast / flip to Error between attempts.
        if (m_active && !m_signalingConnected) {
            m_connectingProactively = false;
            setStatus(Status::Connecting, safeMessage);
            // A 429/rate-limited handshake must back off hard, not retry in ~1s.
            if (msg.contains(QStringLiteral("429")) || msg.contains(QStringLiteral("too many"), Qt::CaseInsensitive)) {
                m_reconnectAttempts = qMax(m_reconnectAttempts, 4); // force near-cap backoff
            }
            scheduleReconnect();
            return;
        }
        setStatus(Status::Error, safeMessage, ErrorKind::Connection);
        emit error(safeMessage);
    });

    connect(m_transport, &DecartLiveKitSession::queuePositionChanged, this,
            [this](int position, int queueSize) {
        m_queuePosition = position;
        m_queueSize = queueSize;
        m_dialProgressed = true;
        emit queueChanged();
        if (m_active) {
            setStatus(Status::Connecting,
                      tr("QUEUED: POSITION %1 OF %2").arg(position).arg(queueSize));
            // Matches SignalingChannel: each queue update is proof of progress
            // and grants a fresh 60s handshake window, including during a late
            // REST rotation that must no longer supersede this dial.
            if (m_transport && !m_transport->isConnected())
                m_connectWatchdog.start(kConnectTimeoutMs);
        }
    });

    connect(m_transport, &DecartLiveKitSession::generatingChanged, this, [this]() {
        if (m_transport->isGenerating() && m_active)
            setStatus(Status::Generating, tr("MORPHING…"));
    });

    connect(m_transport, &DecartLiveKitSession::generationEnded, this,
            [this](double, const QString &reason) {
        // Completion is not disconnection: return to the connected/ready state
        // instead of leaving the UI stuck on "morphing" forever.
        if (m_active)
            setStatus(Status::Connected,
                      reason.isEmpty() ? tr("MORPH COMPLETE") : reason);
    });

    connect(m_transport, &DecartLiveKitSession::generationSecondsChanged, this, [this]() {
        emit elapsedChanged();
    });
}

void SessionManager::createNativePeer()
{
    if (!m_transport)
        return;

    // Aux sinks for popout/preview — registered so they receive the same
    // decoded frames as the main stage sink (a QVideoSink feeds one output).
    if (!m_popoutSink) {
        m_popoutSink = new QVideoSink(this);
        emit popoutVideoSinkChanged();
    }
    if (!m_previewSink) {
        m_previewSink = new QVideoSink(this);
        emit previewVideoSinkChanged();
    }
    m_transport->addAuxSink(m_popoutSink);
    m_transport->addAuxSink(m_previewSink);
    // Re-attach the window VideoOutput sinks as well: on reconnect the peer is
    // recreated, and bind*VideoOutput early-returns when the sink pointer is
    // unchanged, so without this the fresh peer would feed no stage/popout/
    // preview output (black video while billing).
    if (m_stageWindowSink) m_transport->addAuxSink(m_stageWindowSink);
    if (m_popoutWindowSink) m_transport->addAuxSink(m_popoutWindowSink);
    if (m_previewWindowSink) m_transport->addAuxSink(m_previewWindowSink);
    // Apply tier quality ladder: HD → 720p30 @ 2.5 Mbps; Standard → 540p24 @ 1.2 Mbps.
    // Electron morphme: Smooth (Decart) = 1280x720@30 camera-feed passthrough;
    // Standard = fal JPEG at 256px/24fps (budget realtime); our unified ladder favors
    // the same visual tier distinction.
    m_transport->setQualityPreset(m_hd ? QStringLiteral("hd") : QStringLiteral("standard"));

    if (!m_peerSignalsWired) {
        m_peerSignalsWired = true;
    connect(m_transport, &DecartLiveKitSession::connectionStateChanged, this, [this]() {
        if (sender() != m_transport) return; // stale peer after reconnect
        if (m_transport) {
            const QString s = m_transport->connectionState();
            if (s == QLatin1String("connected"))
                setStatus(Status::Connected, tr("MEDIA CONNECTED · %1").arg(engineLabel()));
            else if (s == QLatin1String("failed")) {
                ++m_consecutiveSwapFailures;
                setStatus(Status::Error, tr("WEBRTC CONNECTION FAILED"), ErrorKind::Connection);
                // A failed ICE/DTLS state must not leave the session stuck
                // billing: route through the bounded reconnect ladder (which
                // recreates the peer) instead of waiting for the reaper.
                if (m_active && m_wantReconnect) {
                    m_connectingProactively = false;
                    scheduleReconnect();
                } else if (m_active) {
                    stopSession();
                    emit error(tr("WEBRTC CONNECTION FAILED — SESSION STOPPED"));
                }
            }
        }
    });

    connect(m_transport, &DecartLiveKitSession::iceStateChanged, this, [this]() {
        if (sender() != m_transport) return; // stale peer after reconnect
        if (m_transport && m_transport->iceState() == QLatin1String("checking"))
            setStatus(Status::Connecting, tr("ICE CHECKING…"));
    });

    // Real RTT stats → connection status line + StatusBar latency chip
    // (Electron hides the latency component; we display it — improvement).
    connect(m_transport, &DecartLiveKitSession::statsUpdated, this, [this](const QVariantMap &s) {
        if (sender() != m_transport) return; // stale peer after reconnect
        const double rtt = s.value(QStringLiteral("rtt_ms")).toDouble();
        if (rtt >= 0 && m_active) {
            if (m_rttMs != rtt) {
                m_rttMs = rtt;
                emit statsChanged();
            }
            const QString q = rtt < 200 ? tr("GOOD") : (rtt < 500 ? tr("FAIR") : tr("POOR"));
            setStatus(m_active ? Status::Generating : m_status,
                      tr("%1 · %2MS").arg(engineLabel(), int(rtt)) + QStringLiteral(" · ") + q);
        }
    });

    // Stall watchdog → force reconnect (Electron fal HD: 3 identical frames → reset).
    connect(m_transport, &DecartLiveKitSession::stallDetected, this, [this]() {
        if (sender() != m_transport) return; // stale peer after reconnect
        if (m_active) {
            setStatus(Status::Connecting, tr("MEDIA STALLED — RECONNECTING…"));
            m_wantReconnect = true;
            // Route through the exponential ladder — a bare start() with no
            // interval/count yielded an unbounded tight stall→reconnect loop
            // on a persistently stalling engine.
            scheduleReconnect();
        }
    });

    // Tee decoded morph frames out to OBS (MJPEG), vcam, popout/preview and recording.
    connect(m_transport, &DecartLiveKitSession::frameReady, this, [this](const QImage &img) {
        if (sender() != m_transport) return; // stale peer after reconnect
        // Count DECODED frames (Electron counts framesDecoded), not UI ticks —
        // a 100ms timer counted 10× the real fps. First frame also resets the
        // swap-failure ladder (Electron: success clears consecutiveSwapFailures).
        ++m_frames;
        if (m_frames == 1) {
            m_consecutiveSwapFailures = 0;
            m_connectWatchdog.stop();
            emit firstFrameChanged();
        }
        // QML binds framesProcessed at >0 semantics, so one NOTIFY per second
        // is enough. morphFrameReady must stay per-frame: it feeds the
        // recorder and MJPEG server.
        if (m_frames == 1 || m_framesNotifyTimer.elapsed() >= 1000) {
            m_framesNotifyTimer.restart();
            emit framesChanged();
        }
        emit morphFrameReady(img);
    });
    }

    m_transport->start();
    emit peerVideoSinkChanged();

    // Forward camera frames to the peer for SendRecv mode. Registering the
    // consumer turns ON the camera's per-frame emission; it turns back off in
    // destroyNativePeer so an idle camera never emits. The QVideoFrame is
    // passed zero-copy straight into the peer's worker mailbox.
    if (m_camera && !m_cameraFrameConsumer) {
        m_camera->addFrameConsumer();
        m_cameraFrameConsumer = true;
        m_cameraFrameConnection = connect(m_camera, &CameraManager::frameReady, m_transport, [this](const QVideoFrame &frame) {
            if (m_transport && m_active)
                m_transport->pushFrame(frame);
        });
    }
}

void SessionManager::destroyNativePeer()
{
    if (m_cameraFrameConnection)
        disconnect(m_cameraFrameConnection);
    m_cameraFrameConnection = {};
    if (m_cameraFrameConsumer && m_camera) {
        m_camera->removeFrameConsumer();
        m_cameraFrameConsumer = false;
    }
    if (!m_transport)
        return;
    m_transport->removeAuxSink(m_popoutSink);
    m_transport->removeAuxSink(m_previewSink);
    if (m_stageWindowSink) m_transport->removeAuxSink(m_stageWindowSink);
    if (m_popoutWindowSink) m_transport->removeAuxSink(m_popoutWindowSink);
    if (m_previewWindowSink) m_transport->removeAuxSink(m_previewWindowSink);
    m_transport->stop();
    emit peerVideoSinkChanged();
}

SessionManager::~SessionManager()
{
    if (m_transport)
        m_transport->beginShutdown();
    destroyNativePeer();
}

QVideoSink *SessionManager::peerVideoSink() const
{
    return m_transport ? m_transport->videoSink() : nullptr;
}

// Qt 6.12 reality: VideoOutput.videoSink is read-only and each VideoOutput
// owns its internal sink, so `sink.videoOutput = output` does not exist. The
// only working direction is to read the output's own sink and feed it. These
// helpers register that sink with the peer's frame fan-out.
static QVideoSink *sinkOfOutput(QObject *videoOutput)
{
    if (!videoOutput)
        return nullptr;
    return videoOutput->property("videoSink").value<QVideoSink *>();
}

void SessionManager::bindStageVideoOutput(QObject *videoOutput)
{
    QVideoSink *sink = sinkOfOutput(videoOutput);
    if (m_stageWindowSink == sink)
        return;
    if (m_transport && m_stageWindowSink)
        m_transport->removeAuxSink(m_stageWindowSink);
    m_stageWindowSink = sink;
    if (m_transport && m_stageWindowSink)
        m_transport->addAuxSink(m_stageWindowSink);
}

void SessionManager::bindPopoutVideoOutput(QObject *videoOutput)
{
    QVideoSink *sink = sinkOfOutput(videoOutput);
    if (m_popoutWindowSink == sink)
        return;
    if (m_transport && m_popoutWindowSink)
        m_transport->removeAuxSink(m_popoutWindowSink);
    m_popoutWindowSink = sink;
    if (m_transport && m_popoutWindowSink)
        m_transport->addAuxSink(m_popoutWindowSink);
}

void SessionManager::bindPreviewVideoOutput(QObject *videoOutput)
{
    QVideoSink *sink = sinkOfOutput(videoOutput);
    if (m_previewWindowSink == sink)
        return;
    if (m_transport && m_previewWindowSink)
        m_transport->removeAuxSink(m_previewWindowSink);
    m_previewWindowSink = sink;
    if (m_transport && m_previewWindowSink)
        m_transport->addAuxSink(m_previewWindowSink);
}

void SessionManager::unbindStageVideoOutput()
{
    if (m_transport && m_stageWindowSink)
        m_transport->removeAuxSink(m_stageWindowSink);
    m_stageWindowSink = nullptr;
}

void SessionManager::unbindPopoutVideoOutput()
{
    if (m_transport && m_popoutWindowSink)
        m_transport->removeAuxSink(m_popoutWindowSink);
    m_popoutWindowSink = nullptr;
}

void SessionManager::unbindPreviewVideoOutput()
{
    if (m_transport && m_previewWindowSink)
        m_transport->removeAuxSink(m_previewWindowSink);
    m_previewWindowSink = nullptr;
}

void SessionManager::setCameraManager(CameraManager *cam)
{
    m_camera = cam;
}

QString SessionManager::sessionModel() const
{
    if (!m_establishedModel.isEmpty())
        return m_establishedModel;
    QString model = m_config ? m_config->defaultModel() : QStringLiteral("lucy-2.6");
    if (m_hd && (model.isEmpty() || model == QLatin1String("lucy-2.1")))
        model = QStringLiteral("lucy-2.5");
    return model;
}

void SessionManager::startRestSession(bool rotation)
{
    if (!m_active || m_directSession || !m_backend || !m_transport)
        return;
    m_connectingProactively = true;
    m_sessionStartPending = true;
    m_restRotationPending = rotation;
    m_sessionStartGeneration = m_sessionGeneration;
    m_sessionStartRequestId = m_backend->startStreamingSession(
        sessionModel(), m_characterId, m_tier, rotation ? m_restSessionId : QString());
}

void SessionManager::connectDirectDecart()
{
    if (!m_active || !m_directSession || !m_transport || !m_config)
        return;
    // The custom key crosses only this C++ boundary into the official SDK.
    // It is never placed in BackendClient, QSettings, QML, or a log message.
    const QString credential = m_config->customDecartKeyForSession();
    if (!m_config->directDecartMode() || credential.isEmpty()) {
        const QString message = tr("SAVE A NON-EMPTY DECART API KEY BEFORE USING DIRECT MODE");
        m_wantReconnect = false;
        setStatus(Status::Error, message, ErrorKind::Connection);
        emit error(message);
        stopSession();
        return;
    }
    m_sessionStartPending = false;
    m_restRotationPending = false;
    m_sessionStartRequestId = 0;
    m_sessionStartGeneration = 0;
    m_restSessionId.clear();
    m_connectingProactively = true;
    m_dialProgressed = false;
    m_reconnectGeneration = 0;
    m_reconnectTimer.stop();
    m_transport->connectToProxy(kDirectDecartRealtimeUrl, credential,
                                sessionModel(), m_tier, QString());
    m_connectWatchdog.start(kConnectTimeoutMs);
}

QString SessionManager::safeErrorMessage(const QString &message) const
{
    if (!m_directSession)
        return message;
    QString safe = message;
    if (m_config) {
        const QString key = m_config->customDecartKeyForSession();
        if (!key.isEmpty()) {
            safe.replace(key, QStringLiteral("[redacted]"), Qt::CaseSensitive);
            safe.replace(QString::fromLatin1(QUrl::toPercentEncoding(key)),
                         QStringLiteral("[redacted]"), Qt::CaseSensitive);
        }
    }
    // Also cover an SDK/socket error containing its URL after the key was
    // cleared or replaced. No permanent credential is echoed to the UI/logs.
    static const QRegularExpression apiKeyQuery(
        QStringLiteral("([?&]api_key=)[^&\\s]+"), QRegularExpression::CaseInsensitiveOption);
    safe.replace(apiKeyQuery, QStringLiteral("\\1[redacted]"));
    return safe;
}

QString SessionManager::wsBaseUrl() const
{
    // Must hit /api/v1/realtime. Rebuild the URL from its parts so a base URL
    // with a path prefix (e.g. https://host/api) can't produce a doubled
    // /api/v1/api/v1/realtime path.
    QString base = m_backend ? m_backend->baseUrl() : QString();
    while (base.endsWith(QLatin1Char('/')))
        base.chop(1);
    QUrl url(base);
    if (url.scheme() == QLatin1String("https"))
        url.setScheme(QStringLiteral("wss"));
    else if (url.scheme() == QLatin1String("http"))
        url.setScheme(QStringLiteral("ws"));
    url.setPath(QStringLiteral("/api/v1/realtime"));
    return url.toString();
}

QString SessionManager::connectionStatus() const
{
    switch (m_status) {
    case Status::Idle: return QStringLiteral("idle");
    case Status::Connecting: return QStringLiteral("connecting");
    case Status::Connected: return QStringLiteral("connected");
    case Status::Generating: return QStringLiteral("generating");
    case Status::Cooldown: return QStringLiteral("cooldown");
    case Status::InsufficientCredits: return QStringLiteral("insufficient_credits");
    case Status::Error: return QStringLiteral("error");
    }
    return QStringLiteral("idle");
}

QString SessionManager::connectionQuality() const
{
    if (m_rttMs < 0)
        return QStringLiteral("unknown");
    return m_rttMs < 200 ? QStringLiteral("good")
         : m_rttMs < 500 ? QStringLiteral("fair")
         : QStringLiteral("poor");
}

double SessionManager::elapsedSec() const
{
    if (m_transport && m_transport->generationSeconds() > 0)
        return m_transport->generationSeconds();
    if (!m_active && !m_timer.isValid())
        return 0;
    return m_timer.elapsed() / 1000.0;
}

QString SessionManager::engineLabel() const
{
    const QString eng = m_provider == QLatin1String("fal") ? QStringLiteral("FAL") : QStringLiteral("LUCY");
    return eng + QStringLiteral(" · ") + (m_hd ? QStringLiteral("HD") : QStringLiteral("STANDARD"));
}

void SessionManager::setActivePrompt(const QString &p)
{
    if (m_prompt == p) return;
    m_prompt = p;
    emit activePromptChanged();
}

void SessionManager::setScenePrompt(const QString &p)
{
    if (m_scenePrompt == p) return;
    m_scenePrompt = p;
    emit scenePromptChanged();
    pushSceneToProvider();
}

void SessionManager::setActiveScene(const QString &s)
{
    if (m_scene == s) return;
    m_scene = s;
    emit activeSceneChanged();
    pushSceneToProvider();
}

void SessionManager::setSceneEnabled(bool v)
{
    if (m_sceneEnabled == v) return;
    m_sceneEnabled = v;
    emit sceneEnabledChanged();
    if (!v && m_active && m_transport && m_transport->isConnected()) {
        if (!m_characterImage.isEmpty())
            sendCharacterImageOrPrompt(m_characterImage, composedPrompt(), true);
        else
            m_transport->sendPrompt(composedPrompt(), m_enhance);
        return;
    }
    pushSceneToProvider();
}

// Electron prompt composition:
//  - reference image attached → "Turn the person into the character shown in
//    the reference image. <prompt>." prefix (bo Dashboard)
//  - identity lock on → ", while keeping the person's real face, identity,
//    and live background unchanged." suffix (wP index)
QString SessionManager::composedPrompt() const
{
    QString p = m_prompt.trimmed();
    if (!m_characterImage.isEmpty() && !p.isEmpty())
        p = QStringLiteral("Turn the person into the character shown in the reference image. %1.").arg(p);
    if (m_identityLock && !p.isEmpty())
        p += QStringLiteral(", while keeping the person's real face, identity, and live background unchanged.");
    return p;
}

// Scene mode composes the live prompt as "<prompt>, set in <scene>" (Electron
// OP composer — the "set in" prefix is skipped when the scene text already
// opens with its own location preposition).
void SessionManager::pushSceneToProvider()
{
    if (!m_active || !m_sceneEnabled || !m_transport || !m_transport->isConnected())
        return;
    QString prompt = composedPrompt();
    if (!m_scenePrompt.trimmed().isEmpty()) {
        QString scene = m_scenePrompt.trimmed();
        static const QStringList locationPrefixes = {
            QStringLiteral("in "), QStringLiteral("on "), QStringLiteral("at "),
            QStringLiteral("inside "), QStringLiteral("within "), QStringLiteral("under "),
            QStringLiteral("set in ")
        };
        bool hasPrefix = false;
        for (const QString &pre : locationPrefixes) {
            if (scene.startsWith(pre, Qt::CaseInsensitive)) { hasPrefix = true; break; }
        }
        if (!hasPrefix)
            scene.prepend(QStringLiteral("set in "));
        if (!prompt.isEmpty())
            prompt = prompt + QStringLiteral(", ") + scene;
        else
            prompt = scene;
    }
    if (prompt.trimmed().isEmpty())
        return;
    setStatus(Status::Generating, tr("APPLYING SCENE…"));
    m_transport->sendPrompt(prompt.trimmed(), m_enhance);
}

void SessionManager::setIdentityLockEnabled(bool v)
{
    if (m_identityLock == v) return;
    m_identityLock = v;
    emit identityLockChanged();
    if (m_active && m_transport && m_transport->isConnected()) {
        if (!m_characterImage.isEmpty())
            sendCharacterImageOrPrompt(m_characterImage, composedPrompt(), true);
        else if (!composedPrompt().trimmed().isEmpty())
            m_transport->sendPrompt(composedPrompt(), m_enhance);
    }
}

void SessionManager::setEnhancePrompts(bool v)
{
    if (m_enhance == v) return;
    m_enhance = v;
    emit enhancePromptsChanged();
}

void SessionManager::setHdActive(bool v)
{
    if (m_hd == v || m_active) return;
    m_hd = v;
    updateRates();
    emit hdActiveChanged();
    emit engineLabelChanged();
}

void SessionManager::retranslateStatusText()
{
    // Only the Idle text is static; dynamic statuses (cooldown countdown,
    // reconnect attempts, …) re-emit through their own timers/events.
    if (m_status == Status::Idle)
        setStatus(Status::Idle, tr("READY"));
}

void SessionManager::setStatus(Status s, const QString &text, ErrorKind kind)
{
    const QString newText = text.isEmpty() ? m_statusText : text;
    const ErrorKind newKind = (s == Status::Error || s == Status::InsufficientCredits) ? kind : ErrorKind::None;
    if (m_status == s && m_statusText == newText && m_errorKind == newKind)
        return; // no churn: skip the signal pair when nothing changed
    m_status = s;
    m_statusText = newText;
    m_errorKind = newKind;
    emit connectionStatusChanged();
    emit statusTextChanged();
}

void SessionManager::updateRates()
{
    if (m_config && m_config->directDecartMode()) {
        // Direct Decart usage is billed by the customer's Decart account, not
        // by LiveMorph. A zero gate also prevents stale backend rates from
        // being presented as the price of a direct session.
        m_creditsPerSec = 0.0;
        m_minCreditsToStart = 0.0;
        emit ratesChanged();
        return;
    }
    // No local fallback: with no server rate the effective rate stays 0.0,
    // which is exactly the predicate startSession() gates on below. A
    // fabricated number would only reach QML as if it were the real rate.
    const double base = m_backend ? m_backend->creditsPerSecond() : 0.0;
    const double mult = (m_hd && m_backend) ? m_backend->hdMultiplier() : 1.0;
    m_creditsPerSec = base * mult;
    // Single source for the start gate, also exposed to QML. Match server
    // admission exactly: max(configured minimum, first whole-second charge).
    // The old rate×60 guess rejected users the server would validly admit.
    const double bootstrapMin = m_backend ? m_backend->minCreditsToStart() : 0.0;
    m_minCreditsToStart = qMax(bootstrapMin > 0.0 ? bootstrapMin : 0.0,
                               m_creditsPerSec);
    emit ratesChanged();
}

void SessionManager::applyCooldown(int seconds)
{
    m_cooldownSec = seconds;
    emit cooldownChanged();
    if (seconds > 0) {
        // Don't clobber an Error/InsufficientCredits status with Cooldown —
        // the error overlay must stay visible until the user acts on it.
        if (m_status != Status::Error && m_status != Status::InsufficientCredits)
            setStatus(Status::Cooldown, tr("COOLDOWN %1S").arg(seconds));
        m_cooldownTimer.start();
    }
}

void SessionManager::startSession(const QString &provider, const QString &tier)
{
    if (m_active)
        return;
    // Cooldown is not a silent no-op: tell the user why the CTA is inert.
    if (m_cooldownSec > 0) {
        emit error(tr("COOLDOWN — %1S REMAINING").arg(m_cooldownSec));
        return;
    }
    m_provider = provider;
    m_tier = tier;
    m_hd = (tier == QLatin1String("hd"));
    m_directSession = m_config && m_config->directDecartMode();
    m_establishedModel.clear();
    const bool hdAllowed = m_auth && m_auth->hdEntitled();
    if (!m_directSession && m_hd && !hdAllowed) {
        m_tier = QStringLiteral("standard");
        m_hd = false;
        emit error(tr("HD REQUIRES AN ELIGIBLE PAID PLAN. STARTING STANDARD INSTEAD."));
    }
    updateRates(); // needed BEFORE the gate: the minimum scales with the live rate

    if (!m_directSession
        && (!m_backend || m_backend->creditsPerSecond() <= 0.0 || m_creditsPerSec <= 0.0)) {
        const QString message = tr("LIVE CREDIT RATES ARE STILL LOADING — TRY AGAIN WHEN THE BACKEND IS READY");
        setStatus(Status::Error, message, ErrorKind::Connection);
        emit error(message);
        return;
    }

    // Server admission requires max(min_credits_to_start, first whole-second
    // charge). m_minCreditsToStart is also the QML gate, so client and server
    // evaluate the same predicate against credit + bonus (server total_credits).
    const double gateMin = m_minCreditsToStart;
    const double totalCredits = m_auth
        ? (m_auth->creditBalance() + m_auth->bonusBalance())
        : 0.0;
    if (!m_directSession && m_auth && totalCredits < gateMin) {
        setStatus(Status::InsufficientCredits, tr("OUT OF CREDITS"), ErrorKind::Credits);
        emit error(tr("YOU NEED AT LEAST %1 CREDITS TO START.").arg(qRound(gateMin)));
        return;
    }
    if (m_auth && m_auth->accessToken().isEmpty()) {
        emit error(tr("SIGN IN REQUIRED"));
        return;
    }
    // Validate wiring BEFORE flipping m_active/sessionStarted — the else branch
    // below used to emit sessionStarted first, so AppController's auto-record
    // started a recording that nothing ever stopped.
    if (!m_transport || !m_auth || (!m_directSession && !m_backend)) {
        setStatus(Status::Error, tr("SIGNALING UNAVAILABLE"), ErrorKind::Connection);
        emit error(tr("REALTIME SIGNALING CLIENT MISSING"));
        return;
    }

    ++m_sessionGeneration;
    m_restSessionId.clear();
    m_sessionAnnounced = false;
    m_sessionStartPending = false;
    m_restRotationPending = false;
    m_sessionStartGeneration = 0;
    m_sessionStartRequestId = 0;
    m_dialProgressed = false;
    m_frames = 0;
    m_tickCount = 0;
    emit firstFrameChanged(); // hasFrames back to false
    m_sessionReconnects = 0; // fresh session: reconnect budget resets here only
    m_reconnectGeneration = 0;
    m_active = true;
    m_lastElapsedNotifySec = -1;
    m_wantReconnect = true;
    m_reconnectAttempts = 0;
    m_connectingProactively = false;
    m_timer.restart();
    m_watchdogTimer.restart();
    m_tickTimer.start();
    m_queuePosition = 0;
    m_queueSize = 0;
    emit queueChanged();
    setStatus(Status::Connecting, tr("CONNECTING TO %1…").arg(engineLabel()));
    qInfo() << "SessionManager: startSession provider=" << provider << "tier=" << tier
            << "hd=" << m_hd << "direct=" << m_directSession;
    emit isActiveChanged();
    emit engineLabelChanged();

    // Bind the model once for this intent. All reconnects use this value even
    // if Settings changes before the next fresh session.
    m_establishedModel = sessionModel();
    if (m_directSession) {
        // Explicit opt-in only: direct official-SDK dial, no REST intent,
        // short-lived backend credential, backend billing, or REST end.
        connectDirectDecart();
    } else {
        // Normal mode remains JWT → REST intent → short-lived credential →
        // same-origin backend proxy → Decart, with backend billing.
        startRestSession(false);
    }

    // Apply identity-lock default from config on new sessions
    if (m_config && m_config->identityLockDefault() && !m_identityLock) {
        m_identityLock = true;
        emit identityLockChanged();
    }
}

void SessionManager::sendCharacterImageOrPrompt(const QString &image, const QString &prompt, bool rawFallback)
{
    if (!m_transport || !m_transport->isConnected())
        return;
    if (image.startsWith(QLatin1String("https://")) || image.startsWith(QLatin1String("http://"))) {
        fetchRemoteImage(image, prompt, rawFallback, 0);
        return;
    }
    startImageEncodeJob(image, prompt, rawFallback, false);
}

void SessionManager::startImageEncodeJob(const QString &image, const QString &prompt, bool rawFallback, bool isTempDownload)
{
    // Single-flight: a newer character switch supersedes any in-flight encode.
    if (m_imgWatcher) {
        QFutureWatcher<QString> *old = m_imgWatcher.data();
        m_imgWatcher = nullptr;
        old->cancel();
    }
    const int job = ++m_imgJob;
    auto *w = new QFutureWatcher<QString>(this);
    m_imgWatcher = w;
    connect(w, &QFutureWatcher<QString>::finished, this,
            [this, w, job, image, prompt, rawFallback, isTempDownload]() {
        w->deleteLater();
        if (w == m_imgWatcher.data())
            m_imgWatcher = nullptr;
        // Drop the temp download copy once encoded — but ONLY when this job
        // created the file. Prefix-matching /tmp here deleted user-owned files
        // the user picked from the temp dir.
        if (isTempDownload)
            QFile::remove(image);
        if (job != m_imgJob || w->isCanceled() || w->future().resultCount() == 0)
            return;
        const QString b64 = w->result();
        if (!m_active || !m_transport || !m_transport->isConnected())
            return;
        if (!b64.isEmpty()) {
            m_transport->sendSetImage(b64, prompt, m_enhance);
        } else {
            imageJobFailed(prompt, rawFallback);
        }
    });
    // The 8 MiB read + multi-scale encode can take hundreds of ms on a large
    // photo — never on the GUI thread during a live session.
    w->setFuture(QtConcurrent::run(imageToBase64DataUrl, image));
}

void SessionManager::fetchRemoteImage(const QString &url, const QString &prompt, bool rawFallback, int depth)
{
    // https-only with a strict host/path charset; redirects are re-validated.
    static const QRegularExpression kHttpsUrl(QStringLiteral(
        "^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[!-~]*)?$"));
    if (depth > 3 || !kHttpsUrl.match(url).hasMatch()) {
        qWarning() << "SessionManager: rejected remote image URL";
        imageJobFailed(prompt, rawFallback);
        return;
    }
    if (!m_imgNam)
        m_imgNam = new QNetworkAccessManager(this);
    m_imgNam->setTransferTimeout(15000);
    QNetworkRequest req{QUrl(url)};
    req.setTransferTimeout(15000);
    req.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    QNetworkReply *reply = m_imgNam->get(req);
    const int job = ++m_imgJob;
    // Hard cap on the download itself (abort mid-body if the server lies about
    // Content-Length), matching the 8 MiB source cap in imageToBase64DataUrl.
    connect(reply, &QNetworkReply::downloadProgress, this, [reply](qint64 received, qint64) {
        if (received > 8 * 1024 * 1024)
            reply->abort();
    });
    connect(reply, &QNetworkReply::finished, this, [this, reply, job, prompt, rawFallback, depth]() {
        reply->deleteLater();
        if (job != m_imgJob)
            return; // superseded by a newer switch
        const QUrl redirect = reply->attribute(QNetworkRequest::RedirectionTargetAttribute).toUrl();
        if (!redirect.isEmpty()) {
            const QString next = redirect.isRelative() ? reply->url().resolved(redirect).toString()
                                                       : redirect.toString();
            if (next.startsWith(QLatin1String("https://")))
                fetchRemoteImage(next, prompt, rawFallback, depth + 1);
            else
                imageJobFailed(prompt, rawFallback);
            return;
        }
        if (reply->error() != QNetworkReply::NoError) {
            qWarning() << "SessionManager: reference image fetch failed:" << reply->errorString();
            imageJobFailed(prompt, rawFallback);
            return;
        }
        const QByteArray data = reply->readAll();
        if (data.isEmpty() || data.size() > 8 * 1024 * 1024) {
            imageJobFailed(prompt, rawFallback);
            return;
        }
        const QString dir = QStandardPaths::writableLocation(QStandardPaths::TempLocation)
                            + QStringLiteral("/livemorph-img");
        QDir().mkpath(dir);
        // mkpath does not fix a pre-existing dir: on multi-user machines another
        // local user could pre-create this dir world-writable and plant a symlink
        // here to clobber a victim file. Force per-user 0700 (same as the
        // dev-import dir in main.cpp), and fail closed if we cannot.
        if (!QFile::setPermissions(dir, QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner)) {
            qWarning() << "SessionManager: cannot secure temp image dir" << dir;
            imageJobFailed(prompt, rawFallback);
            return;
        }
        const QString path = dir + QStringLiteral("/ref-%1-%2.img")
                                 .arg(job)
                                 .arg(QRandomGenerator::global()->generate64(), 0, 16);
        QFile f(path);
        if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate) || f.write(data) != data.size()) {
            imageJobFailed(prompt, rawFallback);
            return;
        }
        // Owner-only perms on the downloaded copy (the dir is already 0700, this
        // is defense in depth so the file itself is never group/world readable).
        f.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        f.close();
        startImageEncodeJob(path, prompt, rawFallback, true);
    });
}

void SessionManager::imageJobFailed(const QString &prompt, bool rawFallback)
{
    if (!m_active || !m_transport || !m_transport->isConnected())
        return;
    if (rawFallback) {
        // The composed prompt references a reference image the engine never
        // received — send the RAW prompt instead and surface the failure.
        qWarning() << "SessionManager: reference image unreadable — sending raw prompt";
        if (!m_prompt.trimmed().isEmpty())
            m_transport->sendPrompt(m_prompt.trimmed(), m_enhance);
        emit characterSwitchFailed();
    } else if (!prompt.isEmpty()) {
        m_transport->sendPrompt(prompt, m_enhance);
    } else {
        qWarning() << "SessionManager: reference image unreadable and no prompt";
    }
}

void SessionManager::pushActiveTargetsToProvider()
{
    if (!m_active)
        return;
    if (m_transport && m_transport->isConnected()) {
        const QString prompt = composedPrompt();
        if (!m_characterImage.isEmpty()) {
            sendCharacterImageOrPrompt(m_characterImage, prompt, true);
        } else if (!prompt.isEmpty()) {
            m_transport->sendPrompt(prompt, m_enhance);
        } else if (!m_characterId.isEmpty()) {
            m_transport->sendPrompt(m_characterId, m_enhance);
        }
        return;
    }
}


void SessionManager::stopSession()
{
    if (!m_active) return;
    qInfo() << "SessionManager: stopSession elapsed=" << m_timer.elapsed() << "ms frames=" << m_frames;
    ++m_imgJob;
    ++m_sessionGeneration;
    const bool directSession = m_directSession;
    m_active = false;
    m_sessionStartPending = false;
    m_restRotationPending = false;
    m_sessionStartGeneration = 0;
    m_sessionStartRequestId = 0;
    m_sessionAnnounced = false;
    m_dialProgressed = false;
    const QString restSessionId = m_restSessionId;
    m_restSessionId.clear();
    m_wantReconnect = false;
    m_connectingProactively = false;
    m_reconnecting = false;
    emit reconnectingChanged();
    m_reconnectAttempts = 0;
    m_reconnectGeneration = 0;
    m_reconnectTimer.stop();
    m_connectWatchdog.stop();
    m_tickTimer.stop();
    destroyNativePeer();
    if (m_transport) {
        m_transport->disconnectFromProxy();
        // Explicit disconnect clears both pending prompt and image. The
        // transport retains them across connectToProxy() for in-session
        // reconnects, but they must never seed the next fresh session.
        m_transport->sendClearImage();
    }
    if (!directSession && !restSessionId.isEmpty() && m_backend && m_auth
        && !m_auth->accessToken().isEmpty())
        m_backend->endStreamingSession(restSessionId, QStringLiteral("client"));
    if (m_status != Status::Error && m_status != Status::InsufficientCredits)
        setStatus(Status::Idle, tr("READY"));
    emit isActiveChanged();
    emit sessionStopped();
    m_timer.invalidate(); // elapsedSec() kept counting after stop
    m_watchdogTimer.invalidate();
    m_rttMs = -1;
    m_queuePosition = 0;
    m_queueSize = 0;
    emit queueChanged();
    emit statsChanged();
    emit elapsedChanged();
    // Base 3s cooldown (Qt extra) + Electron's swap-failure escalation ladder
    // (3rd failure: 15s, 4th: 60s, 5+: 300s).
    applyCooldown(qMax(3, swapFailureCooldown()));
    // Server is source of truth for balances after backend-billed morphing.
    // Direct Decart sessions neither bill LiveMorph nor perform REST cleanup.
    if (!directSession && m_auth)
        m_auth->refreshProfile();
}

int SessionManager::swapFailureCooldown() const
{
    if (m_consecutiveSwapFailures <= 2) return 0;
    if (m_consecutiveSwapFailures == 3) return 15;
    if (m_consecutiveSwapFailures == 4) return 60;
    return 300;
}

void SessionManager::setActiveCharacter(const QString &id, const QString &name,
                                        const QString &image, const QString &prompt)
{
    m_characterId = id;
    m_characterName = name.isEmpty() ? id : name;
    m_characterImage = image;
    // Always adopt the incoming prompt — otherwise switching to a character
    // with an empty prompt keeps the PREVIOUS character's prompt and the
    // composed prompt would mix both. A deselect passes ("","","","") so its
    // empty prompt still clears; but attaching a reference image with NO
    // character selected (id empty, image set) must KEEP the current prompt
    // — clearing on empty id used to wipe it (reference-image-only setup).
    if (m_prompt != prompt) {
        m_prompt = prompt;
        emit activePromptChanged();
    }
    emit activeCharacterChanged();
    if (m_active) {
        setStatus(Status::Generating, tr("APPLYING %1…").arg(m_characterName));
        if (m_transport && m_transport->isConnected()) {
            const QString prompt = composedPrompt();
            if (!m_characterImage.isEmpty())
                sendCharacterImageOrPrompt(m_characterImage, prompt, false);
            else if (!prompt.isEmpty())
                m_transport->sendPrompt(prompt, m_enhance);
        }
    }
}

void SessionManager::renameActiveCharacter(const QString &name)
{
    // Rename-only: must NOT re-push prompt/image to the provider (that would
    // restart generation mid-session) — just refresh the name views.
    if (m_characterName == name)
        return;
    m_characterName = name;
    emit activeCharacterChanged();
}

void SessionManager::commitPrompt(const QString &prompt)
{
    setActivePrompt(prompt);
    if (m_active && m_transport && m_transport->isConnected()) {
        setStatus(Status::Generating, tr("UPDATING PROMPT…"));
        m_transport->sendPrompt(composedPrompt(), m_enhance);
    }
}

void SessionManager::tickFrame()
{
    if (!m_active) return;
    // 10Hz tick, 1Hz notify: elapsedSec changes only when whole seconds
    // flip — re-evaluating QML string bindings at 10Hz was pure churn.
    const int secNow = static_cast<int>(elapsedSec());
    if (secNow != m_lastElapsedNotifySec) {
        m_lastElapsedNotifySec = secNow;
        emit elapsedChanged();
    }

    // Billing: the Rust proxy bills server-side via generation_tick — the
    // client NEVER burns locally (Electron burns via deduct-credits every
    // 10s; the old optimistic local burn drained the displayed balance during
    // connection failures until "Insufficient credits" misdiagnosed it).

    // First-frame watchdog (Electron Du = 35s): a live session that never
    // decodes a frame must not sit there billing "warmup" forever. Runs on
    // m_watchdogTimer — independent of the billable m_timer elapsed clock.
    if (m_transport && m_transport->isConnected() && m_frames == 0
        && m_watchdogTimer.isValid()
        && m_watchdogTimer.elapsed() > kFirstFrameTimeoutMs) {
        ++m_consecutiveSwapFailures;
        setStatus(Status::Error, tr("NO VIDEO RECEIVED — SESSION ENDED"), ErrorKind::NoOutput);
        emit error(tr("NO VIDEO RECEIVED WITHIN %1S — ENDING SESSION")
                       .arg(kFirstFrameTimeoutMs / 1000));
        stopSession();
        return;
    }

    // Keep-alive balance refresh (~60s): realtime balance_update pushes keep
    // the UI in sync between polls (Electron relies on the realtime profile
    // channel the same way).
    if (m_transport && m_transport->isConnected()) {
        if (!m_directSession && m_auth && (++m_tickCount % 600 == 0))
            m_auth->refreshProfile();
    }
}

void SessionManager::reportError(const QString &message)
{
    setStatus(Status::Error, message);
    emit error(message);
}
