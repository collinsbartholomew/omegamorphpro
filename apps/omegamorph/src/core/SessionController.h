#pragma once

#include <QDateTime>
#include <QJsonObject>
#include <QObject>
#include <QPointer>
#include <QSet>
#include <QString>
#include <QTimer>
#include <QVariantMap>

class ApiClient;
class MediaController;
class RealtimeSignaling;
struct ApiResult;

class SessionController final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(SessionController)

    Q_PROPERTY(State state READ state NOTIFY stateChanged)
    Q_PROPERTY(QString stateName READ stateName NOTIFY stateChanged)
    Q_PROPERTY(QString connectionStatus READ stateName NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY statusTextChanged)
    Q_PROPERTY(bool active READ isActive NOTIFY activeChanged)
    Q_PROPERTY(bool isActive READ isActive NOTIFY activeChanged)
    Q_PROPERTY(bool connected READ isConnected NOTIFY connectedChanged)
    Q_PROPERTY(bool reconnecting READ isReconnecting NOTIFY stateChanged)
    Q_PROPERTY(bool canReconnectNow READ canReconnectNow NOTIFY reconnectAvailabilityChanged)
    Q_PROPERTY(bool applicationActive READ isApplicationActive NOTIFY applicationLifecycleChanged)
    Q_PROPERTY(bool suspended READ isSuspended NOTIFY applicationLifecycleChanged)
    Q_PROPERTY(bool canStart READ canStart NOTIFY activeChanged)
    Q_PROPERTY(QString sessionId READ sessionId NOTIFY sessionIdChanged)
    Q_PROPERTY(QString realtimeSessionId READ realtimeSessionId NOTIFY realtimeSessionIdChanged)
    Q_PROPERTY(QString model READ model WRITE setModel NOTIFY modelChanged)
    Q_PROPERTY(QString characterId READ characterId WRITE setCharacterId NOTIFY characterIdChanged)
    Q_PROPERTY(QString tier READ tier WRITE setTier NOTIFY tierChanged)
    Q_PROPERTY(bool fastMode READ fastMode WRITE setFastMode NOTIFY tierChanged)
    Q_PROPERTY(bool fastHd READ fastHd WRITE setFastHd NOTIFY tierChanged)
    Q_PROPERTY(QString prompt READ prompt WRITE setPrompt NOTIFY promptChanged)
    Q_PROPERTY(QString referenceImage READ referenceImage WRITE setReferenceImage NOTIFY referenceImageChanged)
    Q_PROPERTY(bool enhancePrompt READ enhancePrompt WRITE setEnhancePrompt NOTIFY enhancePromptChanged)
    Q_PROPERTY(int queuePosition READ queuePosition NOTIFY queueChanged)
    Q_PROPERTY(int queueSize READ queueSize NOTIFY queueChanged)
    Q_PROPERTY(bool generating READ isGenerating NOTIFY stateChanged)
    Q_PROPERTY(double generationSeconds READ generationSeconds NOTIFY generationChanged)
    Q_PROPERTY(quint64 framesReceived READ framesReceived NOTIFY framesChanged)
    Q_PROPERTY(bool hasFirstFrame READ hasFirstFrame NOTIFY firstFrameChanged)
    Q_PROPERTY(int reconnectAttempt READ reconnectAttempt NOTIFY reconnectAttemptChanged)
    Q_PROPERTY(int maxReconnectAttempts READ maxReconnectAttempts CONSTANT)
    Q_PROPERTY(bool idleConfirmationOpen READ isIdleConfirmationOpen NOTIFY idleConfirmationChanged)
    Q_PROPERTY(int idleSecondsRemaining READ idleSecondsRemaining NOTIFY idleConfirmationChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY errorChanged)
    Q_PROPERTY(QString errorCode READ errorCode NOTIFY errorChanged)
    Q_PROPERTY(double creditsPerSecond READ creditsPerSecond NOTIFY billingChanged)
    Q_PROPERTY(double availableCredits READ availableCredits NOTIFY billingChanged)
    Q_PROPERTY(double roundTripTimeMs READ roundTripTimeMs NOTIFY statsChanged)
    Q_PROPERTY(QString connectionQuality READ connectionQuality NOTIFY statsChanged)

