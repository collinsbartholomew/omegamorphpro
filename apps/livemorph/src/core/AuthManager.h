#pragma once

class QWebSocket;
class QUrl;

#include <QObject>
#include <QString>
#include <QStringList>
#include <QCryptographicHash>
#include <QVariantMap>
#include <QNetworkAccessManager>
#include <QTimer>

class ConfigManager;
class BackendClient;

/**
 * AuthManager — production JWT auth against the Rust backend.
 *
 * Flows:
 *  1) Magic link / OTP: requestOtp(email) → verifyOtp(email, code) → JWT
 *  2) Password:        signInWithEmail / signUp → JWT
 *  3) Restore:         access + refresh from QSettings; auto-refresh before expiry
 *
 * Tokens are pushed to BackendClient so all authenticated API calls carry Bearer.
 */
class AuthManager : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool isAuthenticated READ isAuthenticated NOTIFY authenticatedChanged)
    Q_PROPERTY(bool isLoading READ isLoading NOTIFY isLoadingChanged)
    Q_PROPERTY(bool googleAuthAvailable READ googleAuthAvailable NOTIFY googleAvailableChanged)
    Q_PROPERTY(QString errorMessage READ errorMessage NOTIFY errorMessageChanged)
    Q_PROPERTY(QString displayName READ displayName NOTIFY profileChanged)
    Q_PROPERTY(QString email READ email NOTIFY profileChanged)
    Q_PROPERTY(QString avatarUrl READ avatarUrl NOTIFY profileChanged)
    Q_PROPERTY(double creditBalance READ creditBalance NOTIFY profileChanged)
    Q_PROPERTY(double bonusBalance READ bonusBalance NOTIFY profileChanged)
    Q_PROPERTY(QString tier READ tier NOTIFY profileChanged)
    Q_PROPERTY(QString plan READ plan NOTIFY profileChanged)
    Q_PROPERTY(QString userId READ userId NOTIFY profileChanged)
    // NOTE: the access token is deliberately NOT a Q_PROPERTY — no QML code
    // needs it (signaling gets it via C++), and a QML-readable JWT is a XSS/CSP
    // blast-radius waiting to happen. C++ uses the plain getter below.
    Q_PROPERTY(bool otpSent READ otpSent NOTIFY otpSentChanged)
    Q_PROPERTY(int otpCooldownSecs READ otpCooldownSecs NOTIFY otpCooldownChanged)
    Q_PROPERTY(int otpCodeLength READ otpCodeLength NOTIFY otpCodeLengthChanged)
    Q_PROPERTY(bool rateLimited READ rateLimited NOTIFY rateLimitedChanged)
    Q_PROPERTY(int rateLimitSecs READ rateLimitSecs NOTIFY rateLimitedChanged)
    Q_PROPERTY(QString pendingEmail READ pendingEmail NOTIFY otpSentChanged)

public:
    explicit AuthManager(ConfigManager *config, BackendClient *backend, QObject *parent = nullptr);
    BackendClient *backend() const { return m_backend; }

    bool isAuthenticated() const { return m_authenticated; }
    bool googleAuthAvailable() const { return m_googleAvailable; }
    bool isLoading() const { return m_loading; }
    QString errorMessage() const { return m_error; }
    QString displayName() const { return m_displayName; }
    QString email() const { return m_email; }
    QString avatarUrl() const { return m_avatarUrl; }
    double creditBalance() const { return m_creditBalance; }
    double bonusBalance() const { return m_bonusBalance; }
    QString tier() const { return m_tier; }
    QString plan() const { return m_plan; }
    bool hdEntitled() const {
        // Exact mirror of backend User::hd_entitled, including case-sensitive
        // matching and the eligible plan fallback.
        static const QStringList allowed{QStringLiteral("starter"), QStringLiteral("pro"), QStringLiteral("mid"),
                                         QStringLiteral("creator"), QStringLiteral("premium"), QStringLiteral("elite")};
        return allowed.contains(m_tier) || allowed.contains(m_plan);
    }
    QString userId() const { return m_userId; }
    QString accessToken() const { return m_accessToken; }
    int refreshIntervalMs() const { return m_refreshTimer.interval(); }
    bool otpSent() const { return m_otpSent; }
    int otpCooldownSecs() const { return m_otpCooldownSecs; }
    int otpCodeLength() const { return m_otpCodeLength; }
    bool rateLimited() const { return m_rateLimited; }
    int rateLimitSecs() const { return m_rateLimitSecs; }
    QString pendingEmail() const { return m_pendingEmail; }
    /// Stable backend code of the last force_disconnect (empty if none) — lets
    /// callers pick an explicit lock reason instead of sniffing display text.
    QString lastForceDisconnectCode() const { return m_lastForceDisconnectCode; }

    /// Shared email-syntax check (used by the auth view instead of a local heuristic).
    Q_INVOKABLE bool isValidEmail(const QString &email) const;
    /// OAuth authorization is HTTPS everywhere except explicit IP/localhost
    /// loopback development endpoints. Credentials and non-web schemes are
    /// never handed to the OS URL handler.
    static bool isAllowedOAuthAuthorizationUrl(const QUrl &url);

