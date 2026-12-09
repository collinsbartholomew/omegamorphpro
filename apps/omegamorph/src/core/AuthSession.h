#pragma once

#include "services/ApiClient.h"

#include <QObject>
#include <QPointer>
#include <QString>
#include <QTimer>
#include <QUrl>
#include <QVariantMap>

#include <functional>

class AuthSession final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(AuthSession)

    Q_PROPERTY(bool ready READ isReady NOTIFY readyChanged)
    Q_PROPERTY(bool authenticated READ isAuthenticated NOTIFY authenticatedChanged)
    Q_PROPERTY(bool busy READ isBusy NOTIFY busyChanged)
    Q_PROPERTY(bool loading READ isBusy NOTIFY busyChanged)
    Q_PROPERTY(bool restoring READ isRestoring NOTIFY restoringChanged)
    Q_PROPERTY(bool hasStoredSession READ hasStoredSession NOTIFY storedSessionChanged)
    Q_PROPERTY(QString errorMessage READ errorMessage NOTIFY errorChanged)
    Q_PROPERTY(QString errorCode READ errorCode NOTIFY errorChanged)
    Q_PROPERTY(QVariantMap profile READ profile NOTIFY profileChanged)
    Q_PROPERTY(QVariantMap account READ profile NOTIFY profileChanged)
    Q_PROPERTY(QString userId READ userId NOTIFY profileChanged)
    Q_PROPERTY(QString email READ email NOTIFY profileChanged)
    Q_PROPERTY(QString displayName READ displayName NOTIFY profileChanged)
    Q_PROPERTY(QString avatarUrl READ avatarUrl NOTIFY profileChanged)
    Q_PROPERTY(QString tier READ tier NOTIFY profileChanged)
    Q_PROPERTY(QString plan READ plan NOTIFY profileChanged)
    Q_PROPERTY(double creditBalance READ creditBalance NOTIFY profileChanged)
    Q_PROPERTY(double bonusBalance READ bonusBalance NOTIFY profileChanged)
    Q_PROPERTY(double totalBalance READ totalBalance NOTIFY profileChanged)
    Q_PROPERTY(bool otpCodeSent READ isOtpCodeSent NOTIFY otpStateChanged)
    Q_PROPERTY(QString pendingOtpEmail READ pendingOtpEmail NOTIFY otpStateChanged)
    Q_PROPERTY(bool googleAuthAvailable READ isGoogleAuthAvailable NOTIFY googleAuthAvailabilityChanged)
    Q_PROPERTY(bool googleAuthPending READ isGoogleAuthPending NOTIFY googleAuthPendingChanged)

public:
    explicit AuthSession(ApiClient *api, QObject *parent = nullptr);
    ~AuthSession() override;

    bool isReady() const { return m_ready; }
    bool isAuthenticated() const { return m_authenticated; }
    bool isBusy() const { return m_busy; }
    bool isRestoring() const { return m_restoring; }
    bool hasStoredSession() const { return m_hasStoredSession; }
    bool refreshInFlight() const { return m_refreshOperation != 0; }
    QString errorMessage() const { return m_errorMessage; }
    QString errorCode() const { return m_errorCode; }
    QVariantMap profile() const { return m_profile; }
    QString userId() const;
    QString email() const;
    QString displayName() const;
    QString avatarUrl() const;
    QString tier() const;
    QString plan() const;
    double creditBalance() const;
    double bonusBalance() const;
    double totalBalance() const;
    bool isOtpCodeSent() const { return m_otpCodeSent; }
    QString pendingOtpEmail() const { return m_pendingOtpEmail; }
    bool isGoogleAuthAvailable() const { return m_googleAuthAvailable; }
    bool isGoogleAuthPending() const { return m_googleAuthPending; }
    quint64 tokenEpoch() const { return m_tokenEpoch; }
    QString accessToken() const { return m_accessToken; }
    std::function<QString()> tokenProvider() const;
    ApiClient *apiClient() const { return m_api; }
    // The audience claim of an access token, read without verifying the
    // signature. The shipped client uses one parser for the tenant check.
    static QString accessTokenAudience(const QString &token);

public slots:
    quint64 registerAccount(const QString &email, const QString &password,
                            const QString &displayName, bool acceptedTerms,
                            const QString &referralCode = {});
    quint64 login(const QString &email, const QString &password);
    quint64 restoreSession();
    quint64 refreshSession();
    quint64 requestPasswordReset(const QString &email);
    quint64 resetPassword(const QString &token, const QString &password,
                          const QString &email = {});
    quint64 requestOtpCode(const QString &email);
    quint64 verifyOtpCode(const QString &email, const QString &code);
    quint64 refreshGoogleAuthAvailability();
    quint64 startGoogleAuth();
    quint64 pollGoogleAuth();
    quint64 exchangeGoogleAuth(const QString &ticket, const QString &verifier);
    void cancelGoogleAuth();
    quint64 logout();
    quint64 logoutAll();
    void clearError();
    void shutdown();
    void rejectTenantMismatch(const QString &reason = {});