public:
    enum class State {
        Idle,
        Connecting,
        Connected,
        Generating,
        Reconnecting,
        InsufficientCredits,
        Error,
        Maintenance
    };
    Q_ENUM(State)

    explicit SessionController(ApiClient *api, RealtimeSignaling *signaling,
                               MediaController *media, QObject *parent = nullptr);
    ~SessionController() override;

    State state() const { return m_state; }
    QString stateName() const;
    QString statusText() const { return m_statusText; }
    bool isActive() const { return m_active; }
    bool isConnected() const { return m_signalingConnected; }
    bool isReconnecting() const { return m_state == State::Reconnecting; }
    bool canReconnectNow() const { return m_canReconnectNow; }
    bool isApplicationActive() const { return m_applicationActive; }
    bool isSuspended() const { return m_applicationSuspended; }
    bool canStart() const { return !m_active; }
    QString sessionId() const { return m_intentSessionId; }
    QString realtimeSessionId() const { return m_realtimeSessionId; }
    QString model() const { return m_model; }
    QString characterId() const { return m_characterId; }
    QString tier() const { return m_fastHd ? QStringLiteral("hd") : QStringLiteral("standard"); }
    bool fastMode() const { return m_fastHd; }
    bool fastHd() const { return m_fastHd; }
    QString prompt() const { return m_prompt; }
    QString referenceImage() const { return m_referenceImage; }
    bool enhancePrompt() const { return m_enhancePrompt; }
    int queuePosition() const { return m_queuePosition; }
    int queueSize() const { return m_queueSize; }
    bool isGenerating() const { return m_state == State::Generating; }
    double generationSeconds() const { return m_generationSeconds; }
    quint64 framesReceived() const { return m_framesReceived; }
    bool hasFirstFrame() const { return m_framesReceived > 0; }
    int reconnectAttempt() const { return m_reconnectAttempt; }
    static constexpr int maxReconnectAttempts() { return 5; }
    bool isIdleConfirmationOpen() const { return m_idleConfirmationOpen; }
    int idleSecondsRemaining() const { return m_idleSecondsRemaining; }
    QString lastError() const { return m_lastError; }
    QString errorCode() const { return m_errorCode; }
    double creditsPerSecond() const { return m_creditsPerSecond; }
    double availableCredits() const { return m_availableCredits; }
    double roundTripTimeMs() const { return m_roundTripTimeMs; }
    QString connectionQuality() const { return m_connectionQuality; }

    void setAccessToken(const QString &token);

public slots:
    // Live balance push from the authenticated balance channel. The session
    // gates its local insufficient-credit state on this value.
    void setAvailableCredits(double credits);
    // Platform bootstrap snapshot used to authorize and canonicalize realtime
    // session-start and same-intent credential rotation requests.
    void setBootstrap(const QVariantMap &bootstrap) { m_bootstrap = bootstrap; }
    bool startSession(const QString &model = {}, const QString &characterId = {},
                      const QString &tier = {});
    bool start();
    void stopSession(const QString &reason = QStringLiteral("user"));
    void stop();
    void reconnect();
    void clearError();

    void setModel(const QString &model);
    void setCharacterId(const QString &characterId);
    void setTier(const QString &tier);
    void setFastMode(bool enabled);
    void setFastHd(bool enabled);
    void setPrompt(const QString &prompt);
    void setReferenceImage(const QString &base64Image);
    void clearReferenceImage();
    void setEnhancePrompt(bool enabled);
    bool commitPrompt();
    bool commitPrompt(const QString &prompt);
    bool submitPrompt();
    bool submitPrompt(const QString &prompt);

    void setApplicationActive(bool active);
    void setBackgrounded(bool backgrounded);
    // Preferred application hook: Active/Inactive are foreground, Hidden is
    // backgrounded, and Suspended defers transport work until a later resume.
    void setApplicationState(Qt::ApplicationState state);
    void setSuspended(bool suspended);
    void requestIdleConfirmation();
    void confirmActive();
    void notifyUserActivity();
    void notifyFirstFrame();
    void reportError(const QString &message, const QString &code = {});

signals:
    void stateChanged();
    void statusTextChanged();
    void activeChanged();
    void connectedChanged();
    void sessionIdChanged();
    void realtimeSessionIdChanged();
    void modelChanged();
    void characterIdChanged();
    void tierChanged();
    void promptChanged();
    void referenceImageChanged();
    void enhancePromptChanged();
    void queueChanged();
    void generationChanged();
    void framesChanged();
    void firstFrameChanged();
    void reconnectAttemptChanged();
    void reconnectAvailabilityChanged();
    void idleConfirmationChanged();
    void applicationLifecycleChanged();
    void errorChanged();
    void billingChanged();
    void statsChanged();
    void sessionStarted(const QString &sessionId);
    void sessionStopped(const QString &reason);
    void sessionReady();
    void errorOccurred(const QString &message, const QString &code);
    void insufficientCredits(const QString &message);
    void commandRejected(const QString &command, const QString &message);
    void idleTimedOut();

    friend class SessionControllerIntegrationTest;
    friend class RecoveryRemediationTest;
    friend class FrontendIntegrationTest;
    friend class MemoryStressIntegrationTest;

