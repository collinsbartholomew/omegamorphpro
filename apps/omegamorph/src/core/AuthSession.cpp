#include "AuthSession.h"

#include "SecureStore.h"

#include <QByteArray>
#include <QCoreApplication>
#include <QDateTime>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonValue>
#include <QRegularExpression>
#include <QSettings>

#include <algorithm>
#include <cmath>
#include <limits>

namespace {
const QString kRefreshKey = QStringLiteral("auth.refresh.v1");
const QString kProfileKey = QStringLiteral("auth/publicProfile");
constexpr int kShutdownRefreshDrainMs = 3000;
// Google sign-in polls the server while the user completes consent in the
// browser; the attempt bound keeps a dead tab from polling forever.
constexpr int kGooglePollIntervalMs = 1500;
constexpr int kGooglePollAttempts = 40;

QString boundedText(const QVariant &value, qsizetype maximum)
{
    QString text = value.toString().trimmed();
    text.truncate(maximum);
    return text;
}

void advanceEpoch(quint64 &epoch)
{
    ++epoch;
    if (epoch == 0)
        ++epoch;
}

bool validEmail(const QString &email)
{
    static const QRegularExpression expression(
        QStringLiteral("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$"),
        QRegularExpression::CaseInsensitiveOption);
    return email.size() <= 320 && expression.match(email).hasMatch();
}

QString tokenAudience(const QString &token)
{
    const qsizetype first = token.indexOf(QLatin1Char('.'));
    const qsizetype second = first >= 0 ? token.indexOf(QLatin1Char('.'), first + 1) : -1;
    if (first <= 0 || second <= first + 1)
        return {};
    const QByteArray payload = token.mid(first + 1, second - first - 1).toUtf8();
    const QByteArray decoded = QByteArray::fromBase64(
        payload, QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals);
    const QJsonDocument document = QJsonDocument::fromJson(decoded);
    if (!document.isObject())
        return {};
    const QJsonValue audience = document.object().value(QStringLiteral("aud"));
    if (audience.isString())
        return audience.toString().trimmed();
    if (audience.isArray()) {
        const QJsonArray values = audience.toArray();
        if (!values.isEmpty() && values.at(0).isString())
            return values.at(0).toString().trimmed();
    }
    return {};
}
}

AuthSession::AuthSession(ApiClient *api, QObject *parent)
    : QObject(parent)
    , m_api(api)
{
    m_refreshTimer.setSingleShot(true);
    connect(&m_refreshTimer, &QTimer::timeout, this, [this] {
        beginRefresh(false);
    });
    m_googlePollTimer.setSingleShot(false);
    m_googlePollTimer.setInterval(kGooglePollIntervalMs);
    connect(&m_googlePollTimer, &QTimer::timeout, this, &AuthSession::pollGoogleAuthTick);
    if (m_api) {
        connect(m_api, &ApiClient::requestFinished,
                this, &AuthSession::handleRequestFinished);
        connect(m_api, &ApiClient::refreshRequired,
                this, &AuthSession::handleRefreshRequired);
        connect(m_api, &ApiClient::baseUrlChanged, this,
                [this](const QString &) { handleApiIdentityChanged(); });
        connect(m_api, &ApiClient::productChanged, this,
                [this](const QString &) { handleApiIdentityChanged(); });
    }
    QTimer::singleShot(0, this, [this] {
        restoreSession();
    });
}

AuthSession::~AuthSession()
{
    shutdown();
}

void AuthSession::shutdown()
{
    if (m_shuttingDown || m_shutdownDraining)
        return;
    const quint64 pendingRefresh = m_refreshOperation;
    QPointer<ApiClient> api = m_api;
    bool drainUnresolved = false;
    if (pendingRefresh != 0 && api) {
        m_shutdownDraining = true;
        QElapsedTimer drainElapsed;
        drainElapsed.start();
        while (m_refreshOperation == pendingRefresh
               && drainElapsed.elapsed() < kShutdownRefreshDrainMs)
            QCoreApplication::processEvents(QEventLoop::AllEvents, 25);
        m_shutdownDraining = false;
        drainUnresolved = m_refreshOperation != 0;
    }
    m_shuttingDown = true;
    m_refreshTimer.stop();
    advanceEpoch(m_epoch);

    QList<quint64> cancelled {m_refreshOperation, m_credentialOperation,
                              m_resetOperation, m_logoutOperation,
                              m_logoutAllOperation, m_profileOperation,
                              m_otpRequestOperation, m_otpVerifyOperation,
                              m_googleStatusOperation, m_googleStartOperation,
                              m_googlePollOperation, m_googleExchangeOperation};
    cancelled.removeAll(quint64{0});
    m_refreshOperation = 0;
    m_refreshEpoch = 0;
    m_refreshRestoring = false;
    m_credentialOperation = 0;
    m_credentialEpoch = 0;
    m_credentialRegistration = false;
    m_resetOperation = 0;
    m_resetEpoch = 0;
    m_resetCompletion = false;
    m_logoutOperation = 0;
    m_logoutEpoch = 0;
    m_logoutAllOperation = 0;
    m_logoutAllEpoch = 0;
    m_profileOperation = 0;
    m_profileEpoch = 0;
    m_otpRequestOperation = 0;
    m_otpRequestEpoch = 0;
    m_otpVerifyOperation = 0;
    m_otpVerifyEpoch = 0;
    m_googleStatusOperation = 0;
    m_googleStatusEpoch = 0;
    m_googleStartOperation = 0;
    m_googleStartEpoch = 0;
    m_googleExchangeOperation = 0;
    m_googleExchangeEpoch = 0;
    stopGooglePolling();
    m_googleAuthPending = false;
    setOtpCodeSent(false);
    updateBusy();
    setRestoring(false);
    setReady(true);

    if (api) {
        for (const quint64 operation : cancelled)
            api->cancelOperation(operation);
        if (api->refreshPending())
            api->failRefresh();
    }
    if (drainUnresolved) {
        SecureStore::remove(kRefreshKey);
        setStoredSession(false);
    }
    m_accessToken.clear();
    m_refreshToken.clear();
    if (api)
        api->clearBearerToken();
    // A drained rotation can re-authenticate the session inside the drain
    // window; shutdown always ends de-authenticated.
    if (m_authenticated) {
        m_authenticated = false;
        emit authenticatedChanged();
    }
}

void AuthSession::handleApiIdentityChanged()
{
    if (!m_shuttingDown)
        clearSession(false);
}

QString AuthSession::userId() const
{
    return m_profile.value(QStringLiteral("id")).toString();
}

QString AuthSession::email() const
{
    return m_profile.value(QStringLiteral("email")).toString();
}

QString AuthSession::displayName() const
{
    return m_profile.value(QStringLiteral("display_name")).toString();
}

QString AuthSession::avatarUrl() const
{
    return m_profile.value(QStringLiteral("avatar_url")).toString();
}

QString AuthSession::tier() const
{
    return m_profile.value(QStringLiteral("tier"), QStringLiteral("free")).toString();
}

QString AuthSession::plan() const
{
    return m_profile.value(QStringLiteral("plan")).toString();
}

double AuthSession::creditBalance() const
{
    return m_profile.value(QStringLiteral("credit_balance"), 0.0).toDouble();
}

double AuthSession::bonusBalance() const
{
    return m_profile.value(QStringLiteral("bonus_balance"), 0.0).toDouble();
}

double AuthSession::totalBalance() const
{
    return creditBalance() + bonusBalance();
}

