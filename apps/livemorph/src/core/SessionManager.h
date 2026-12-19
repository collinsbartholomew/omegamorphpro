#pragma once

#include <QObject>
#include <QPointer>
#include <QString>
#include <QElapsedTimer>
#include <QTimer>
#include <QVideoSink>
#include <QImage>

class AuthManager;
class ConfigManager;
class BackendClient;
class DecartLiveKitSession;
class CameraManager;
class QNetworkAccessManager;
class QThread;
template <typename T> class QFutureWatcher;

class SessionManager : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool isActive READ isActive NOTIFY isActiveChanged)
    Q_PROPERTY(QString connectionStatus READ connectionStatus NOTIFY connectionStatusChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY statusTextChanged)
    Q_PROPERTY(double creditsPerSecond READ creditsPerSecond NOTIFY ratesChanged)
    // Effective start gate (max of server bootstrap minimum and first tick),
    // recomputed in updateRates() — QML gates the CTA from this so the UI
    // and the C++ startSession() gate can never drift apart.
    Q_PROPERTY(double minCreditsToStart READ minCreditsToStart NOTIFY ratesChanged)
    Q_PROPERTY(double elapsedSec READ elapsedSec NOTIFY elapsedChanged)
    Q_PROPERTY(int framesProcessed READ framesProcessed NOTIFY framesChanged)
    // bool view of framesProcessed>0 — notifies ONCE per session so QML
    // bindings don't re-evaluate per decoded frame.
    Q_PROPERTY(bool hasFrames READ hasFrames NOTIFY firstFrameChanged)
    Q_PROPERTY(QString activeCharacterId READ activeCharacterId NOTIFY activeCharacterChanged)
    Q_PROPERTY(QString activeCharacterName READ activeCharacterName NOTIFY activeCharacterChanged)
    Q_PROPERTY(QString activeCharacterImage READ activeCharacterImage NOTIFY activeCharacterChanged)
    Q_PROPERTY(QString activePrompt READ activePrompt NOTIFY activePromptChanged)
    Q_PROPERTY(QString scenePrompt READ scenePrompt NOTIFY scenePromptChanged)
    Q_PROPERTY(QString activeScene READ activeScene NOTIFY activeSceneChanged)
    Q_PROPERTY(bool sceneEnabled READ sceneEnabled NOTIFY sceneEnabledChanged)
    Q_PROPERTY(bool identityLockEnabled READ identityLockEnabled WRITE setIdentityLockEnabled NOTIFY identityLockChanged)
    Q_PROPERTY(bool enhancePrompts READ enhancePrompts WRITE setEnhancePrompts NOTIFY enhancePromptsChanged)
    Q_PROPERTY(bool cooldownActive READ cooldownActive NOTIFY cooldownChanged)
    Q_PROPERTY(int cooldownRemainingSec READ cooldownRemainingSec NOTIFY cooldownChanged)
    Q_PROPERTY(bool hdActive READ hdActive WRITE setHdActive NOTIFY hdActiveChanged)
    Q_PROPERTY(QString engineLabel READ engineLabel NOTIFY engineLabelChanged)
    Q_PROPERTY(bool signalingConnected READ signalingConnected NOTIFY signalingConnectedChanged)
    Q_PROPERTY(QString realtimeSessionId READ realtimeSessionId NOTIFY realtimeSessionIdChanged)
    Q_PROPERTY(QVideoSink *peerVideoSink READ peerVideoSink NOTIFY peerVideoSinkChanged)
    // Dedicated sinks for the popout / preview windows — they must NOT bind
    // peerVideoSink (a QVideoSink feeds one VideoOutput; binding it would steal
    // the stage's video). Fed the same frames via GstRtcPeer aux sinks.
    Q_PROPERTY(QVideoSink *popoutVideoSink READ popoutVideoSink NOTIFY popoutVideoSinkChanged)
    Q_PROPERTY(QVideoSink *previewVideoSink READ previewVideoSink NOTIFY previewVideoSinkChanged)
    Q_PROPERTY(double rttMs READ rttMs NOTIFY statsChanged)
    Q_PROPERTY(QString connectionQuality READ connectionQuality NOTIFY statsChanged)
    Q_PROPERTY(int queuePosition READ queuePosition NOTIFY queueChanged)
    Q_PROPERTY(int queueSize READ queueSize NOTIFY queueChanged)
    // Structured "signaling is reconnecting" flag — views must not sniff the
    // translated statusText prose for it.
    Q_PROPERTY(bool reconnecting READ isReconnecting NOTIFY reconnectingChanged)