public slots:
    /// Step 1 of magic-link: POST /auth/otp/request
    void requestOtp(const QString &email);
    /// Step 2: POST /auth/otp/verify  { email, code }
    void verifyOtp(const QString &email, const QString &code);
    /// Password login: POST /auth/login
    void signInWithEmail(const QString &email, const QString &password);
    void signInWithGoogle();
    void applyOAuthTokens(const QString &accessToken, const QString &refreshToken,
                         qint64 expiresIn = 3600, const QString &email = {});
    void exchangeOAuthTicket(const QString &ticket);
    /// Register: POST /auth/register
    void signUp(const QString &email, const QString &password, const QString &displayName = {});
    /// Password reset: POST /auth/password-reset-request
    void requestPasswordReset(const QString &email);
    /// Password reset: POST /auth/password-reset
    void completePasswordReset(const QString &token, const QString &email, const QString &password);
    void signOut();
    void logoutAllDevices();
    void deleteAccount();
    void exportData();
    void refreshProfile();
    void refreshTokens();
    void connectBalanceSocket();
    void disconnectBalanceSocket();
    /// One explicit re-arm for a platform-capacity dismissal. Security and
    /// credit locks cannot use this path, and each capacity event gets one try.
    void reconnectBalanceSocketAfterCapacity();
    void clearError();
    void resetOtpFlow();
    /// Apply balance after payment verify
    void applyBalance(double credits, double bonus);

    /// True only when `state` matches the in-flight Google OAuth nonce —
    /// deep-link callbacks must be rejected on mismatch (session fixation).
    /// Constant-time compare: the nonce is a secret-ish value.
    bool verifyGoogleState(const QString &state) const {
        if (m_googleOAuthState.isEmpty())
            return false;
        return QCryptographicHash::hash(state.toUtf8(), QCryptographicHash::Sha256)
            == QCryptographicHash::hash(m_googleOAuthState.toUtf8(), QCryptographicHash::Sha256);
    }

signals:
    void authenticatedChanged();
    void isLoadingChanged();
    void errorMessageChanged();
    void dataExported(const QString &path);
    void profileChanged();
    void tokensChanged();
    void otpSentChanged();
    void otpCooldownChanged();
    void otpCodeLengthChanged();
    void rateLimitedChanged();
    void signedIn();
    void signingOut();
    void signedOut();
    void forceDisconnected(const QString &reason);
    void otpRequested(const QString &email);
    void passwordResetRequested();
    void passwordResetComplete();
    void googleOAuthStarted(const QString &authorizationUrl);
    void googleAvailableChanged();

private:
    void setLoading(bool v);
    void setError(const QString &msg);
    void applyAuthResponse(const QJsonObject &obj);
    void applyUserObject(const QJsonObject &user);
    void persistSession();
    void restoreSession();
    void clearSessionLocal();
    void pushTokenToBackend();
    void startRefreshTimer(qint64 expiresInSecs);
    /// retryAfterSecs: server-provided Retry-After (seconds) for 429s, -1 when
    /// absent — the lockout window must follow the server, not a hardcoded 60.
    void handleHttpError(int status, const QByteArray &body, int retryAfterSecs = -1);
    /// Map the backend's stable `error` code to a local translatable string;
    /// fall back to the raw server message only for unknown codes.
    QString translatedServerError(int status, const QByteArray &body) const;
    void startGooglePoll();
    void scheduleBalanceReprobe();

    ConfigManager *m_config = nullptr;
    BackendClient *m_backend = nullptr;
    QNetworkAccessManager m_nam;
    QTimer m_refreshTimer;
    QWebSocket *m_balanceSocket = nullptr;
    QTimer m_balancePingTimer;
    int m_balanceWsAttempts = 0;
    bool m_balanceSuppressReconnect = false;
    bool m_balanceReprobePending = false;
    bool m_capacityReconnectUsed = false;
    QTimer m_otpCooldownTimer;
    QTimer m_rateLimitTimer;
    QTimer m_googlePollTimer;
    QMetaObject::Connection m_googlePollConnection;
    int m_googlePollAttempts = 0;

    bool m_authenticated = false;
    /// Fence for in-flight requests: signOut() bumps this epoch; late replies
    /// captured the old epoch and bail instead of resurrecting auth state.
    quint64 m_authEpoch = 0;
    /// Shared throttle for billing-driven disk writes (one persist / 2s max).
    qint64 m_lastPersistMs = 0;
    bool m_googleAvailable = false;
    bool m_refreshInFlight = false;
    quint64 m_refreshRequestId = 0;
    bool m_oauthExchangeInFlight = false; // re-entrancy guard for the OAuth ticket exchange
    bool m_loading = false;
    /// Refcount behind isLoading(): overlapping requests (Google start →
    /// ticket exchange, OTP resend) must not clear the spinner while another
    /// request is still in flight.
    int m_loadingOps = 0;
    quint64 m_loadingEpoch = 0;
    bool m_otpSent = false;
    int m_otpCooldownSecs = 0;
    int m_otpCodeLength = 8;
    bool m_rateLimited = false;
    int m_rateLimitSecs = 0;
    QString m_error;
    QString m_userId;
    QString m_email;
    QString m_pendingEmail;
    QString m_displayName;
    QString m_avatarUrl;
    QString m_accessToken;
    QString m_refreshToken;
    double m_creditBalance = 0;
    double m_bonusBalance = 0;
    QString m_tier = QStringLiteral("free");
    QString m_plan;
    QString m_googleOAuthState;
    QString m_googleOAuthVerifier; // PKCE-style secret from /start, required at /exchange
    QString m_lastForceDisconnectCode; // stable backend code of the last force_disconnect
};