std::function<QString()> AuthSession::tokenProvider() const
{
    QPointer<AuthSession> session = const_cast<AuthSession *>(this);
    return [session] {
        return session ? session->m_accessToken : QString();
    };
}

void AuthSession::setReady(bool ready)
{
    if (m_ready == ready)
        return;
    m_ready = ready;
    emit readyChanged();
}

void AuthSession::setRestoring(bool restoring)
{
    if (m_restoring == restoring)
        return;
    m_restoring = restoring;
    emit restoringChanged();
}

void AuthSession::setBusy(bool busy)
{
    if (m_busy == busy)
        return;
    m_busy = busy;
    emit busyChanged();
}

void AuthSession::updateBusy()
{
    setBusy(m_refreshOperation != 0 || m_credentialOperation != 0
            || m_resetOperation != 0 || m_logoutAllOperation != 0
            || m_otpRequestOperation != 0 || m_otpVerifyOperation != 0
            || m_googleStatusOperation != 0 || m_googleStartOperation != 0
            || m_googlePollOperation != 0 || m_googleExchangeOperation != 0);
}

void AuthSession::setStoredSession(bool stored)
{
    if (m_hasStoredSession == stored)
        return;
    m_hasStoredSession = stored;
    emit storedSessionChanged();
}

QString AuthSession::sanitizedMessage(QString message) const
{
    const QList<QString> secrets {m_accessToken, m_refreshToken};
    for (const QString &secret : secrets) {
        if (secret.size() >= 4)
            message.replace(secret, QStringLiteral("[redacted]"), Qt::CaseSensitive);
    }

    static const QRegularExpression bearer(
        QStringLiteral("\\bBearer\\s+[^\\s,;]{4,}"),
        QRegularExpression::CaseInsensitiveOption);
    message.replace(bearer, QStringLiteral("Bearer [redacted]"));
    static const QRegularExpression namedSecret(
        QStringLiteral("(?i)\\b(access_token|refresh_token|password|token|authorization)\\b"
                       "(\\s*[:=]\\s*)(?:\\\"[^\\\"]*\\\"|'[^']*'|[^\\s,;&]+)"));
    message.replace(namedSecret, QStringLiteral("\\1\\2[redacted]"));
    static const QRegularExpression querySecret(
        QStringLiteral("(?i)([?&](?:access_token|refresh_token|password|token)=)[^&#\\s]+"));
    message.replace(querySecret, QStringLiteral("\\1[redacted]"));
    static const QRegularExpression jwt(
        QStringLiteral("\\beyJ[A-Za-z0-9_-]{2,}\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\b"));
    message.replace(jwt, QStringLiteral("[redacted]"));

    QString cleaned;
    cleaned.reserve(message.size());
    for (const QChar character : message) {
        if (!character.isNull() && character.category() != QChar::Other_Control)
            cleaned.append(character);
    }
    message = cleaned.simplified();
    message.truncate(512);
    return message;
}

void AuthSession::setError(const QString &code, const QString &message)
{
    static const QRegularExpression validCode(QStringLiteral("^[A-Za-z0-9_.-]{1,64}$"));
    QString safeCode = code.trimmed();
    if (!safeCode.isEmpty() && !validCode.match(safeCode).hasMatch())
        safeCode = QStringLiteral("request_failed");
    for (const QString &secret : {m_accessToken, m_refreshToken}) {
        if (!secret.isEmpty() && safeCode.contains(secret, Qt::CaseSensitive))
            safeCode = QStringLiteral("request_failed");
    }
    const QString safeMessage = sanitizedMessage(message);
    if (m_errorCode == safeCode && m_errorMessage == safeMessage)
        return;
    m_errorCode = safeCode;
    m_errorMessage = safeMessage;
    emit errorChanged();
}

void AuthSession::clearError()
{
    setError({}, {});
}

void AuthSession::setResultError(const ApiResult &result, const QString &fallback)
{
    if (result.cancelled || result.stale || result.failure == ApiResult::Failure::Cancelled
        || result.failure == ApiResult::Failure::Stale)
        return;
    QString message = result.message;
    if (message.isEmpty()) {
        switch (result.failure) {
        case ApiResult::Failure::Transport:
            message = tr("Cannot reach the authentication server. Your saved session was kept.");
            break;
        case ApiResult::Failure::Timeout:
            message = tr("The authentication server timed out. Your saved session was kept.");
            break;
        case ApiResult::Failure::InvalidResponse:
            message = tr("The authentication server returned an invalid response.");
            break;
        case ApiResult::Failure::Configuration:
            message = tr("The API origin is not configured correctly.");
            break;
        default:
            message = fallback.isEmpty() ? tr("The session could not be refreshed.") : fallback;
            break;
        }
    }
    const QString fallbackCode = fallback.isEmpty() ? QStringLiteral("refresh_failed")
                                                    : QStringLiteral("request_failed");
    setError(result.code.isEmpty() ? fallbackCode : result.code, message);
}

bool AuthSession::isCurrentEpoch(quint64 epoch) const
{
    return !m_shuttingDown && epoch == m_epoch;
}

bool AuthSession::validSecret(const QString &value)
{
    if (value.isEmpty() || value.size() > 65536 || value != value.trimmed())
        return false;
    for (const QChar character : value) {
        if (character.isNull() || character.unicode() < 33 || character.unicode() > 126)
            return false;
    }
    return true;
}

QString AuthSession::accessTokenAudience(const QString &token)
{
    return tokenAudience(token);
}

quint64 AuthSession::registerAccount(const QString &email, const QString &password,
                                      const QString &displayName, bool acceptedTerms,
                                      const QString &referralCode)
{
    const QString normalizedEmail = email.trimmed().toLower();
    if (!validEmail(normalizedEmail)) {
        setError(QStringLiteral("invalid_email"), tr("Enter a valid email address."));
        return 0;
    }
    if (password.toUtf8().size() < 8 || password.toUtf8().size() > 72) {
        setError(QStringLiteral("invalid_password"), tr("Password must be 8 to 72 bytes."));
        return 0;
    }
    if (!acceptedTerms) {
        setError(QStringLiteral("terms_required"), tr("Accept the Terms and Conditions to continue."));
        return 0;
    }
    if (displayName.trimmed().size() > 160 || referralCode.trimmed().size() > 128) {
        setError(QStringLiteral("invalid_profile"), tr("The display name or referral code is too long."));
        return 0;
    }
    return beginCredential(true, normalizedEmail, password, displayName.trimmed(), true, referralCode);
}

quint64 AuthSession::login(const QString &email, const QString &password)
{
    const QString normalizedEmail = email.trimmed().toLower();
    if (!validEmail(normalizedEmail)) {
        setError(QStringLiteral("invalid_email"), tr("Enter a valid email address."));
        return 0;
    }
    if (password.toUtf8().size() < 8 || password.toUtf8().size() > 72) {
        setError(QStringLiteral("invalid_password"), tr("Password must be 8 to 72 bytes."));
        return 0;
    }
    return beginCredential(false, normalizedEmail, password, {}, false, {});
}