signals:
    void readyChanged();
    void authenticatedChanged();
    void busyChanged();
    void restoringChanged();
    void storedSessionChanged();
    void errorChanged();
    void profileChanged();
    void tokenEpochChanged(quint64 epoch);
    void tokensChanged();
    void signedIn();
    void signedOut();
    void sessionExpired();
    void registrationCompleted();
    void loginCompleted();
    void refreshCompleted(bool success);
    void passwordResetRequested();
    void passwordResetCompleted();
    void otpCodeRequested(const QString &email);
    void otpCodeVerified();
    void otpStateChanged();
    void googleAuthAvailabilityChanged();
    void googleAuthPendingChanged();
    void googleAuthUrlReceived(const QUrl &url);
    void googleAuthFailed(const QString &message);
    void logoutCompleted(bool serverConfirmed);
    void logoutAllCompleted(bool success);

private slots:
    void handleRequestFinished(quint64 operationId, const ApiResult &result);
    void handleRefreshRequired(quint64 tokenEpoch);
    void pollGoogleAuthTick();

private:
    quint64 beginCredential(bool registration, const QString &email, const QString &password,
                            const QString &displayName, bool acceptedTerms,
                            const QString &referralCode);
    quint64 beginRefresh(bool restoring);
    void handleCredentialFinished(quint64 operationId, const ApiResult &result);
    void handleOtpRequestFinished(const ApiResult &result, quint64 epoch);
    void handleOtpVerifyFinished(const ApiResult &result, quint64 epoch);
    void handleGoogleStatusFinished(const ApiResult &result, quint64 epoch);
    void handleGoogleStartFinished(const ApiResult &result, quint64 epoch);
    void handleGooglePollFinished(const ApiResult &result, quint64 epoch);
    void handleGoogleExchangeFinished(const ApiResult &result, quint64 epoch);
    void setGoogleAuthPending(bool pending);
    void stopGooglePolling();
    void setOtpCodeSent(bool sent, const QString &email = {});
    void handleResetFinished(const ApiResult &result, bool completion, quint64 epoch);
    void handleLogoutAllFinished(const ApiResult &result, quint64 epoch);
    void handleProfileFinished(const ApiResult &result, quint64 epoch);
    void handleApiIdentityChanged();
    void fetchCurrentProfile();
    void setReady(bool ready);
    void setRestoring(bool restoring);
    void setBusy(bool busy);
    void updateBusy();
    void setStoredSession(bool stored);
    void setError(const QString &code, const QString &message);
    void setResultError(const ApiResult &result, const QString &fallback = {});
    bool applyAuthPayload(const QVariantMap &payload, bool requireCurrentIdentity,
                          quint64 expectedEpoch);
    bool applyProfile(const QVariantMap &candidate);
    void publishAccessToken(const QString &token, quint64 expectedEpoch);
    bool persistRefreshToken();
    void loadCachedProfile();
    void clearCachedProfile();
    void clearSession(bool expired = true, bool preserveLogout = false);
    void scheduleRefresh(qint64 expiresInSeconds);
    void finishRestore();
    QString sanitizedMessage(QString message) const;
    bool isCurrentEpoch(quint64 epoch) const;
    static bool validSecret(const QString &value);

    QPointer<ApiClient> m_api;
    QTimer m_refreshTimer;
    QTimer m_googlePollTimer;
    QVariantMap m_profile;
    QString m_errorMessage;
    QString m_errorCode;
    QString m_accessToken;
    QString m_refreshToken;
    quint64 m_epoch = 1;
    quint64 m_tokenEpoch = 0;
    quint64 m_refreshOperation = 0;
    quint64 m_refreshEpoch = 0;
    quint64 m_credentialOperation = 0;
    quint64 m_credentialEpoch = 0;
    quint64 m_resetOperation = 0;
    quint64 m_resetEpoch = 0;
    quint64 m_logoutOperation = 0;
    quint64 m_logoutEpoch = 0;
    quint64 m_logoutAllOperation = 0;
    quint64 m_logoutAllEpoch = 0;
    quint64 m_profileOperation = 0;
    quint64 m_profileEpoch = 0;
    quint64 m_otpRequestOperation = 0;
    quint64 m_otpRequestEpoch = 0;
    quint64 m_otpVerifyOperation = 0;
    quint64 m_otpVerifyEpoch = 0;
    quint64 m_googleStatusOperation = 0;
    quint64 m_googleStatusEpoch = 0;
    quint64 m_googleStartOperation = 0;
    quint64 m_googleStartEpoch = 0;
    quint64 m_googlePollOperation = 0;
    quint64 m_googlePollEpoch = 0;
    quint64 m_googleExchangeOperation = 0;
    quint64 m_googleExchangeEpoch = 0;
    QString m_pendingOtpEmail;
    QString m_googleState;
    QString m_googleVerifier;
    int m_googlePollAttempts = 0;
    bool m_otpCodeSent = false;
    bool m_googleAuthAvailable = false;
    bool m_googleAuthPending = false;
    bool m_credentialRegistration = false;
    bool m_resetCompletion = false;
    bool m_ready = false;
    bool m_authenticated = false;
    bool m_busy = false;
    bool m_restoring = false;
    bool m_hasStoredSession = false;
    bool m_refreshRestoring = false;
    bool m_shuttingDown = false;
    bool m_shutdownDraining = false;
};