public:
    enum class Status { Idle, Connecting, Connected, Generating, Cooldown, InsufficientCredits, Error };
    Q_ENUM(Status)
    // Discrete phase exposed to QML, so views don't sniff statusText prefixes.
    Q_PROPERTY(Status status READ statusEnum NOTIFY connectionStatusChanged)
    enum class ErrorKind { None, Connection, Stall, NoOutput, Credits, Other };
    Q_ENUM(ErrorKind)
    // Categorizes the current error (if any) so views don't regex statusText.
    Q_PROPERTY(ErrorKind errorKind READ errorKind NOTIFY connectionStatusChanged)

    explicit SessionManager(AuthManager *auth, ConfigManager *config, BackendClient *backend,
                            DecartLiveKitSession *signaling,
                            QObject *parent = nullptr);
    ~SessionManager() override;

    bool isActive() const { return m_active; }
    Status statusEnum() const { return m_status; }
    ErrorKind errorKind() const { return m_errorKind; }
    int queuePosition() const { return m_queuePosition; }
    int queueSize() const { return m_queueSize; }
    bool isReconnecting() const { return m_reconnecting; }
    QString connectionStatus() const;
    QString statusText() const { return m_statusText; }
    double creditsPerSecond() const { return m_creditsPerSec; }
    double minCreditsToStart() const { return m_minCreditsToStart; }
    double elapsedSec() const;
    int framesProcessed() const { return m_frames; }
    bool hasFrames() const { return m_frames > 0; }
    QString activeCharacterId() const { return m_characterId; }
    QString activeCharacterName() const { return m_characterName; }
    QString activeCharacterImage() const { return m_characterImage; }
    QString activePrompt() const { return m_prompt; }
    QString scenePrompt() const { return m_scenePrompt; }
    Q_INVOKABLE void setScenePrompt(const QString &p);
    Q_INVOKABLE void setActivePrompt(const QString &p);
    QString activeScene() const { return m_scene; }
    Q_INVOKABLE void setActiveScene(const QString &s);
    bool sceneEnabled() const { return m_sceneEnabled; }
    Q_INVOKABLE void setSceneEnabled(bool v);
    /// Re-apply tr() to C++-owned status text after a language switch —
    /// retranslate() only refreshes QML bindings, not C++ properties.
    Q_INVOKABLE void retranslateStatusText();
    bool identityLockEnabled() const { return m_identityLock; }
    void setIdentityLockEnabled(bool v);
    bool enhancePrompts() const { return m_enhance; }
    void setEnhancePrompts(bool v);
    bool cooldownActive() const { return m_cooldownSec > 0; }
    int cooldownRemainingSec() const { return m_cooldownSec; }
    bool hdActive() const { return m_hd; }
    void setHdActive(bool v);
    QString engineLabel() const;
    bool signalingConnected() const { return m_signalingConnected; }
    QString realtimeSessionId() const { return m_realtimeSessionId; }
    double rttMs() const { return m_rttMs; }
    QString connectionQuality() const;
    QVideoSink *peerVideoSink() const;
    QVideoSink *popoutVideoSink() const { return m_popoutSink; }
    QVideoSink *previewVideoSink() const { return m_previewSink; }
    // Qt 6.12: VideoOutput.videoSink is read-only and every VideoOutput owns
    // its sink, so an external sink can never be attached TO an output. The
    // correct direction is: read the output's own sink and feed IT from the
    // peer. These register the internal sinks of the stage / popout / preview
    // VideoOutput items with the peer's frame fan-out.
    Q_INVOKABLE void bindStageVideoOutput(QObject *videoOutput);
    Q_INVOKABLE void bindPopoutVideoOutput(QObject *videoOutput);
    Q_INVOKABLE void bindPreviewVideoOutput(QObject *videoOutput);
    Q_INVOKABLE void unbindStageVideoOutput();
    Q_INVOKABLE void unbindPopoutVideoOutput();
    Q_INVOKABLE void unbindPreviewVideoOutput();