quint64 AuthSession::beginCredential(bool registration, const QString &email, const QString &password,
                                      const QString &displayName, bool acceptedTerms,
                                      const QString &referralCode)
{
    if (m_shuttingDown)
        return 0;
    if (m_credentialOperation != 0)
        return m_credentialOperation;
    if (m_logoutAllOperation != 0) {
        setError(QStringLiteral("request_in_progress"),
                 tr("Wait for all-device sign-out to finish before signing in again."));
        return 0;
    }
    const quint64 supersededLogout = m_logoutOperation;
    m_logoutOperation = 0;
    m_logoutEpoch = 0;
    if (!m_api) {
        setError(QStringLiteral("configuration"), tr("Authentication is unavailable."));
        return 0;
    }
    advanceEpoch(m_epoch);
    const quint64 supersededRefresh = m_refreshOperation;
    const quint64 supersededProfile = m_profileOperation;
    m_refreshOperation = 0;
    m_refreshEpoch = 0;
    m_refreshRestoring = false;
    m_profileOperation = 0;
    m_profileEpoch = 0;
    m_refreshTimer.stop();
    if (supersededRefresh != 0)
        m_api->cancelOperation(supersededRefresh);
    if (supersededProfile != 0)
        m_api->cancelOperation(supersededProfile);
    if (supersededLogout != 0)
        m_api->cancelOperation(supersededLogout);
    if (m_api->refreshPending())
        m_api->failRefresh();
    finishRestore();
    clearError();
    const quint64 operation = registration
        ? m_api->registerAccount(email, password, displayName, acceptedTerms, referralCode)
        : m_api->login(email, password);
    if (operation == 0) {
        setError(QStringLiteral("request_rejected"), tr("The authentication request could not be started."));
        updateBusy();
        return 0;
    }
    m_credentialOperation = operation;
    m_credentialEpoch = m_epoch;
    m_credentialRegistration = registration;
    updateBusy();
    return operation;
}

void AuthSession::handleCredentialFinished(quint64 operationId, const ApiResult &result)
{
    Q_UNUSED(operationId);
    const quint64 requestEpoch = m_credentialEpoch;
    const bool registration = m_credentialRegistration;
    m_credentialOperation = 0;
    m_credentialEpoch = 0;
    m_credentialRegistration = false;
    updateBusy();
    if (!isCurrentEpoch(requestEpoch))
        return;
    if (result.stale || result.cancelled) {
        finishRestore();
        return;
    }
    if (!result.ok) {
        if (result.httpStatus == 401) {
            setError(QStringLiteral("invalid_credentials"), tr("Email or password is incorrect."));
        } else if (registration && result.httpStatus == 409) {
            setError(QStringLiteral("email_registered"), tr("An account with this email already exists."));
        } else if (result.failure == ApiResult::Failure::Http) {
            // Credential endpoints can echo submitted passwords in otherwise
            // unstructured server errors. Never publish that text or an
            // arbitrary server code through the QML-facing error properties.
            if (result.httpStatus == 429) {
                setError(QStringLiteral("rate_limited"),
                         tr("Too many attempts. Wait before trying again."));
            } else {
                setError(QStringLiteral("request_failed"), registration
                    ? tr("Registration could not be completed.")
                    : tr("Sign-in could not be completed."));
            }
        } else {
            setResultError(result, registration
                ? tr("Registration could not be completed.")
                : tr("Sign-in could not be completed."));
        }
        if (isCurrentEpoch(requestEpoch))
            finishRestore();
        return;
    }
    const bool applied = applyAuthPayload(result.data, false, requestEpoch);
    if (!isCurrentEpoch(requestEpoch))
        return;
    if (!applied) {
        finishRestore();
        return;
    }
    finishRestore();
    if (!isCurrentEpoch(requestEpoch))
        return;
    if (registration)
        emit registrationCompleted();
    else
        emit loginCompleted();
    // Completion handlers are allowed to start another lifecycle operation.
    // Only the still-current credential request may announce signedIn.
    if (!isCurrentEpoch(requestEpoch))
        return;
    emit signedIn();
}

quint64 AuthSession::requestPasswordReset(const QString &email)
{
    if (m_shuttingDown)
        return 0;
    const QString normalizedEmail = email.trimmed().toLower();
    if (!validEmail(normalizedEmail)) {
        setError(QStringLiteral("invalid_email"), tr("Enter a valid account email address."));
        return 0;
    }
    if (m_resetOperation != 0)
        return m_resetOperation;
    if (!m_api) {
        setError(QStringLiteral("configuration"), tr("Password reset is unavailable."));
        return 0;
    }
    clearError();
    const quint64 operation = m_api->requestPasswordReset(normalizedEmail);
    if (operation == 0) {
        setError(QStringLiteral("request_rejected"), tr("The password reset request could not be started."));
        return 0;
    }
    m_resetOperation = operation;
    m_resetEpoch = m_epoch;
    m_resetCompletion = false;
    updateBusy();
    return operation;
}

quint64 AuthSession::resetPassword(const QString &token, const QString &password, const QString &email)
{
    if (m_shuttingDown)
        return 0;
    const QString resetToken = token.trimmed();
    const QString normalizedEmail = email.trimmed().toLower();
    if (resetToken.size() < 16 || !validSecret(resetToken)) {
        setError(QStringLiteral("invalid_reset_token"), tr("Enter the complete password reset token."));
        return 0;
    }
    if (password.toUtf8().size() < 8 || password.toUtf8().size() > 72) {
        setError(QStringLiteral("invalid_password"), tr("The new password must be 8 to 72 bytes."));
        return 0;
    }
    if (!normalizedEmail.isEmpty() && !validEmail(normalizedEmail)) {
        setError(QStringLiteral("invalid_email"), tr("Enter a valid account email address."));
        return 0;
    }
    if (m_resetOperation != 0)
        return m_resetOperation;
    if (!m_api) {
        setError(QStringLiteral("configuration"), tr("Password reset is unavailable."));
        return 0;
    }
    clearError();
    const quint64 operation = m_api->resetPassword(resetToken, password, normalizedEmail);
    if (operation == 0) {
        setError(QStringLiteral("request_rejected"), tr("The password reset could not be started."));
        return 0;
    }
    m_resetOperation = operation;
    m_resetEpoch = m_epoch;
    m_resetCompletion = true;
    updateBusy();
    return operation;
}

void AuthSession::handleResetFinished(const ApiResult &result, bool completion, quint64 epoch)
{
    updateBusy();
    if (epoch != m_epoch || result.stale || result.cancelled)
        return;
    if (!result.ok) {
        if (!completion) {
            setResultError(result, tr("The password reset email could not be requested."));
        } else if (result.httpStatus == 400 || result.httpStatus == 401
                   || result.httpStatus == 403 || result.httpStatus == 404
                   || result.httpStatus == 410) {
            setError(QStringLiteral("invalid_reset_token"),
                     tr("The reset token is invalid or expired. Request a new password reset."));
        } else if (result.httpStatus == 429) {
            setError(QStringLiteral("rate_limited"), tr("Too many attempts. Wait before trying again."));
        } else if (result.failure == ApiResult::Failure::Transport
                   || result.failure == ApiResult::Failure::Timeout) {
            setError(QStringLiteral("reset_unconfirmed"),
                     tr("The server could not be reached. Your password was not changed locally; verify before signing in."));
        } else {
            setError(QStringLiteral("reset_failed"), tr("The password could not be reset. Try again later."));
        }
        return;
    }
    clearError();
    if (completion) {
        clearSession(false);
        emit passwordResetCompleted();
    } else {
        emit passwordResetRequested();
    }
}

