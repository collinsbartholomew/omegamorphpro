#pragma once

#include <QObject>
#include <QStringList>
#include <QString>
#include <QVariantMap>
#include "DeviceIdentity.h"

class AuthManager;
class SessionManager;
class CameraManager;
class RecordingManager;
class ConfigManager;
class CharacterCatalogModel;
class PresetModel;
class BackendClient;

class AppController : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString currentPage READ currentPage WRITE setCurrentPage NOTIFY currentPageChanged)
    Q_PROPERTY(QString appVersion READ appVersion CONSTANT)
    Q_PROPERTY(bool isReady READ isReady NOTIFY isReadyChanged)
    Q_PROPERTY(bool swapStartPending READ swapStartPending NOTIFY swapStartPendingChanged)
    Q_PROPERTY(QString swapMode READ swapMode WRITE setSwapMode NOTIFY swapModeChanged)
    Q_PROPERTY(QString realtimeProvider READ realtimeProvider WRITE setRealtimeProvider NOTIFY realtimeProviderChanged)
    Q_PROPERTY(QString swapTier READ swapTier WRITE setSwapTier NOTIFY swapTierChanged)
    Q_PROPERTY(bool hdAvailable READ hdAvailable NOTIFY hdAvailableChanged)
    Q_PROPERTY(bool showWhatsNew READ showWhatsNew WRITE setShowWhatsNew NOTIFY showWhatsNewChanged)
    // Order id of the payment currently in flight (written by BuyCreditsDrawer)
    // so late/stale order callbacks can be ignored instead of clobbering UI.
    Q_PROPERTY(QString pendingPaymentOrderId READ pendingPaymentOrderId WRITE setPendingPaymentOrderId NOTIFY pendingPaymentOrderIdChanged)
    Q_PROPERTY(bool showSettings READ showSettings WRITE setShowSettings NOTIFY showSettingsChanged)
    Q_PROPERTY(bool showBuyCredits READ showBuyCredits WRITE setShowBuyCredits NOTIFY showBuyCreditsChanged)
    Q_PROPERTY(bool showTour READ showTour WRITE setShowTour NOTIFY showTourChanged)
    Q_PROPERTY(bool showDownloads READ showDownloads WRITE setShowDownloads NOTIFY showDownloadsChanged)
    Q_PROPERTY(bool showLockScreen READ showLockScreen WRITE setShowLockScreen NOTIFY showLockScreenChanged)
    Q_PROPERTY(QString lockTitle READ lockTitle NOTIFY lockScreenChanged)
    Q_PROPERTY(QString lockMessage READ lockMessage NOTIFY lockScreenChanged)
    Q_PROPERTY(bool lockDismissable READ lockDismissable NOTIFY lockScreenChanged)
    Q_PROPERTY(LockReason lockReason READ lockReason NOTIFY lockScreenChanged)
    // Open modal dialogs (ConfirmDialog/UploadConsent/WhatsNew) register here so
    // the global Escape shortcut can close the topmost one deterministically.
    Q_PROPERTY(int openModals READ openModals NOTIFY openModalsChanged)

public:
    enum class LockReason { Security, Credits, Capacity };
    Q_ENUM(LockReason)
    explicit AppController(AuthManager *auth,
                           SessionManager *session,
                           CameraManager *camera,
                           RecordingManager *recording,
                           ConfigManager *config,
                           CharacterCatalogModel *catalog,
                           PresetModel *presets,
                           BackendClient *backend,
                           QObject *parent = nullptr);

    QString currentPage() const { return m_currentPage; }
    void setCurrentPage(const QString &page);
    // Verify mode (--verify-qml) has no session: bypass the auth clamp so the
    // dashboard and all its components actually get instantiated and checked.
    Q_INVOKABLE void setCurrentPageForced(const QString &page);

    QString appVersion() const { return DeviceIdentity::appVersion(); }
    bool isReady() const { return m_isReady; }
    bool swapStartPending() const { return m_swapStartPending; }

    /// Minimum combined balance (credits + bonus) required to unlock a
    /// credits lock / start a swap — same predicate SessionManager uses.
    Q_INVOKABLE double creditUnlockThreshold() const { return minStartCredits(); }

    QString swapMode() const { return m_swapMode; }
    void setSwapMode(const QString &mode);

    QString realtimeProvider() const { return m_realtimeProvider; }
    void setRealtimeProvider(const QString &provider);

    QString swapTier() const { return m_swapTier; }
    void setSwapTier(const QString &tier);

    bool hdAvailable() const { return m_hdAvailable; }
    void setHdAvailable(bool available);
    bool showWhatsNew() const { return m_showWhatsNew; }
    QString pendingPaymentOrderId() const { return m_pendingPaymentOrderId; }
    void setPendingPaymentOrderId(const QString &v);
    void setShowWhatsNew(bool v);
    bool showSettings() const { return m_showSettings; }
    void setShowSettings(bool v);
    bool showBuyCredits() const { return m_showBuyCredits; }
    void setShowBuyCredits(bool v);
    bool showTour() const { return m_showTour; }
    void setShowTour(bool v);
    bool showDownloads() const { return m_showDownloads; }
    void setShowDownloads(bool v);
    bool showLockScreen() const { return m_showLockScreen; }
    void setShowLockScreen(bool v);
    QString lockTitle() const { return m_lockTitle; }
    QString lockMessage() const { return m_lockMessage; }
    bool lockDismissable() const { return m_lockDismissable; }
    LockReason lockReason() const { return m_lockReason; }
    int openModals() const { return m_openModals; }

