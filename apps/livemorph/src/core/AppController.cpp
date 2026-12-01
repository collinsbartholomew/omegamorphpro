#include "AppController.h"
#include <QSystemTrayIcon>
#include <QTimer>
#include <QIcon>
#include <QUrl>
#include <QUrlQuery>
#include <QSettings>
#include "AuthManager.h"
#include "SessionManager.h"
#include "../services/BackendClient.h"
#include "CameraManager.h"
#include "RecordingManager.h"
#include "ConfigManager.h"
#include "models/CharacterCatalogModel.h"
#include "models/PresetModel.h"

#include <QCoreApplication>
#include <QMetaObject>

static const QStringList kAuthedPages = {
    QStringLiteral("dashboard"),
    QStringLiteral("buy-credits"),
    QStringLiteral("settings"),
};

static QString paymentOrderId(const QVariantMap &payload)
{
    QString id = payload.value(QStringLiteral("order_id")).toString();
    if (id.isEmpty())
        id = payload.value(QStringLiteral("id")).toString();
    return id;
}

static QString paymentReference(const QVariantMap &payload)
{
    QString ref = payload.value(QStringLiteral("reference")).toString();
    if (ref.isEmpty())
        ref = payload.value(QStringLiteral("provider_ref")).toString();
    if (ref.isEmpty())
        ref = payload.value(QStringLiteral("payment_id")).toString();
    return ref;
}