quint64 AuthSession::requestOtpCode(const QString &email)
{
    if (m_shuttingDown)
        return 0;
    const QString normalizedEmail = email.trimmed().toLower();
    if (!validEmail(normalizedEmail)) {
        setError(QStringLiteral("invalid_email"), tr("Enter a valid account email address."));
        return 0;
    }
    if (m_otpRequestOperation != 0)
        return m_otpRequestOperation;
    if (m_googleAuthPending) {
        setError(QStringLiteral("request_in_progress"),
                 tr("Finish the Google sign-in before requesting an email code."));
        return 0;
    }
    if (!m_api) {
        setError(QStringLiteral("configuration"), tr("Email code sign-in is unavailable."));
        return 0;
    }
    clearError();
    advanceEpoch(m_epoch);
    const quint64 supersededCredential = m_credentialOperation;
    m_credentialOperation = 0;
    m_credentialEpoch = 0;
    if (supersededCredential != 0)
        m_api->cancelOperation(supersededCredential);
    const quint64 operation = m_api->requestOtpCode(normalizedEmail);
    if (operation == 0) {
        setError(QStringLiteral("request_rejected"), tr("The code request could not be started."));
        updateBusy();
        return 0;
    }
    m_otpRequestOperation = operation;
    m_otpRequestEpoch = m_epoch;
    updateBusy();
    return operation;
}

quint64 AuthSession::verifyOtpCode(const QString &email, const QString &code)
{
    if (m_shuttingDown)
        return 0;
    const QString normalizedEmail = email.trimmed().toLower();
    QString normalizedCode;
    normalizedCode.reserve(code.size());
    for (const QChar ch : code) {
        if (!ch.isSpace() && ch != QLatin1Char('-'))
            normalizedCode.append(ch);
    }
    if (!validEmail(normalizedEmail)) {
        setError(QStringLiteral("invalid_email"), tr("Enter a valid account email address."));
        return 0;
    }
    if (normalizedCode.isEmpty()) {
        setError(QStringLiteral("invalid_code"), tr("Enter the code from your email."));
        return 0;
    }
    if (m_otpVerifyOperation != 0)
        return m_otpVerifyOperation;
    if (m_otpRequestOperation != 0) {
        setError(QStringLiteral("request_in_progress"),
                 tr("Wait for the current code request to finish."));
        return 0;
    }
    if (!m_api) {
        setError(QStringLiteral("configuration"), tr("Email code sign-in is unavailable."));
        return 0;
    }
    clearError();
    advanceEpoch(m_epoch);
    const quint64 supersededRefresh = m_refreshOperation;
    const quint64 supersededProfile = m_profileOperation;
    m_refreshOperation = 0;
    m_refreshEpoch = 0;
    m_profileOperation = 0;
    m_profileEpoch = 0;
    m_refreshTimer.stop();
    if (supersededRefresh != 0)
        m_api->cancelOperation(supersededRefresh);
    if (supersededProfile != 0)
        m_api->cancelOperation(supersededProfile);
    if (m_api->refreshPending())
        m_api->failRefresh();
    finishRestore();
    const quint64 operation = m_api->verifyOtpCode(normalizedEmail, normalizedCode);
    if (operation == 0) {
        setError(QStringLiteral("request_rejected"), tr("The code verification could not be started."));
        updateBusy();
        return 0;
    }
    m_otpVerifyOperation = operation;
    m_otpVerifyEpoch = m_epoch;
    updateBusy();
    return operation;
}

void AuthSession::setOtpCodeSent(bool sent, const QString &email)
{
    if (m_otpCodeSent == sent && m_pendingOtpEmail == email)
        return;
    m_otpCodeSent = sent;
    m_pendingOtpEmail = sent ? email : QString();
    emit otpStateChanged();
}

void AuthSession::handleOtpRequestFinished(const ApiResult &result, quint64 epoch)
{
    if (!isCurrentEpoch(epoch))
        return;
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        setOtpCodeSent(false);
        if (result.httpStatus == 429) {
            setError(QStringLiteral("rate_limited"), tr("Too many code requests. Wait before trying again."));
        } else if (result.httpStatus == 400 || result.httpStatus == 422) {
            setError(QStringLiteral("invalid_email"), tr("That email cannot receive a sign-in code."));
        } else if (result.httpStatus == 500 || result.httpStatus == 503) {
            setError(QStringLiteral("otp_unavailable"),
                     tr("Email code delivery is unavailable right now. Try again later."));
        } else if (result.failure == ApiResult::Failure::Transport
                   || result.failure == ApiResult::Failure::Timeout) {
            setError(QStringLiteral("otp_unconfirmed"),
                     tr("The server could not be reached. No code was sent."));
        } else {
            setError(QStringLiteral("otp_request_failed"), tr("The code could not be requested."));
        }
        return;
    }
    const QString email = result.data.value(QStringLiteral("email")).toString();
    setOtpCodeSent(true, email);
    clearError();
    emit otpCodeRequested(email);
}

void AuthSession::handleOtpVerifyFinished(const ApiResult &result, quint64 epoch)
{
    const bool requestEpoch = epoch;
    if (!isCurrentEpoch(epoch))
        return;
    if (result.stale || result.cancelled) {
        return;
    }
    if (!result.ok) {
        if (result.httpStatus == 400 || result.httpStatus == 401 || result.httpStatus == 422) {
            setError(QStringLiteral("invalid_code"), tr("That code is incorrect or expired. Request a new one."));
            setOtpCodeSent(false);
        } else if (result.httpStatus == 429) {
            setError(QStringLiteral("rate_limited"), tr("Too many attempts. Wait before trying again."));
        } else if (result.httpStatus == 410) {
            setError(QStringLiteral("code_expired"), tr("The code expired. Request a new one."));
            setOtpCodeSent(false);
        } else if (result.failure == ApiResult::Failure::Transport
                   || result.failure == ApiResult::Failure::Timeout) {
            setError(QStringLiteral("otp_unconfirmed"),
                     tr("The server could not be reached. The code was not verified."));
        } else {
            setError(QStringLiteral("otp_failed"), tr("The code could not be verified."));
        }
        Q_UNUSED(requestEpoch)
        return;
    }
    if (!applyAuthPayload(result.data, false, epoch)) {
        if (!isCurrentEpoch(epoch))
            return;
        return;
    }
    if (!isCurrentEpoch(epoch))
        return;
    setOtpCodeSent(false);
    clearError();
    fetchCurrentProfile();
    emit otpCodeVerified();
    emit loginCompleted();
    emit signedIn();
}

quint64 AuthSession::refreshGoogleAuthAvailability()
{
    if (m_shuttingDown)
        return 0;
    if (m_googleStatusOperation != 0)
        return m_googleStatusOperation;
    if (!m_api)
        return 0;
    advanceEpoch(m_epoch);
    const quint64 operation = m_api->fetchGoogleAuthStatus();
    if (operation == 0)
        return 0;
    m_googleStatusOperation = operation;
    m_googleStatusEpoch = m_epoch;
    updateBusy();
    return operation;
}

void AuthSession::handleGoogleStatusFinished(const ApiResult &result, quint64 epoch)
{
    if (!isCurrentEpoch(epoch))
        return;
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        if (m_googleAuthAvailable) {
            m_googleAuthAvailable = false;
            emit googleAuthAvailabilityChanged();
        }
        return;
    }
    const bool enabled = result.data.value(QStringLiteral("enabled")).toBool();
    if (m_googleAuthAvailable != enabled) {
        m_googleAuthAvailable = enabled;
        emit googleAuthAvailabilityChanged();
    }
}