public slots:
    void updateRates(); // public: re-run when bootstrap refreshes credit rates
    void startSession(const QString &provider, const QString &tier);
    void stopSession();
    void setActiveCharacter(const QString &id, const QString &name = {}, const QString &image = {}, const QString &prompt = {});
    // Rename-only update of the active character's display name — must NOT
    // re-push the prompt/image to the provider (that would restart
    // generation); just refreshes the name views.
    void renameActiveCharacter(const QString &name);
    void setCameraManager(CameraManager *cam);
    void commitPrompt(const QString &prompt);
    void tickFrame();
    void applyCooldown(int seconds = 3);
    void reportError(const QString &message);

signals:
    void isActiveChanged();
    void connectionStatusChanged();
    void statusTextChanged();
    void queueChanged();
    void reconnectingChanged();
    void ratesChanged();
    void elapsedChanged();
    void framesChanged();
    void firstFrameChanged();
    void activeCharacterChanged();
    void activePromptChanged();
    void scenePromptChanged();
    void activeSceneChanged();
    void sceneEnabledChanged();
    void identityLockChanged();
    void enhancePromptsChanged();
    void cooldownChanged();
    void hdActiveChanged();
    void engineLabelChanged();
    void signalingConnectedChanged();
    void realtimeSessionIdChanged();
    void statsChanged();
    void sessionStarted();
    void sessionStopped();
    void characterSwitchFailed(); // Electron stage.characterSwitchFailed
    void error(const QString &message);
    void morphFrameReady(const QImage &image);
    /// Forwarded from signaling for a native WebRTC peer to consume
    void remoteAnswerReceived(const QString &sdp);
    void remoteIceCandidateReceived(const QJsonObject &candidate);
    void remoteIceRestartRequested(const QVariantMap &turnConfig);
    void peerConnectionNeeded(const QString &model);
    void peerVideoSinkChanged();
    void popoutVideoSinkChanged();
    void previewVideoSinkChanged();