AppController::AppController(AuthManager *auth,
                             SessionManager *session,
                             CameraManager *camera,
                             RecordingManager *recording,
                             ConfigManager *config,
                             CharacterCatalogModel *catalog,
                             PresetModel *presets,
                             BackendClient *backend,
                             QObject *parent)
    : QObject(parent)
    , m_auth(auth)
    , m_session(session)
    , m_camera(camera)
    , m_recording(recording)
    , m_config(config)
    , m_catalog(catalog)
    , m_presets(presets)
    , m_backend(backend)
{
    // Restore only locally created checkout state. Deep-link parameters alone
    // can never create this marker (see handleDeepLink).
    {
        QSettings s(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
        m_pendingPaymentOrderId = s.value(QStringLiteral("pending/paymentOrder")).toString();
    }
    // Restore the persisted engine tier (swapTier) across launches.
    {
        QSettings s(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
        const QString saved = s.value(QStringLiteral("session/swapTier")).toString();
        if (saved == QLatin1String("standard") || saved == QLatin1String("hd"))
            m_swapTier = saved;
        if (m_session)
            m_session->setHdActive(false);
    }
    updateHdAvailability();
    connect(m_auth, &AuthManager::signedIn, this, [this]() {
        setCurrentPage(QStringLiteral("dashboard"));
        emit notification(tr("Signed in"), QStringLiteral("success"), QString());
        if (m_auth)
            m_auth->refreshProfile();
        updateHdAvailability();
        // Start camera only after successful auth when user opted in
        if (m_config && m_config->startWithCamera() && m_camera
            && !m_camera->isActive() && !m_camera->isStarting())
            m_camera->start();
    });
    connect(m_auth, &AuthManager::profileChanged, this, &AppController::updateHdAvailability);
    connect(m_auth, &AuthManager::signingOut, this, [this]() {
        setSwapStartPending(false);
        if (m_session && m_session->isActive())
            m_session->stopSession();
        if (m_recording && m_recording->isRecording())
            m_recording->stopRecording(QStringLiteral("sign-out"));
    });
    // Bootstrap carries the server-side hd_multiplier — re-evaluate the HD gate
    // when it (re)loads instead of having a second, conflicting setter.
    if (m_auth && m_auth->backend())
        connect(m_auth->backend(), &BackendClient::bootstrapChanged, this, &AppController::updateHdAvailability);
    connect(m_auth, &AuthManager::signedOut, this, [this]() {
        if (m_session && m_session->isActive())
            m_session->stopSession();
        if (m_recording && m_recording->isRecording())
            m_recording->stopRecording(QStringLiteral("sign-out"));
        if (m_camera)
            m_camera->stop();
        // Sign-out resets EVERY overlay and the modal stack — otherwise a
        // settings/buy-credits/tour/lock overlay (or a stale modal entry)
        // would stay up over the auth screen and keep the Escape/modal
        // gates armed for a session that no longer exists.
        setShowSettings(false);
        setShowBuyCredits(false);
        setShowTour(false);
        setShowWhatsNew(false);
        setShowDownloads(false);
        setShowLockScreen(false);
        if (!m_modalStack.isEmpty()) {
            m_modalStack.clear();
            m_openModals = 0;
            emit openModalsChanged();
        }
        updateHdAvailability();
        setCurrentPage(QStringLiteral("auth"));
        emit notification(tr("Signed out"), QStringLiteral("info"), QString());
    });
    connect(m_auth, &AuthManager::authenticatedChanged, this, [this]() {
        if (!m_auth->isAuthenticated() && kAuthedPages.contains(m_currentPage))
            setCurrentPage(QStringLiteral("auth"));
        else if (m_auth->isAuthenticated() && m_currentPage == QLatin1String("auth"))
            setCurrentPage(QStringLiteral("dashboard"));
        verifyPersistedPaymentReturn();
    });
    // Terminal cleanup for payment orders: once a verify/poll reaches a
    // terminal state, drop the persisted deep-link keys and the in-flight
    // marker so the next launch/sign-in never re-verifies a settled order.
    if (m_backend) {
        connect(m_backend, &BackendClient::paymentOrderCreated, this, [this](const QVariantMap &order) {
            const QString oid = paymentOrderId(order);
            if (oid.isEmpty() || (!m_pendingPaymentOrderId.isEmpty() && m_pendingPaymentOrderId != oid))
                return; // a late create response must not replace the active order
            QString ref = paymentReference(order);
            if (ref.isEmpty())
                ref = m_backend->providerRefForOrder(oid);
            rememberPendingPayment(oid, ref);
        });
        connect(m_backend, &BackendClient::paymentOrderVerified, this, [this](const QVariantMap &result) {
            const QString oid = paymentOrderId(result);
            if (!oid.isEmpty() && !result.value(QStringLiteral("in_flight")).toBool())
                clearPendingPayment(oid);
        });
        connect(m_backend, &BackendClient::paymentOrderStatusReceived, this, [this](const QVariantMap &status) {
            const QString oid = paymentOrderId(status);
            if (!oid.isEmpty() && oid == m_pendingPaymentOrderId) {
                QString ref = paymentReference(status);
                if (ref.isEmpty())
                    ref = m_backend->providerRefForOrder(oid);
                if (!ref.isEmpty())
                    rememberPendingPayment(oid, ref);
            }
            const QString st = status.value(QStringLiteral("status")).toString().toLower();
            if (!oid.isEmpty()
                && (st == QLatin1String("provisioned") || st == QLatin1String("failed")
                    || st == QLatin1String("cancelled") || st == QLatin1String("expired")
                    || st == QLatin1String("refunded")))
                clearPendingPayment(oid);
        });
    }
    // Server-initiated disconnect (credits depleted / admin revoke): raise the
    // lock overlay with an EXPLICIT reason from the stable backend code instead
    // of guessing from display text.
    connect(m_auth, &AuthManager::forceDisconnected, this, [this](const QString &reason) {
        const QString code = m_auth ? m_auth->lastForceDisconnectCode() : QString();
        const bool credits = code == QLatin1String("insufficient_credits")
            || code == QLatin1String("credits_exhausted")
            || code == QLatin1String("credits_depleted");
        // LiveMorph's balance socket does not bill or administer an explicit
        // direct-Decart session. Never let its credit gate disable that
        // customer's own-key transport; security/capacity codes still apply.
        if (credits && directDecartMode())
            return;
        if (code == QLatin1String("platform_budget_exhausted")) {
            showLockWithReason(tr("Service capacity exhausted — try again later"),
                               reason.isEmpty() ? tr("Service capacity exhausted — try again later") : reason,
                               LockReason::Capacity, false);
        } else if (credits) {
            showLockWithReason(tr("Credits depleted"),
                               reason.isEmpty() ? tr("Top up to return to the stage.") : reason,
                               LockReason::Credits, false);
        } else {
            showLockWithReason(tr("Session locked"),
                               reason.isEmpty() ? tr("This session was locked for security. Sign in again to continue.") : reason,
                               LockReason::Security, false);
        }
    });
    connect(m_auth, &AuthManager::errorMessageChanged, this, [this]() {
        const QString e = m_auth->errorMessage();
        if (!e.isEmpty())
            emit notification(e, QStringLiteral("error"), QString());
    });

    if (m_session) {
        connect(m_session, &SessionManager::error, this, [this](const QString &msg) {
            emit notification(msg, QStringLiteral("error"), QString());
        });
        connect(m_session, &SessionManager::sessionStarted, this, [this]() {
            emit notification(tr("Morph session started"), QStringLiteral("success"), QString());
            // Auto-record when enabled in settings
            if (m_config && m_config->autoRecord() && m_recording && !m_recording->isRecording()) {
                m_recording->startRecording(m_session->activeCharacterId());
            }
        });
        connect(m_session, &SessionManager::sessionStopped, this, [this]() {
            // Both auto-record teardown AND any manual morph-stream recording:
            // a recording must not keep ticking on dead air after the session
            // dies (35s watchdog, force-disconnect, reconnect exhaustion).
            if (m_recording && m_recording->isRecording())
                m_recording->stopRecording(QStringLiteral("session-end"));
        });
    }

    // Enabling the preference is also an explicit recovery action for a
    // returning user who previously disabled start-with-camera.
    if (m_config) {
        connect(m_config, &ConfigManager::directDecartModeChanged, this, [this]() {
            updateHdAvailability();
            // A backend-billed credit lock is irrelevant after an explicit
            // switch to the customer's own Decart account. Other lock reasons
            // remain modal in either mode.
            if (directDecartMode() && m_lockReason == LockReason::Credits)
                setShowLockScreen(false);
        });
        connect(m_config, &ConfigManager::startWithCameraChanged, this, [this]() {
            if (m_config->startWithCamera() && m_auth && m_auth->isAuthenticated()
                && m_camera && !m_camera->isActive() && !m_camera->isStarting())
                m_camera->start();
        });
    }
    if (m_camera) {
        connect(m_camera, &CameraManager::isActiveChanged, this, [this]() {
            if (!m_swapStartPending || !m_camera->isActive())
                return;
            // Re-run every start gate after readiness: balance, auth, character
            // and backend availability may have changed while capture started.
            setSwapStartPending(false);
            startSwap();
        });
        connect(m_camera, &CameraManager::captureError,
                this, &AppController::handleCameraError);
    }

    // Recording events are transient + contextual (with a "Reveal" action), so they
    // are surfaced from QML directly rather than double-emitted here.

    QMetaObject::invokeMethod(this, [this]() {
        m_isReady = true;
        emit isReadyChanged();
        if (m_auth && m_auth->isAuthenticated())
            setCurrentPage(QStringLiteral("dashboard"));
        else
            setCurrentPage(QStringLiteral("auth"));
        verifyPersistedPaymentReturn();
    }, Qt::QueuedConnection);
}

void AppController::setCurrentPage(const QString &page)
{
    QString target = page;
    const bool authed = m_auth && m_auth->isAuthenticated();
    if (!authed && kAuthedPages.contains(target))
        target = QStringLiteral("auth");
    if (authed && target == QLatin1String("auth"))
        target = QStringLiteral("dashboard");
    if (m_currentPage == target)
        return;
    m_currentPage = target;
    emit currentPageChanged();
}

void AppController::setCurrentPageForced(const QString &page)
{
    if (m_currentPage == page)
        return;
    m_currentPage = page;
    emit currentPageChanged();
}

void AppController::setSwapMode(const QString &mode)
{
    static const QStringList allowed = {
        QStringLiteral("character"), QStringLiteral("prompt"), QStringLiteral("scene"),
    };
    if (m_swapMode == mode || !allowed.contains(mode))
        return;
    m_swapMode = mode;
    // Wire scene mode to SessionManager
    if (m_session) {
        m_session->setSceneEnabled(mode == QLatin1String("scene"));
    }
    emit swapModeChanged();
}

void AppController::setRealtimeProvider(const QString &provider)
{
    if (m_realtimeProvider == provider || provider != QLatin1String("decart"))
        return;
    m_realtimeProvider = provider;
    emit realtimeProviderChanged();
}

void AppController::setSwapTier(const QString &tier)
{
    if (m_swapTier == tier || (tier != QLatin1String("standard") && tier != QLatin1String("hd")))
        return;
    if (m_session && m_session->isActive())
        return;
    // Backend-billed HD requires entitlement. Explicit direct-Decart usage is
    // billed by the customer's own Decart account, not by LiveMorph plans.
    const bool directMode = directDecartMode();
    if (tier == QLatin1String("hd") && !m_hdAvailable && !directMode)
        return;
    m_swapTier = tier;
    QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"))
        .setValue(QStringLiteral("session/swapTier"), m_swapTier);
    if (m_session)
        m_session->setHdActive(tier == QLatin1String("hd") && (m_hdAvailable || directMode));
    emit swapTierChanged();
}

void AppController::setHdAvailable(bool available)
{
    const bool changed = m_hdAvailable != available;
    m_hdAvailable = available;
    if (m_session)
        m_session->setHdActive(m_swapTier == QLatin1String("hd")
                               && (m_hdAvailable || directDecartMode()));
    if (changed)
        emit hdAvailableChanged();
}

void AppController::updateHdAvailability()
{
    // Normal mode uses exactly the backend User::hd_entitled predicate. Direct
    // customers instead use their own Decart account, so QML must expose the
    // same effective HD availability that startSwap/setSwapTier enforce.
    const bool available = directDecartMode() || (m_auth && m_auth->hdEntitled());
    const bool changed = m_hdAvailable != available;
    m_hdAvailable = available;
    if (m_session)
        m_session->setHdActive(m_swapTier == QLatin1String("hd")
                               && (m_hdAvailable || directDecartMode()));
    if (changed)
        emit hdAvailableChanged();
}

void AppController::setPendingPaymentOrderId(const QString &v)
{
    if (m_pendingPaymentOrderId == v)
        return;
    m_pendingPaymentOrderId = v;
    QSettings s(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
    if (v.isEmpty()) {
        s.remove(QStringLiteral("pending/paymentOrder"));
        s.remove(QStringLiteral("pending/paymentRef"));
        s.remove(QStringLiteral("pending/paymentReturnPending"));
    } else if (s.value(QStringLiteral("pending/paymentOrder")).toString() != v) {
        s.setValue(QStringLiteral("pending/paymentOrder"), v);
        // A reference and return marker belong to exactly one order.
        s.remove(QStringLiteral("pending/paymentRef"));
        s.remove(QStringLiteral("pending/paymentReturnPending"));
    }
    emit pendingPaymentOrderIdChanged();
}

void AppController::setShowWhatsNew(bool v)
{
    if (m_showWhatsNew == v)
        return;
    m_showWhatsNew = v;
    emit showWhatsNewChanged();
}

void AppController::setShowSettings(bool v)
{
    if (m_showSettings == v)
        return;
    m_showSettings = v;
    emit showSettingsChanged();
}

void AppController::setShowBuyCredits(bool v)
{
    if (m_showBuyCredits == v)
        return;
    m_showBuyCredits = v;
    emit showBuyCreditsChanged();
}

void AppController::navigateTo(const QString &page)
{
    setCurrentPage(page);
}

void AppController::openSettings()
{
    setShowSettings(true);
}

void AppController::openBuyCredits()
{
    if (m_currentPage != QLatin1String("dashboard"))
        setCurrentPage(QStringLiteral("dashboard"));
    setShowBuyCredits(true);
}

void AppController::setShowTour(bool v)
{
    if (m_showTour == v)
        return;
    m_showTour = v;
    emit showTourChanged();
}

void AppController::setShowDownloads(bool v)
{
    if (m_showDownloads == v)
        return;
    m_showDownloads = v;
    emit showDownloadsChanged();
}

void AppController::setShowLockScreen(bool v)
{
    if (m_showLockScreen == v)
        return;
    m_showLockScreen = v;
    emit showLockScreenChanged();
    if (v)
        emit lockScreenChanged();
}

void AppController::openDownloads()
{
    setShowDownloads(true);
}

void AppController::closeDownloads()
{
    setShowDownloads(false);
}

void AppController::showLock(const QString &title, const QString &message, bool dismissable)
{
    // Legacy title-sniffing kept for compatibility — new callers should use
    // showLockWithReason() so the reason survives translation.
    const LockReason reason = title.contains(QStringLiteral("CREDITS"), Qt::CaseInsensitive)
                                  ? LockReason::Credits : LockReason::Security;
    showLockWithReason(title, message, reason, dismissable);
}

void AppController::showLockWithReason(const QString &title, const QString &message,
                                        LockReason reason, bool dismissable)
{
    setSwapStartPending(false);
    m_lockTitle = title;
    m_lockMessage = message;
    m_lockDismissable = dismissable;
    m_lockReason = reason;
    // setShowLockScreen() early-returns when the lock is already up, so its
    // lockScreenChanged() never fires — a second lock (e.g. credits depleted
    // during a maintenance lock) would keep showing the FIRST title/message.
    emit lockScreenChanged();
    setShowLockScreen(true);
}

void AppController::dismissLockScreen()
{
    if (m_lockReason == LockReason::Capacity && m_auth)
        m_auth->reconnectBalanceSocketAfterCapacity();
    setShowLockScreen(false);
}

void AppController::openHelp()
{
    emit helpRequested();
}

void AppController::openAccountUsage()
{
    emit accountUsageRequested();
    setShowSettings(true);
}

void AppController::requestEscape()
{
    emit escapeRequested();
}

void AppController::modalOpened(const QString &id)
{
    // Ordered stack so Escape closes only the TOPMOST modal, not all of them.
    // Unique registration: re-opening an already-open id must not push a
    // duplicate (Escape would then need N presses to close one modal).
    if (m_modalStack.contains(id))
        return;
    m_modalStack.push_back(id);
    m_openModals = m_modalStack.size();
    emit openModalsChanged();
}

void AppController::modalClosed(const QString &id)
{
    m_modalStack.removeAll(id);
    m_openModals = m_modalStack.size();
    emit openModalsChanged();
}

void AppController::requestModalEscape()
{
    // Signal carries the topmost modal's id; only that modal should close.
    emit modalEscapeRequested(m_modalStack.isEmpty() ? QString() : m_modalStack.last());
}

void AppController::requestOpenNotifications()
{
    emit openNotificationsRequested();
}

void AppController::quitApp()
{
    QCoreApplication::quit();
}

bool AppController::directDecartMode() const
{
    return m_config && m_config->directDecartMode();
}

double AppController::minStartCredits() const
{
    if (directDecartMode())
        return 0.0;
    // Normal-mode admission is exactly max(configured minimum, first whole-
    // second charge), with any active HD multiplier already applied by Session.
    if (m_session)
        return m_session->minCreditsToStart();
    if (m_backend)
        return qMax(m_backend->minCreditsToStart(), m_backend->creditsPerSecond());
    return 0.0;
}

void AppController::rememberPendingPayment(const QString &orderId, const QString &reference)
{
    if (orderId.isEmpty() || orderId.size() > 512 || reference.size() > 512)
        return;
    QSettings s(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
    const QString storedOrder = s.value(QStringLiteral("pending/paymentOrder")).toString();
    const QString storedRef = s.value(QStringLiteral("pending/paymentRef")).toString();
    if ((!storedOrder.isEmpty() && storedOrder != orderId)
        || (!m_pendingPaymentOrderId.isEmpty() && m_pendingPaymentOrderId != orderId)
        || (!storedRef.isEmpty() && !reference.isEmpty() && storedRef != reference))
        return;
    setPendingPaymentOrderId(orderId);
    s.setValue(QStringLiteral("pending/paymentOrder"), orderId);
    if (!reference.isEmpty())
        s.setValue(QStringLiteral("pending/paymentRef"), reference);
}

void AppController::verifyPersistedPaymentReturn()
{
    if (!m_auth || !m_auth->isAuthenticated() || !m_auth->backend())
        return;
    QSettings s(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
    if (!s.value(QStringLiteral("pending/paymentReturnPending"), false).toBool())
        return;
    const QString order = s.value(QStringLiteral("pending/paymentOrder")).toString();
    const QString ref = s.value(QStringLiteral("pending/paymentRef")).toString();
    if (order.isEmpty() || ref.isEmpty() || m_pendingPaymentOrderId != order)
        return;
    // Consume the one-shot return marker, but retain the order/reference until
    // a terminal response so duplicate callbacks remain harmless and matched.
    s.remove(QStringLiteral("pending/paymentReturnPending"));
    emit notification(tr("Payment return detected — verifying…"), QStringLiteral("info"), QStringLiteral("payment"));
    m_auth->backend()->verifyPaymentOrder(order, ref);
}

void AppController::clearPendingPayment(const QString &orderId)
{
    QSettings s(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
    const QString pending = s.value(QStringLiteral("pending/paymentOrder")).toString();
    if (!pending.isEmpty() && (orderId.isEmpty() || pending == orderId)) {
        s.remove(QStringLiteral("pending/paymentOrder"));
        s.remove(QStringLiteral("pending/paymentRef"));
        s.remove(QStringLiteral("pending/paymentReturnPending"));
    }
    if (!m_pendingPaymentOrderId.isEmpty() && (orderId.isEmpty() || m_pendingPaymentOrderId == orderId))
        setPendingPaymentOrderId(QString());
}

void AppController::setSwapStartPending(bool pending)
{
    if (m_swapStartPending == pending)
        return;
    m_swapStartPending = pending;
    emit swapStartPendingChanged();
}

void AppController::handleCameraError(const QString &message)
{
    const bool wasPending = m_swapStartPending;
    const bool wasRtcActive = m_session && m_session->isActive();
    const QString detail = message.isEmpty()
        ? tr("Turn the camera on in the stage controls before starting the swap.") : message;
    setSwapStartPending(false);
    if (wasRtcActive) {
        // Do not wait for the first-frame watchdog to discover dead input.
        // stopSession tears down transport/consumer ownership; reportError then
        // preserves a visible Error status instead of replacing it with Ready.
        m_session->stopSession();
        m_session->reportError(detail);
        return;
    }
    if (wasPending)
        emit errorOccurred(tr("Camera is off"), detail);
    else
        emit notification(detail, QStringLiteral("error"), QString());
}

void AppController::startSwap()
{
    const bool directMode = directDecartMode();
    // Only a LiveMorph credit lock may be bypassed by direct mode. Security
    // and platform-capacity locks continue to block every transport.
    if (m_showLockScreen && (!directMode || m_lockReason != LockReason::Credits)) {
        emit errorOccurred(tr("Session locked"), tr("Unlock the session to start a swap."));
        return;
    }
    if (!m_auth || !m_auth->isAuthenticated()) {
        emit errorOccurred(tr("Not signed in"), tr("Please sign in to start morphing."));
        setCurrentPage(QStringLiteral("auth"));
        return;
    }
    // Backend availability applies only to backend-billed sessions. Explicit
    // direct-Decart sessions dial Decart with the customer's own credential.
    if (!directMode && m_backend && m_backend->streamingUnavailable()) {
        emit errorOccurred(tr("Streaming unavailable"),
                           tr("Live morphing is unavailable on this backend right now. Try again later."));
        return;
    }
    // QCamera::start() is asynchronous. Request capture, but never start RTC
    // until activeChanged or a valid frame proves the camera is really ready.
    // CameraManager owns the bounded timeout and reports captureError on failure.
    if (m_camera && !m_camera->isActive()) {
        setSwapStartPending(true);
        m_camera->start();
        return;
    }
    setSwapStartPending(false);
    const double balance = m_auth->creditBalance() + m_auth->bonusBalance();
    if (!directMode && balance <= 0.0) {
        emit errorOccurred(tr("Insufficient credits"), tr("Buy more credits to continue."));
        openBuyCredits();
        return;
    }
    // Normal mode: max(configured minimum, first whole-second charge) against
    // credit + bonus. Direct mode has no LiveMorph balance gate.
    const double minStart = minStartCredits();
    if (!directMode && minStart > 0.0 && balance < minStart) {
        emit errorOccurred(tr("Low credits"),
            tr("Need at least %1 credits to start. Buy more credits.")
                .arg(QString::number(minStart, 'f', 0)));
        openBuyCredits();
        return;
    }
    // Electron avatarPrompt gate: no character/prompt/reference image picked
    // → toast, no session. A reference-image-only custom selection counts via
    // activeCharacterImage even when activeCharacterId is empty.
    if (m_session
        && m_session->activeCharacterId().isEmpty()
        && m_session->activePrompt().isEmpty()
        && m_session->activeCharacterImage().isEmpty()) {
        emit errorOccurred(tr("Pick a character"),
                           tr("Pick or upload a character before starting your swap."));
        return;
    }
    if (!m_session)
        return;
    if (!directMode && m_swapTier == QLatin1String("hd") && !m_hdAvailable) {
        setSwapTier(QStringLiteral("standard"));
        emit errorOccurred(tr("HD is locked"), tr("HD requires an eligible paid plan. Starting standard instead."));
    }
    m_session->startSession(m_realtimeProvider, m_swapTier);
}

void AppController::stopSwap()
{
    setSwapStartPending(false);
    if (m_session)
        m_session->stopSession();
}

void AppController::toggleSwap()
{
    if (m_swapStartPending || (m_session && m_session->isActive()))
        stopSwap();
    else
        startSwap();
}

void AppController::openPreview()
{
    emit previewRequested();
}

void AppController::openPopout()
{
    emit popoutRequested();
}

void AppController::notify(const QString &message, const QString &type, const QString &category)
{
    emit notification(message, type.isEmpty() ? QStringLiteral("info") : type, category);
}


void AppController::showOsNotification(const QString &title, const QString &body)
{
    // Settings ▸ General ▸ "Desktop notifications" gate (notifications/desktop)
    if (m_config) {
        const QVariant v = m_config->value(QStringLiteral("notifications/desktop"), true);
        const bool enabled = (v == true || v == QStringLiteral("true"));
        if (!enabled)
            return;
    }
    if (!QSystemTrayIcon::isSystemTrayAvailable()) {
        // No tray: do NOT re-emit notification() here — that signal feeds
        // Notifier::push, whose pushed() signal calls back into this method,
        // causing infinite recursion (stack overflow) on tray-less systems.
        // The in-app toast/center already display the item via Notifier itself.
        return;
    }
    // ONE persistent tray icon — creating/destroying an icon per notification
    // churned the notification area (ghost entries on some DEs).
    if (!m_tray) {
        m_tray = new QSystemTrayIcon(this);
        m_tray->setIcon(QIcon(QStringLiteral(":/assets/livemorph-icon.png")));
        m_tray->show();
    }
    m_tray->showMessage(title, body, QSystemTrayIcon::Information, 5000);
}

void AppController::handleDeepLink(const QString &url)
{
    const QUrl u(url.trimmed(), QUrl::StrictMode);
    // Never hand the query string to QML — callbacks can carry tickets and
    // payment references. The cleaned signal is diagnostic/navigation only.
    QUrl clean = u;
    clean.setQuery(QString());
    clean.setFragment(QString());
    emit deepLinkReceived(clean.toString());

    if (!u.isValid() || u.isRelative() || !u.userInfo().isEmpty()) {
        emit notification(tr("Ignored link (unrecognized origin)"), QStringLiteral("warning"), QString());
        return;
    }

    const QString scheme = u.scheme().toLower();
    const QString host = u.host().toLower();
    const QString path = u.path();
    const bool customScheme = scheme == QLatin1String("omegarevelation")
        || scheme == QLatin1String("livemorph");
    const QString baseUrl = m_backend ? m_backend->baseUrl()
                                      : (m_config ? m_config->apiBaseUrl() : QString());
    const QUrl api(baseUrl, QUrl::StrictMode);
    const int apiDefaultPort = api.scheme().compare(QLatin1String("https"), Qt::CaseInsensitive) == 0 ? 443 : 80;
    const bool expectedApiOrigin = scheme == QLatin1String("https") && api.isValid()
        && !api.host().isEmpty()
        && host == api.host().toLower()
        && u.port(443) == api.port(apiDefaultPort);
    const bool paymentPath = path == QLatin1String("/payments/callback")
        || path == QLatin1String("/api/v1/payments/callback");
    const bool customPayment = customScheme && host == QLatin1String("payments")
        && (path == QLatin1String("/callback") || path == QLatin1String("/return"));
    const QUrlQuery q(u);

    if (customPayment || (expectedApiOrigin && paymentPath)) {
        // Exactly one order and reference are required. Besides preventing
        // parser ambiguity, this binds the OS callback to the checkout created
        // locally instead of allowing an unsolicited order-verification probe.
        if (q.allQueryItemValues(QStringLiteral("order_id")).size() != 1
            || q.allQueryItemValues(QStringLiteral("reference")).size() != 1) {
            emit notification(tr("Ignored payment return (invalid order/reference)"),
                              QStringLiteral("warning"), QStringLiteral("payment"));
            return;
        }
        const QString order = q.queryItemValue(QStringLiteral("order_id"));
        const QString ref = q.queryItemValue(QStringLiteral("reference"));
        QSettings s(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"));
        const QString pendingOrder = s.value(QStringLiteral("pending/paymentOrder")).toString();
        const QString pendingRef = s.value(QStringLiteral("pending/paymentRef")).toString();
        const QString backendRef = m_backend ? m_backend->providerRefForOrder(order) : QString();
        const bool localMatch = !order.isEmpty() && order.size() <= 512
            && !ref.isEmpty() && ref.size() <= 512
            && m_pendingPaymentOrderId == order && pendingOrder == order
            && !pendingRef.isEmpty() && pendingRef == ref
            && (backendRef.isEmpty() || backendRef == pendingRef);
        if (!localMatch) {
            emit notification(tr("Ignored payment return (no matching pending order/reference)"),
                              QStringLiteral("warning"), QStringLiteral("payment"));
            return;
        }

        if (m_auth && m_auth->backend() && m_auth->isAuthenticated()) {
            s.remove(QStringLiteral("pending/paymentReturnPending"));
            emit notification(tr("Payment return detected — verifying…"), QStringLiteral("info"), QStringLiteral("payment"));
            m_auth->backend()->verifyPaymentOrder(order, pendingRef);
        } else {
            // Only an already validated return may set the one-shot resume
            // marker consumed after a subsequent sign-in.
            s.setValue(QStringLiteral("pending/paymentReturnPending"), true);
            emit notification(tr("Payment reference received — will verify after sign-in"),
                              QStringLiteral("info"), QStringLiteral("payment"));
        }
        openBuyCredits();
        return;
    }

    // OAuth tickets are accepted only on our registered custom schemes. An
    // API-host HTTPS URL or an arbitrary query containing "ticket" is not an
    // OAuth callback and must never reach the ticket exchange endpoint.
    if (customScheme && host == QLatin1String("oauth")) {
        const QString err = q.queryItemValue(QStringLiteral("error"));
        if (!err.isEmpty()) {
            emit notification(tr("Google sign-in failed: %1").arg(err), QStringLiteral("error"), QString());
            navigateTo(QStringLiteral("auth"));
            return;
        }
        const QString ticket = q.queryItemValue(QStringLiteral("ticket"));
        if (!ticket.isEmpty() && m_auth) {
            const QString state = q.queryItemValue(QStringLiteral("state"));
            if (!m_auth->verifyGoogleState(state)) {
                emit notification(tr("Ignored sign-in link (security state mismatch)"), QStringLiteral("error"), QString());
                navigateTo(QStringLiteral("auth"));
                return;
            }
            emit notification(tr("Completing Google sign-in…"), QStringLiteral("info"), QString());
            m_auth->exchangeOAuthTicket(ticket);
            return;
        }
        emit notification(tr("OAuth callback missing ticket"), QStringLiteral("error"), QString());
        navigateTo(QStringLiteral("auth"));
        return;
    }

    if (customScheme && (host == QLatin1String("auth") || host == QLatin1String("login"))) {
        navigateTo(QStringLiteral("auth"));
        return;
    }
    if (customScheme && (host == QLatin1String("credits") || host == QLatin1String("buy"))) {
        openBuyCredits();
        return;
    }

    emit notification(tr("Ignored link (unrecognized origin)"), QStringLiteral("warning"), QString());
}