quint64 AuthSession::startGoogleAuth()
{
    if (m_shuttingDown)
        return 0;
    if (m_googleStartOperation != 0)
        return m_googleStartOperation;
    if (!m_api) {
        setError(QStringLiteral("configuration"), tr("Google sign-in is unavailable."));
        return 0;
    }
    clearError();
    advanceEpoch(m_epoch);
    const quint64 operation = m_api->startGoogleAuth();
    if (operation == 0) {
        setError(QStringLiteral("request_rejected"), tr("Google sign-in could not be started."));
        updateBusy();
        return 0;
    }
    m_googleStartOperation = operation;
    m_googleStartEpoch = m_epoch;
    updateBusy();
    return operation;
}

void AuthSession::handleGoogleStartFinished(const ApiResult &result, quint64 epoch)
{
    if (!isCurrentEpoch(epoch))
        return;
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        if (result.httpStatus == 400) {
            setError(QStringLiteral("google_unavailable"),
                     tr("Google sign-in is not available on this server."));
        } else if (result.httpStatus == 429) {
            setError(QStringLiteral("rate_limited"), tr("Too many attempts. Wait before trying again."));
        } else {
            setError(QStringLiteral("google_failed"), tr("Google sign-in could not be started."));
        }
        return;
    }
    m_googleState = result.data.value(QStringLiteral("state")).toString();
    m_googleVerifier = result.data.value(QStringLiteral("code_verifier")).toString();
    const QString urlText = result.data.value(QStringLiteral("authorization_url")).toString();
    if (m_googleState.isEmpty() || m_googleVerifier.isEmpty() || urlText.isEmpty()) {
        m_googleState.clear();
        m_googleVerifier.clear();
        setError(QStringLiteral("google_failed"), tr("Google sign-in could not be started."));
        return;
    }
    m_googlePollAttempts = 0;
    setGoogleAuthPending(true);
    emit googleAuthUrlReceived(QUrl(urlText));
}

void AuthSession::setGoogleAuthPending(bool pending)
{
    if (m_googleAuthPending == pending)
        return;
    m_googleAuthPending = pending;
    if (!pending) {
        stopGooglePolling();
        m_googleState.clear();
        m_googleVerifier.clear();
        m_googlePollAttempts = 0;
    } else {
        m_googlePollTimer.start();
    }
    emit googleAuthPendingChanged();
    updateBusy();
}

void AuthSession::stopGooglePolling()
{
    if (m_googlePollOperation != 0 && m_api) {
        m_api->cancelOperation(m_googlePollOperation);
        m_googlePollOperation = 0;
    }
    m_googlePollEpoch = 0;
    m_googlePollTimer.stop();
}

quint64 AuthSession::pollGoogleAuth()
{
    if (m_shuttingDown)
        return 0;
    if (!m_googleAuthPending || m_googleState.isEmpty())
        return 0;
    if (m_googlePollOperation != 0)
        return m_googlePollOperation;
    if (!m_api)
        return 0;
    const quint64 operation = m_api->pollGoogleAuth(m_googleState);
    if (operation == 0)
        return 0;
    m_googlePollOperation = operation;
    m_googlePollEpoch = m_epoch;
    updateBusy();
    return operation;
}

void AuthSession::pollGoogleAuthTick()
{
    if (!m_googleAuthPending)
        return;
    if (m_googlePollAttempts >= kGooglePollAttempts) {
        setGoogleAuthPending(false);
        setError(QStringLiteral("google_timeout"),
                 tr("Google sign-in timed out. Try again."));
        emit googleAuthFailed(tr("Google sign-in timed out. Try again."));
        return;
    }
    ++m_googlePollAttempts;
    pollGoogleAuth();
}

void AuthSession::handleGooglePollFinished(const ApiResult &result, quint64 epoch)
{
    if (!isCurrentEpoch(epoch))
        return;
    if (result.stale || result.cancelled || !m_googleAuthPending)
        return;
    if (!result.ok) {
        if (result.httpStatus == 429) {
            m_googlePollTimer.start();
            return;
        }
        setGoogleAuthPending(false);
        setError(QStringLiteral("google_failed"), tr("Google sign-in could not be completed."));
        emit googleAuthFailed(tr("Google sign-in could not be completed."));
        return;
    }
    const QString ticket = result.data.value(QStringLiteral("ticket")).toString();
    if (ticket.isEmpty()) {
        m_googlePollTimer.start();
        return;
    }
    m_googlePollTimer.stop();
    const quint64 exchange = exchangeGoogleAuth(ticket, m_googleVerifier);
    if (exchange == 0) {
        setGoogleAuthPending(false);
        emit googleAuthFailed(tr("Google sign-in could not be completed."));
    }
}

quint64 AuthSession::exchangeGoogleAuth(const QString &ticket, const QString &verifier)
{
    if (m_shuttingDown)
        return 0;
    if (m_googleExchangeOperation != 0)
        return m_googleExchangeOperation;
    if (!m_api)
        return 0;
    advanceEpoch(m_epoch);
    const quint64 supersededRefresh = m_refreshOperation;
    const quint64 supersededProfile = m_profileOperation;
    m_refreshOperation = 0;
    m_refreshEpoch = 0;
    m_profileOperation = 0;
    m_profileEpoch = 0;
    m_refreshTimer.stop();
    if (supersededRefresh != 0)
        m_api->cancelOperation(supersededRefresh);
    if (supersededProfile != 0)
        m_api->cancelOperation(supersededProfile);
    if (m_api->refreshPending())
        m_api->failRefresh();
    finishRestore();
    const quint64 operation = m_api->exchangeGoogleAuth(ticket, verifier);
    if (operation == 0) {
        setError(QStringLiteral("request_rejected"), tr("Google sign-in could not be completed."));
        updateBusy();
        return 0;
    }
    m_googleExchangeOperation = operation;
    m_googleExchangeEpoch = m_epoch;
    updateBusy();
    return operation;
}

void AuthSession::handleGoogleExchangeFinished(const ApiResult &result, quint64 epoch)
{
    if (!isCurrentEpoch(epoch))
        return;
    setGoogleAuthPending(false);
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        if (result.httpStatus == 400 || result.httpStatus == 401 || result.httpStatus == 410) {
            setError(QStringLiteral("google_expired"),
                     tr("The Google sign-in expired. Try again."));
        } else if (result.httpStatus == 429) {
            setError(QStringLiteral("rate_limited"), tr("Too many attempts. Wait before trying again."));
        } else if (result.failure == ApiResult::Failure::Transport
                   || result.failure == ApiResult::Failure::Timeout) {
            setError(QStringLiteral("google_unconfirmed"),
                     tr("The server could not be reached. Sign-in was not completed."));
        } else {
            setError(QStringLiteral("google_failed"), tr("Google sign-in could not be completed."));
        }
        emit googleAuthFailed(errorMessage());
        return;
    }
    if (!applyAuthPayload(result.data, false, epoch)) {
        if (isCurrentEpoch(epoch))
            emit googleAuthFailed(errorMessage());
        return;
    }
    if (!isCurrentEpoch(epoch))
        return;
    clearError();
    fetchCurrentProfile();
    emit signedIn();
    emit loginCompleted();
}

void AuthSession::cancelGoogleAuth()
{
    if (!m_googleAuthPending)
        return;
    setGoogleAuthPending(false);
    clearError();
}