private slots:
    void onRequestFinished(quint64 operationId, const ApiResult &result);
    void onSignalingConnectedChanged();
    void onSignalingError(const QString &message, const QString &code);
    void onGenerationStarted();
    void onGenerationTick(double seconds);
    void onGenerationEnded(double seconds, const QString &reason);
    void onQueuePositionChanged(int position, int queueSize);
    void onMediaConnectionChanged();
    void onMediaStats(const QVariantMap &stats);
    void onFirstFrameTimeout();
    void onConnectTimeout();
    void onHandshakeRotationTimeout();

private:
    static QString nameForState(State state);
    static bool isSessionStartResult(const ApiResult &result);
    static bool isInsufficientCredits(const QString &code, const QString &message);
    static bool isMaintenance(const QString &code, const QString &message);
    static bool isTerminalError(const QString &code, const QString &message);
    static QString normalizedReferenceImage(const QString &image);

    void wireServices();
    void onServiceDestroyed();
    void configureTimers();
    void setState(State state, const QString &statusText = {});
    void setError(const QString &message, const QString &code);
    void clearErrorState();
    void setReconnectAttempt(int attempt);
    void updateReconnectAvailability();
    void setIdleConfirmation(bool open, int seconds = 0);
    void setQueue(int position, int size);
    void setGenerationSeconds(double seconds);
    void resetTelemetry();
    void rejectRealtimeSelection(const QString &modelId, bool fastHd, const QString &reason);
    bool requestInitialCredential();
    void requestCredentialRotation();
    void scheduleHandshakeRotation(const QDateTime &expiry);
    void stopHandshakeRotation();
    void cancelStartRequest();
    void endIntent(const QString &sessionId, const QString &reason);
    void discardSupersededIntent(const ApiResult &result);
    void openSignaling();
    void disconnectSignaling();
    void scheduleReconnect();
    void updateApplicationLifecycle(bool active, bool suspended);
    void suspendSession();
    void resumeSession();
    void applyTargets();
    bool sendPromptNow();
    void stopMediaForTeardown(const QString &reason);
    void cleanup(const QString &reason);
    void terminate(State state, const QString &message, const QString &code,
                   const QString &reason);

    QPointer<ApiClient> m_api;
    QPointer<RealtimeSignaling> m_signaling;
    QPointer<MediaController> m_media;

    State m_state = State::Idle;
    QString m_statusText = tr("Ready");
    bool m_active = false;
    bool m_signalingConnected = false;
    bool m_answerReceived = false;
    bool m_sessionAnnounced = false;
    bool m_targetsDirty = true;
    bool m_startPending = false;
    bool m_starting = false;
    bool m_canReconnectNow = false;
    bool m_dialActive = false;
    bool m_ignoreSignalingDisconnect = false;
    bool m_cleaningUp = false;
    bool m_applicationActive = true;
    bool m_applicationSuspended = false;
    bool m_reconnectOnResume = false;
    bool m_idleConfirmationOpen = false;
    quint64 m_lifecycle = 0;
    quint64 m_startOperation = 0;
    int m_reconnectAttempt = 0;
    int m_idleSecondsRemaining = 0;

    QString m_intentSessionId;
    QSet<QString> m_endedIntentIds;
    QString m_realtimeSessionId;
    QString m_realtimeUrl;
    QString m_realtimeCredential;
    QVariantMap m_bootstrap;
    QString m_model = QStringLiteral("lucy-2.6");
    QString m_characterId;
    bool m_fastHd = false;
    QString m_prompt;
    QString m_referenceImage;
    bool m_enhancePrompt = true;

    int m_queuePosition = 0;
    int m_queueSize = 0;
    double m_generationSeconds = 0.0;
    quint64 m_framesReceived = 0;
    quint64 m_notifiedFramesReceived = 0;
    double m_creditsPerSecond = 0.0;
    double m_availableCredits = 0.0;
    double m_roundTripTimeMs = -1.0;
    QString m_connectionQuality = QStringLiteral("unknown");
    QString m_lastError;
    QString m_errorCode;

    QDateTime m_handshakeExpiry;
    QTimer m_reconnectTimer;
    QTimer m_firstFrameTimer;
    QTimer m_framesChangedTimer;
    QTimer m_connectTimer;
    QTimer m_idleTimer;
    QTimer m_promptTimer;
    QTimer m_handshakeTimer;

    static constexpr int kFirstFrameTimeoutMs = 35000;
    static constexpr int kFramesChangedIntervalMs = 100;
    static constexpr int kConnectTimeoutMs = 30000;
    static constexpr int kIdleTimeoutSeconds = 30;
    static constexpr int kPromptDebounceMs = 500;
    static constexpr int kHandshakeRotationPercent = 80;
    static constexpr int kHandshakeDeferMs = 1000;
    static constexpr int kMinimumHandshakeRotationMs = 50;
    static constexpr int kMaximumHandshakeRotationMs = 600000;
    static constexpr int kMaxPromptCharacters = 3500;
    static constexpr int kMaxReferenceCharacters = 6 * 1024 * 1024;
};