public slots:
    void navigateTo(const QString &page);
    void openSettings();
    void openAccountUsage();
    void requestEscape();
    Q_INVOKABLE void modalOpened(const QString &id = QString());
    Q_INVOKABLE void modalClosed(const QString &id = QString());
    Q_INVOKABLE void requestModalEscape();
    void openBuyCredits();
    void openHelp();
    void openPreview();
    void openPopout();
    void openDownloads();
    void closeDownloads();
    void showLock(const QString &title, const QString &message, bool dismissable = false);
    /// Explicit-reason variant: callers pass the LockReason instead of having
    /// it sniffed from the title text (title matching breaks under i18n).
    Q_INVOKABLE void showLockWithReason(const QString &title, const QString &message,
                                        LockReason reason, bool dismissable = false);
    void dismissLockScreen();
    void notify(const QString &message, const QString &type = QStringLiteral("info"),
                const QString &category = QString());
    void requestOpenNotifications();
    void showOsNotification(const QString &title, const QString &body);
    void handleDeepLink(const QString &url);
    void quitApp();
    void startSwap();
    void stopSwap();
    void toggleSwap();

signals:
    void currentPageChanged();
    void isReadyChanged();
    void swapStartPendingChanged();
    void swapModeChanged();
    void realtimeProviderChanged();
    void swapTierChanged();
    void hdAvailableChanged();
    void showWhatsNewChanged();
    void pendingPaymentOrderIdChanged();
    void showSettingsChanged();
    void showBuyCreditsChanged();
    void showTourChanged();
    void accountUsageRequested();
    void escapeRequested();
    void modalEscapeRequested(const QString &id);
    void openModalsChanged();
    void openNotificationsRequested();
    void showDownloadsChanged();
    void showLockScreenChanged();
    void lockScreenChanged();
    void errorOccurred(const QString &title, const QString &message);
    void notification(const QString &message, const QString &type, const QString &category); // info|success|warning|error
    void deepLinkReceived(const QString &url);
    void helpRequested();
    void previewRequested();
    void popoutRequested();

private:
    AuthManager *m_auth;
    SessionManager *m_session;
    CameraManager *m_camera;
    RecordingManager *m_recording;
    ConfigManager *m_config;
    CharacterCatalogModel *m_catalog;
    PresetModel *m_presets;
    BackendClient *m_backend;

    QString m_currentPage = QStringLiteral("auth");
    bool m_isReady = false;
    bool m_swapStartPending = false;
    QString m_swapMode = QStringLiteral("character"); // character | prompt | scene
    QString m_realtimeProvider = QStringLiteral("decart"); // decart | fal
    QString m_swapTier = QStringLiteral("standard"); // standard | hd
    bool m_hdAvailable = false;
    bool m_showWhatsNew = false;
    QString m_pendingPaymentOrderId;
    bool m_showSettings = false;
    bool m_showBuyCredits = false;
    bool m_showTour = false;
    bool m_showDownloads = false;
    bool m_showLockScreen = false;
    QString m_lockTitle;
    QString m_lockMessage;
    int m_openModals = 0;
    QStringList m_modalStack;
    bool m_lockDismissable = false;
    LockReason m_lockReason = LockReason::Security;

private:
    void setSwapStartPending(bool pending);
    void handleCameraError(const QString &message);
    bool directDecartMode() const;
    void updateHdAvailability();
    /// Normal mode: max(Session.minCreditsToStart, first whole-second charge).
    /// Explicit direct-Decart mode has no LiveMorph credit threshold.
    double minStartCredits() const;
    /// Record only backend-created checkout state. A callback may verify only
    /// this exact order/reference pair; link-provided identifiers are never
    /// allowed to establish local pending state on their own.
    void rememberPendingPayment(const QString &orderId, const QString &reference);
    void verifyPersistedPaymentReturn();
    /// Terminal cleanup for a persisted deep-link payment once its verify
    /// reaches a terminal state (drops pending/* keys + in-flight marker).
    void clearPendingPayment(const QString &orderId);
    class QSystemTrayIcon *m_tray = nullptr; // ONE persistent tray icon
};