quint64 AuthSession::logout()
{
    if (m_shuttingDown)
        return 0;
    if (m_logoutOperation != 0)
        return m_logoutOperation;
    const QString refresh = m_refreshToken;
    quint64 operation = 0;
    if (m_api && validSecret(refresh))
        operation = m_api->logout(refresh);
    m_logoutOperation = operation;
    m_logoutEpoch = m_epoch;
    clearSession(false, true);
    m_logoutEpoch = m_epoch;
    clearError();
    if (operation == 0)
        emit logoutCompleted(false);
    updateBusy();
    return operation;
}

quint64 AuthSession::logoutAll()
{
    if (m_shuttingDown)
        return 0;
    if (m_logoutAllOperation != 0)
        return m_logoutAllOperation;
    if (!m_api || !m_authenticated || !validSecret(m_accessToken)) {
        setError(QStringLiteral("authentication_required"),
                 tr("An authenticated access token is required to sign out all devices."));
        return 0;
    }
    clearError();
    const quint64 operation = m_api->logoutAll();
    if (operation == 0) {
        setError(QStringLiteral("request_rejected"), tr("The all-device sign-out could not be started."));
        return 0;
    }
    m_logoutAllOperation = operation;
    m_logoutAllEpoch = m_epoch;
    updateBusy();
    return operation;
}

void AuthSession::handleLogoutAllFinished(const ApiResult &result, quint64 epoch)
{
    updateBusy();
    if (epoch != m_epoch || result.stale)
        return;
    if (result.ok) {
        clearError();
        clearSession(false);
        emit logoutAllCompleted(true);
        return;
    }
    if (!result.cancelled)
        setResultError(result, tr("All devices could not be signed out. This session was kept."));
    if (result.failure == ApiResult::Failure::Http
        && (result.httpStatus == 401 || result.httpStatus == 403))
        clearSession(true);
    emit logoutAllCompleted(false);
}

void AuthSession::fetchCurrentProfile()
{
    if (m_shuttingDown || !m_api || !m_authenticated)
        return;
    const quint64 operation = m_api->fetchCurrentUser();
    if (operation == 0)
        return;
    m_profileOperation = operation;
    m_profileEpoch = m_epoch;
}

void AuthSession::handleProfileFinished(const ApiResult &result, quint64 epoch)
{
    if (m_shuttingDown || epoch != m_epoch || result.stale || result.cancelled)
        return;
    if (!result.ok) {
        if (result.failure == ApiResult::Failure::Http
            && (result.httpStatus == 401 || result.httpStatus == 403
                || result.httpStatus == 404 || result.httpStatus == 410)) {
            setError(QStringLiteral("authentication_expired"),
                     tr("The session could not be refreshed."));
            clearSession(true);
        }
        return;
    }
    QVariantMap candidate = result.data.value(QStringLiteral("user")).toMap();
    if (candidate.isEmpty())
        candidate = result.data;
    if (!userId().isEmpty()
        && boundedText(candidate.value(QStringLiteral("id")), 160) != userId()) {
        setError(QStringLiteral("invalid_response"),
                 tr("The authentication server returned an invalid account profile."));
        return;
    }
    const bool applied = applyProfile(candidate);
    if (!isCurrentEpoch(epoch))
        return;
    if (!applied) {
        setError(QStringLiteral("invalid_response"),
                 tr("The authentication server returned an invalid account profile."));
    }
}

quint64 AuthSession::restoreSession()
{
    if (m_shuttingDown)
        return 0;
    if (!SecureStore::isOsBacked()) {
        SecureStore::remove(kRefreshKey);
        setStoredSession(false);
        setError(QStringLiteral("storage_not_os_backed"),
                 tr("The saved session could not be read. Please sign in again."));
        finishRestore();
        return 0;
    }
    const quint64 restoreEpoch = m_epoch;
    if (m_credentialOperation != 0) {
        finishRestore();
        return m_credentialOperation;
    }
    if (m_refreshOperation != 0) {
        m_refreshRestoring = true;
        setRestoring(true);
        return m_refreshOperation;
    }
    if (m_authenticated) {
        finishRestore();
        return 0;
    }
    setRestoring(true);
    if (!isCurrentEpoch(restoreEpoch))
        return 0;
    clearError();
    if (!isCurrentEpoch(restoreEpoch))
        return 0;
    if (!m_api) {
        setError(QStringLiteral("configuration"), tr("Authentication is unavailable."));
        finishRestore();
        return 0;
    }
    if (m_refreshToken.isEmpty()) {
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        const QString stored = SecureStore::read(kRefreshKey, &status);
        if (status == SecureStore::ReadStatus::Ok && validSecret(stored)) {
            m_refreshToken = stored;
            setStoredSession(true);
            if (!isCurrentEpoch(restoreEpoch))
                return 0;
            loadCachedProfile();
            if (!isCurrentEpoch(restoreEpoch))
                return 0;
        } else if (status == SecureStore::ReadStatus::NotFound) {
            setStoredSession(false);
            clearCachedProfile();
            finishRestore();
            return 0;
        } else {
            const bool storageUnavailable = status == SecureStore::ReadStatus::Unavailable;
            // A locked keyring or inaccessible vault can recover on the next
            // attempt. Only invalid or corrupt credentials are safe to erase.
            if (!storageUnavailable) {
                SecureStore::remove(kRefreshKey);
                clearCachedProfile();
            }
            // AuthPage exposes its retry action through hasStoredSession. An
            // unavailable backend means a credential may still exist, so keep
            // that recovery path visible instead of declaring it absent.
            setStoredSession(storageUnavailable);
            if (storageUnavailable) {
                setError(QStringLiteral("storage_unavailable"),
                         tr("Secure credential storage is unavailable. Any saved session was kept; try again when it is available."));
            } else {
                setError(QStringLiteral("storage_invalid"),
                         tr("The saved session could not be read. Please sign in again."));
            }
            finishRestore();
            return 0;
        }
    }
    return isCurrentEpoch(restoreEpoch) ? beginRefresh(true) : 0;
}

quint64 AuthSession::refreshSession()
{
    return beginRefresh(false);
}

quint64 AuthSession::beginRefresh(bool restoring)
{
    if (m_shuttingDown)
        return 0;
    if (m_credentialOperation != 0) {
        if (m_api && m_api->refreshPending())
            m_api->failRefresh();
        if (restoring)
            finishRestore();
        return 0;
    }
    if (m_refreshOperation != 0) {
        if (restoring) {
            m_refreshRestoring = true;
            setRestoring(true);
        }
        return m_refreshOperation;
    }
    if (!m_api) {
        setError(QStringLiteral("configuration"), tr("Authentication is unavailable."));
        if (restoring)
            finishRestore();
        return 0;
    }
    if (!validSecret(m_refreshToken)) {
        setError(QStringLiteral("authentication_required"), tr("Sign in to refresh your session."));
        if (m_api->refreshPending())
            m_api->failRefresh();
        if (restoring)
            finishRestore();
        return 0;
    }
    if (!SecureStore::remove(kRefreshKey)) {
        setError(QStringLiteral("storage_unavailable"),
                 tr("Secure credential storage is unavailable. Any saved session was kept; try again when it is available."));
        if (m_api->refreshPending())
            m_api->failRefresh();
        if (restoring)
            finishRestore();
        return 0;
    }
    setStoredSession(false);
    const quint64 operation = m_api->refreshSession(m_refreshToken);
    if (operation == 0) {
        setError(QStringLiteral("request_rejected"), tr("The refresh request could not be started."));
        if (m_api->refreshPending())
            m_api->failRefresh();
        if (restoring)
            finishRestore();
        return 0;
    }
    m_refreshOperation = operation;
    m_refreshEpoch = m_epoch;
    m_refreshRestoring = restoring;
    updateBusy();
    if (restoring)
        setRestoring(true);
    return operation;
}