private:
    void setStatus(Status s, const QString &text = {}, ErrorKind kind = ErrorKind::Other);
    void pushActiveTargetsToProvider();
    void pushSceneToProvider();
    void wireSignaling();
    void createNativePeer();
    void destroyNativePeer();
    QString wsBaseUrl() const;
    QString sessionModel() const;
    void startRestSession(bool rotation);
    void connectDirectDecart();
    void scheduleReconnect();
    QString safeErrorMessage(const QString &message) const;
    QString composedPrompt() const;
    int swapFailureCooldown() const;
    // Reference-image pipeline: validate the source at the C++ boundary, fetch
    // https images to a capped temp file, and encode off the GUI thread, then
    // send set_image (or fall back to the raw/composed prompt).
    void sendCharacterImageOrPrompt(const QString &image, const QString &prompt, bool rawFallback);
    void startImageEncodeJob(const QString &image, const QString &prompt, bool rawFallback, bool isTempDownload);
    void fetchRemoteImage(const QString &url, const QString &prompt, bool rawFallback, int depth);
    void imageJobFailed(const QString &prompt, bool rawFallback);

    AuthManager *m_auth = nullptr;
    ConfigManager *m_config = nullptr;
    BackendClient *m_backend = nullptr;
    bool m_cameraFrameConsumer = false;
    QMetaObject::Connection m_cameraFrameConnection;
    QPointer<DecartLiveKitSession> m_transport;
    bool m_peerSignalsWired = false;
    CameraManager *m_camera = nullptr;
    // Dedicated aux sinks for the popout / preview windows (registered on the
    // peer while it lives).
    QVideoSink *m_popoutSink = nullptr;
    QVideoSink *m_previewSink = nullptr;
    // Internal sinks of the currently bound VideoOutput items (owned by those
    // items; tracked via QPointer so a destroyed window drops out safely).
    QPointer<QVideoSink> m_stageWindowSink;
    QPointer<QVideoSink> m_popoutWindowSink;
    QPointer<QVideoSink> m_previewWindowSink;

    bool m_active = false;
    // Captured at start so a settings/sign-out teardown cannot accidentally
    // turn a direct SDK session into a backend REST end (or vice versa).
    bool m_directSession = false;
    bool m_sessionStartPending = false;
    bool m_restRotationPending = false;
    bool m_sessionAnnounced = false;
    quint64 m_sessionGeneration = 0;
    quint64 m_sessionStartGeneration = 0;
    quint64 m_sessionStartRequestId = 0;
    QString m_restSessionId;
    int m_lastElapsedNotifySec = -1;
    bool m_signalingConnected = false;
    Status m_status = Status::Idle;
    ErrorKind m_errorKind = ErrorKind::None;
    int m_queuePosition = 0;
    int m_queueSize = 0;
    bool m_reconnecting = false;
    QString m_statusText = tr("READY");
    QString m_provider = QStringLiteral("decart");
    QString m_tier = QStringLiteral("standard");
    // Model bound to this intent/session. Settings changes apply to the next
    // fresh start only; reconnect rotation must never revalidate another model.
    QString m_establishedModel;
    QString m_realtimeSessionId;
    // 0.0 until the backend pushes a rate - never a client-side default rate.
    double m_creditsPerSec = 0.0;
    double m_minCreditsToStart = 0.0;
    // Billable elapsed (restarted ONLY in startSession, invalidated in
    // stopSession) — kept strictly separate from the first-frame watchdog.
    QElapsedTimer m_timer;
    // Independent first-frame watchdog: restarted on every (re)connect so a
    // dead peer is detected again, but it never touches m_timer — resetting
    // the watchdog on reconnect must not zero the billable elapsed display
    // while the server keeps billing.
    QElapsedTimer m_watchdogTimer;
    QTimer m_tickTimer;
    QTimer m_cooldownTimer;
    int m_frames = 0;
    // Coalesces framesChanged() to at most one per second: QML binds on it,
    // and a per-frame NOTIFY re-evaluates them at 30 Hz for no benefit.
    QElapsedTimer m_framesNotifyTimer;
    int m_cooldownSec = 0;
    int m_tickCount = 0; // 100ms UI ticks since session start
    bool m_hd = false;
    bool m_identityLock = false;
    bool m_enhance = true;
    bool m_sceneEnabled = false;
    QString m_characterId;
    QString m_characterName;
    QString m_characterImage;
    QString m_prompt;
    QString m_scene;
    QString m_scenePrompt;
    QTimer m_reconnectTimer;
    quint64 m_reconnectGeneration = 0;
    // Matches the Decart SDK's 60s signaling handshake deadline. Queue updates
    // restart it; it is armed only for an actual dial, never while REST is pending.
    QTimer m_connectWatchdog;
    bool m_dialProgressed = false;
    QNetworkAccessManager *m_imgNam = nullptr;
    QPointer<QFutureWatcher<QString>> m_imgWatcher;
    int m_imgJob = 0; // single-flight token: only the newest image job may send
    int m_reconnectAttempts = 0;
    // Per-session reconnect total: m_reconnectAttempts resets on every
    // successful connect, so without this a stalling engine loops forever.
    int m_sessionReconnects = 0;
    bool m_wantReconnect = false;
    bool m_connectingProactively = false; // self-issued connect — its induced disconnect must not re-arm the ladder
    int m_consecutiveSwapFailures = 0;   // Electron swap-failure ladder 0/15/60/300s
    double m_rttMs = -1;                  // cached from GstRtcPeer stats pump
    static const int kMaxReconnectAttempts = 5;
    static const int kConnectTimeoutMs = 60000;
    static const int kFirstFrameTimeoutMs = 35000; // Electron no-output watchdog (Du)
};