void AuthSession::handleRefreshRequired(quint64 tokenEpoch)
{
    if (m_shuttingDown || !m_api || tokenEpoch != m_api->tokenEpoch())
        return;
    beginRefresh(false);
}

void AuthSession::handleRequestFinished(quint64 operationId, const ApiResult &result)
{
    if (m_shuttingDown)
        return;
    if (operationId != 0 && operationId == m_logoutOperation) {
        const quint64 epoch = m_logoutEpoch;
        m_logoutOperation = 0;
        m_logoutEpoch = 0;
        if (epoch != m_epoch)
            return;
        if (result.ok)
            clearError();
        else
            setError(QStringLiteral("logout_unconfirmed"),
                     tr("Signed out on this device, but server logout could not be confirmed."));
        emit logoutCompleted(result.ok);
        return;
    }
    if (operationId != 0 && operationId == m_resetOperation) {
        const quint64 epoch = m_resetEpoch;
        const bool completion = m_resetCompletion;
        m_resetOperation = 0;
        m_resetEpoch = 0;
        m_resetCompletion = false;
        handleResetFinished(result, completion, epoch);
        return;
    }
    if (operationId != 0 && operationId == m_logoutAllOperation) {
        const quint64 epoch = m_logoutAllEpoch;
        m_logoutAllOperation = 0;
        m_logoutAllEpoch = 0;
        handleLogoutAllFinished(result, epoch);
        return;
    }
    if (operationId != 0 && operationId == m_credentialOperation) {
        handleCredentialFinished(operationId, result);
        return;
    }
    if (operationId != 0 && operationId == m_otpRequestOperation) {
        const quint64 epoch = m_otpRequestEpoch;
        m_otpRequestOperation = 0;
        m_otpRequestEpoch = 0;
        updateBusy();
        handleOtpRequestFinished(result, epoch);
        return;
    }
    if (operationId != 0 && operationId == m_otpVerifyOperation) {
        const quint64 epoch = m_otpVerifyEpoch;
        m_otpVerifyOperation = 0;
        m_otpVerifyEpoch = 0;
        updateBusy();
        handleOtpVerifyFinished(result, epoch);
        return;
    }
    if (operationId != 0 && operationId == m_googleStatusOperation) {
        const quint64 epoch = m_googleStatusEpoch;
        m_googleStatusOperation = 0;
        m_googleStatusEpoch = 0;
        updateBusy();
        handleGoogleStatusFinished(result, epoch);
        return;
    }
    if (operationId != 0 && operationId == m_googleStartOperation) {
        const quint64 epoch = m_googleStartEpoch;
        m_googleStartOperation = 0;
        m_googleStartEpoch = 0;
        updateBusy();
        handleGoogleStartFinished(result, epoch);
        return;
    }
    if (operationId != 0 && operationId == m_googlePollOperation) {
        const quint64 epoch = m_googlePollEpoch;
        m_googlePollOperation = 0;
        m_googlePollEpoch = 0;
        updateBusy();
        handleGooglePollFinished(result, epoch);
        return;
    }
    if (operationId != 0 && operationId == m_googleExchangeOperation) {
        const quint64 epoch = m_googleExchangeEpoch;
        m_googleExchangeOperation = 0;
        m_googleExchangeEpoch = 0;
        updateBusy();
        handleGoogleExchangeFinished(result, epoch);
        return;
    }
    if (operationId != 0 && operationId == m_profileOperation) {
        const quint64 epoch = m_profileEpoch;
        m_profileOperation = 0;
        m_profileEpoch = 0;
        handleProfileFinished(result, epoch);
        return;
    }
    if (operationId == 0 || operationId != m_refreshOperation)
        return;
    const quint64 requestEpoch = m_refreshEpoch;
    const bool restoring = m_refreshRestoring;
    m_refreshOperation = 0;
    m_refreshEpoch = 0;
    m_refreshRestoring = false;
    updateBusy();
    if (!isCurrentEpoch(requestEpoch))
        return;
    if (!result.ok) {
        setResultError(result);
        if (!isCurrentEpoch(requestEpoch))
            return;
        const bool superseded = result.cancelled || result.stale;
        if (!superseded) {
            if (m_api && m_api->refreshPending())
                m_api->failRefresh();
            if (!isCurrentEpoch(requestEpoch))
                return;
            clearSession();
        }
        if (restoring)
            finishRestore();
        if (superseded && !isCurrentEpoch(requestEpoch))
            return;
        emit refreshCompleted(false);
        return;
    }
    const bool applied = applyAuthPayload(result.data, true, requestEpoch);
    if (!isCurrentEpoch(requestEpoch))
        return;
    if (!applied) {
        if (m_api && m_api->refreshPending()) {
            m_api->failRefresh();
            if (!isCurrentEpoch(requestEpoch))
                return;
        }
        clearSession();
        if (restoring)
            finishRestore();
        emit refreshCompleted(false);
        return;
    }
    if (restoring)
        finishRestore();
    if (!isCurrentEpoch(requestEpoch))
        return;
    emit refreshCompleted(true);
}

bool AuthSession::applyAuthPayload(const QVariantMap &payload, bool requireCurrentIdentity,
                                   quint64 expectedEpoch)
{
    if (!isCurrentEpoch(expectedEpoch))
        return false;
    const QString access = payload.value(QStringLiteral("access_token")).toString();
    const QString refresh = payload.value(QStringLiteral("refresh_token")).toString();
    const QVariantMap user = payload.value(QStringLiteral("user")).toMap();
    if (!validSecret(access) || access.size() > 16384 || !validSecret(refresh)
        || boundedText(user.value(QStringLiteral("id")), 160).isEmpty()
        || boundedText(user.value(QStringLiteral("email")), 320).isEmpty()) {
        setError(QStringLiteral("invalid_response"),
                 tr("The authentication server returned an incomplete session."));
        return false;
    }
    if (requireCurrentIdentity && m_authenticated && !userId().isEmpty()
        && boundedText(user.value(QStringLiteral("id")), 160) != userId()) {
        setError(QStringLiteral("invalid_response"),
                 tr("The authentication server returned an invalid account profile."));
        return false;
    }
    const QString audience = tokenAudience(access);
    if (audience.isEmpty() || !m_api
        || !ApiClient::productIdentityMatches(m_api->productId(), audience)) {
        setError(QStringLiteral("invalid_token_audience"),
                 tr("The authentication server returned an incomplete session."));
        return false;
    }
    const QString product = boundedText(user.value(QStringLiteral("product")), 64);
    if (!product.isEmpty()
        && !ApiClient::productIdentityMatches(m_api->productId(), product)) {
        setError(QStringLiteral("invalid_token_product"),
                 tr("The authentication server returned an invalid account profile."));
        return false;
    }
    clearError();
    if (!isCurrentEpoch(expectedEpoch))
        return false;
    if (!applyProfile(user)) {
        if (isCurrentEpoch(expectedEpoch)) {
            setError(QStringLiteral("invalid_response"),
                     tr("The authentication server returned an invalid account profile."));
        }
        return false;
    }
    // profileChanged is a public reentrancy boundary. A listener may have
    // shut down, signed out, or started a newer credential operation.
    if (!isCurrentEpoch(expectedEpoch))
        return false;
    m_refreshToken = refresh;
    publishAccessToken(access, expectedEpoch);
    if (!isCurrentEpoch(expectedEpoch))
        return false;
    if (!m_authenticated) {
        m_authenticated = true;
        emit authenticatedChanged();
        if (!isCurrentEpoch(expectedEpoch))
            return false;
    }
    persistRefreshToken();
    if (!isCurrentEpoch(expectedEpoch))
        return false;
    bool expiryOk = false;
    const qint64 expiresIn = payload.value(QStringLiteral("expires_in"), 900).toLongLong(&expiryOk);
    scheduleRefresh(expiryOk ? expiresIn : 900);
    if (!isCurrentEpoch(expectedEpoch))
        return false;
    fetchCurrentProfile();
    return isCurrentEpoch(expectedEpoch);
}

bool AuthSession::applyProfile(const QVariantMap &candidate)
{
    const QString id = boundedText(candidate.value(QStringLiteral("id")), 160);
    const QString email = boundedText(candidate.value(QStringLiteral("email")), 320).toLower();
    if (id.isEmpty() || email.isEmpty())
        return false;
    QString name = boundedText(candidate.value(QStringLiteral("display_name")), 160);
    if (name.isEmpty())
        name = email.section(QLatin1Char('@'), 0, 0);
    QVariantMap updated {
        {QStringLiteral("id"), id},
        {QStringLiteral("email"), email},
        {QStringLiteral("display_name"), name},
        {QStringLiteral("avatar_url"), boundedText(candidate.value(QStringLiteral("avatar_url")), 2048)},
        {QStringLiteral("tier"), boundedText(candidate.value(QStringLiteral("tier"), QStringLiteral("free")), 64)},
        {QStringLiteral("plan"), boundedText(candidate.value(QStringLiteral("plan")), 64)},
        {QStringLiteral("product"), boundedText(candidate.value(QStringLiteral("product")), 64)},
    };
    for (const QString &field : {QStringLiteral("credit_balance"), QStringLiteral("bonus_balance")}) {
        bool ok = false;
        const double value = candidate.value(field, 0.0).toDouble(&ok);
        if (!ok || !std::isfinite(value) || value < 0.0 || value > 1.0e15)
            return false;
        updated.insert(field, value);
    }
    if (updated == m_profile)
        return true;
    m_profile = updated;
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.setFallbacksEnabled(false);
    settings.setValue(kProfileKey, m_profile);
    emit profileChanged();
    return true;
}

void AuthSession::publishAccessToken(const QString &token, quint64 expectedEpoch)
{
    if (!isCurrentEpoch(expectedEpoch))
        return;
    const bool changed = m_accessToken != token;
    if (token.isEmpty() && !changed && (!m_api || !m_api->hasBearerToken()))
        return;
    m_accessToken = token;
    advanceEpoch(m_tokenEpoch);
    if (m_api) {
        if (token.isEmpty())
            m_api->clearBearerToken();
        else
            m_api->setBearerToken(token);
    }
    if (!isCurrentEpoch(expectedEpoch))
        return;
    emit tokenEpochChanged(m_tokenEpoch);
    if (!isCurrentEpoch(expectedEpoch))
        return;
    emit tokensChanged();
}

bool AuthSession::persistRefreshToken()
{
    if (!validSecret(m_refreshToken)) {
        SecureStore::remove(kRefreshKey);
        setStoredSession(false);
        return false;
    }
    if (SecureStore::write(kRefreshKey, m_refreshToken)) {
        setStoredSession(true);
        return true;
    }
    SecureStore::remove(kRefreshKey);
    setStoredSession(false);
    setError(QStringLiteral("session_not_persisted"),
             tr("Secure credential storage is unavailable. Any saved session was kept; try again when it is available."));
    return false;
}

void AuthSession::loadCachedProfile()
{
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.setFallbacksEnabled(false);
    const QVariantMap cached = settings.value(kProfileKey).toMap();
    if (!cached.isEmpty() && !applyProfile(cached))
        clearCachedProfile();
}

void AuthSession::clearCachedProfile()
{
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.setFallbacksEnabled(false);
    settings.remove(kProfileKey);
    if (m_profile.isEmpty())
        return;
    m_profile.clear();
    emit profileChanged();
}

void AuthSession::clearSession(bool expired, bool preserveLogout)
{
    const bool hadSession = m_authenticated || m_hasStoredSession
        || !m_accessToken.isEmpty() || !m_refreshToken.isEmpty();
    const bool hadPendingLifecycle = m_restoring || m_refreshOperation != 0
        || m_credentialOperation != 0 || m_resetOperation != 0 || m_logoutAllOperation != 0;
    const bool logoutAllPending = m_logoutAllOperation != 0;
    QList<quint64> cancelled {m_refreshOperation, m_credentialOperation,
                              m_resetOperation, m_logoutAllOperation,
                              m_profileOperation};
    if (!preserveLogout)
        cancelled.append(m_logoutOperation);
    cancelled.removeAll(quint64{0});
    advanceEpoch(m_epoch);
    m_refreshTimer.stop();
    m_refreshOperation = 0;
    m_refreshEpoch = 0;
    m_refreshRestoring = false;
    m_credentialOperation = 0;
    m_credentialEpoch = 0;
    m_credentialRegistration = false;
    m_resetOperation = 0;
    m_resetEpoch = 0;
    m_resetCompletion = false;
    m_logoutAllOperation = 0;
    m_logoutAllEpoch = 0;
    m_profileOperation = 0;
    m_profileEpoch = 0;
    if (!preserveLogout) {
        m_logoutOperation = 0;
        m_logoutEpoch = 0;
    }
    updateBusy();
    if (m_api) {
        for (const quint64 operation : cancelled)
            m_api->cancelOperation(operation);
    }
    m_refreshToken.clear();
    SecureStore::remove(kRefreshKey);
    setStoredSession(false);
    publishAccessToken({}, m_epoch);
    clearCachedProfile();
    if (m_authenticated) {
        m_authenticated = false;
        emit authenticatedChanged();
    }
    finishRestore();
    if (expired) {
        if (hadSession)
            emit sessionExpired();
    } else if (hadSession || hadPendingLifecycle) {
        emit signedOut();
    }
    if (logoutAllPending)
        emit logoutAllCompleted(false);
}

void AuthSession::scheduleRefresh(qint64 expiresInSeconds)
{
    if (m_shuttingDown || m_refreshToken.isEmpty())
        return;
    const qint64 bounded = std::clamp<qint64>(expiresInSeconds, 1, 31536000);
    const qint64 lead = bounded > 120 ? 60 : std::max<qint64>(1, bounded / 10);
    const qint64 delaySeconds = std::max<qint64>(1, bounded - lead);
    const qint64 delayMs = std::min<qint64>(delaySeconds * 1000, std::numeric_limits<int>::max());
    m_refreshTimer.start(static_cast<int>(delayMs));
}

void AuthSession::rejectTenantMismatch(const QString &reason)
{
    if (m_shuttingDown)
        return;
    const bool announce = m_authenticated || m_hasStoredSession
        || !m_accessToken.isEmpty() || !m_refreshToken.isEmpty() || m_restoring;
    setError(QStringLiteral("tenant_mismatch"), sanitizedMessage(reason));
    clearSession(true);
    if (!announce)
        emit signedOut();
}

void AuthSession::finishRestore()
{
    const quint64 epoch = m_epoch;
    setRestoring(false);
    if (!isCurrentEpoch(epoch))
        return;
    setReady(true);
}
