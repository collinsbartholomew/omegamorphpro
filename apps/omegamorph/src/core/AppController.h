#pragma once

#include <QList>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QStringList>
#include <QVariantMap>

#include <optional>

class AppController final : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString currentRoute READ currentRoute WRITE setCurrentRoute NOTIFY currentRouteChanged)
    Q_PROPERTY(QString currentPage READ currentPage WRITE setCurrentPage NOTIFY currentPageChanged)
    Q_PROPERTY(Page page READ page WRITE setPage NOTIFY currentPageChanged)
    Q_PROPERTY(QString currentModel READ currentModel WRITE setCurrentModel NOTIFY currentModelChanged)
    Q_PROPERTY(QString selectedModel READ currentModel WRITE setCurrentModel NOTIFY currentModelChanged)
    Q_PROPERTY(QString currentVersion READ currentVersion WRITE setCurrentVersion NOTIFY currentVersionChanged)
    Q_PROPERTY(QString selectedVersion READ currentVersion WRITE setCurrentVersion NOTIFY currentVersionChanged)
    Q_PROPERTY(Surface surface READ surface WRITE setSurface NOTIFY currentSurfaceChanged)
    Q_PROPERTY(QString currentSurface READ currentSurface WRITE setCurrentSurface NOTIFY currentSurfaceChanged)
    Q_PROPERTY(QString selectedSurface READ currentSurface WRITE setCurrentSurface NOTIFY currentSurfaceChanged)
    Q_PROPERTY(QString selectedModelKey READ selectedModelKey WRITE setSelectedModelKey NOTIFY selectedModelKeyChanged)
    Q_PROPERTY(QString pendingRoute READ pendingRoute NOTIFY pendingRouteChanged)
    Q_PROPERTY(QStringList routeHistory READ routeHistory NOTIFY historyChanged)
    Q_PROPERTY(QString headerTitle READ headerTitle NOTIFY currentRouteChanged)
    Q_PROPERTY(QString appVersion READ appVersion CONSTANT)
    Q_PROPERTY(bool ready READ isReady NOTIFY readyChanged)
    Q_PROPERTY(bool authenticated READ isAuthenticated NOTIFY authenticatedChanged)
    Q_PROPERTY(bool authReady READ isAuthReady NOTIFY authReadyChanged)
    Q_PROPERTY(bool canGoBack READ canGoBack NOTIFY historyChanged)
    Q_PROPERTY(bool canGoForward READ canGoForward NOTIFY historyChanged)
    Q_PROPERTY(bool sidebarCollapsed READ sidebarCollapsed WRITE setSidebarCollapsed NOTIFY sidebarCollapsedChanged)
    Q_PROPERTY(bool mobileSidebarOpen READ mobileSidebarOpen WRITE setMobileSidebarOpen NOTIFY mobileSidebarOpenChanged)
    Q_PROPERTY(QString activeDialog READ activeDialog NOTIFY activeDialogChanged)
    Q_PROPERTY(QVariantMap dialogData READ dialogData NOTIFY dialogDataChanged)
    Q_PROPERTY(bool dialogOpen READ isDialogOpen NOTIFY dialogOpenChanged)
    Q_PROPERTY(int openDialogs READ openDialogs NOTIFY openDialogsChanged)
    // The shell's window geometry. Responsive decisions must read the window,
    // never a page's own width (a page is already inset by the sidebar), so
    // every screen derives its layout flags from these values.
    Q_PROPERTY(int windowWidth READ windowWidth WRITE setWindowWidth NOTIFY windowGeometryChanged)
    Q_PROPERTY(int windowHeight READ windowHeight WRITE setWindowHeight NOTIFY windowGeometryChanged)
    Q_PROPERTY(bool maintenanceMode READ maintenanceMode NOTIFY maintenanceModeChanged)
    Q_PROPERTY(QString maintenanceMessage READ maintenanceMessage NOTIFY maintenanceMessageChanged)
    Q_PROPERTY(QString maintenanceUntil READ maintenanceUntil NOTIFY maintenanceUntilChanged)
    Q_PROPERTY(bool updateAvailable READ updateAvailable NOTIFY updateAvailableChanged)
    Q_PROPERTY(QString updateVersion READ updateVersion NOTIFY updateVersionChanged)
    Q_PROPERTY(QString updateUrl READ updateUrl NOTIFY updateUrlChanged)
    Q_PROPERTY(bool shuttingDown READ isShuttingDown NOTIFY shuttingDownChanged)
    Q_PROPERTY(bool tenantValidated READ isTenantValidated NOTIFY tenantValidatedChanged)
    Q_PROPERTY(QStringList allowedModelIds READ allowedModelIds NOTIFY allowedModelIdsChanged)
    Q_PROPERTY(double billingCreditsPerSecond READ billingCreditsPerSecond NOTIFY billingRatesChanged)
    Q_PROPERTY(double billingHdMultiplier READ billingHdMultiplier NOTIFY billingRatesChanged)

public:
    enum class Page {
        Home,
        Model,
        Studio,
        AccessKeys,
        Usage,
        Billing,
        Auth
    };
    Q_ENUM(Page)

    enum class Surface {
        Realtime,
        Batch,
        Api,
        About
    };
    Q_ENUM(Surface)

    explicit AppController(QObject *auth = nullptr, QObject *parent = nullptr);

    QString currentRoute() const;
    QString currentPage() const;
    Page page() const;
    QString currentModel() const;
    QString currentVersion() const;
    Surface surface() const;
    QString currentSurface() const;
    QString selectedModelKey() const;
    QString pendingRoute() const;
    QStringList routeHistory() const;
    QString headerTitle() const;
    QString appVersion() const;
    bool isReady() const;
    bool isAuthenticated() const;
    bool isAuthReady() const;
    bool canGoBack() const;
    bool canGoForward() const;
    bool sidebarCollapsed() const;
    bool mobileSidebarOpen() const;
    QString activeDialog() const;
    QVariantMap dialogData() const;
    bool isDialogOpen() const;
    int openDialogs() const;
    int windowWidth() const { return m_windowWidth; }
    int windowHeight() const { return m_windowHeight; }
    bool maintenanceMode() const;
    QString maintenanceMessage() const;
    QString maintenanceUntil() const;
    bool updateAvailable() const;
    QString updateVersion() const;
    QString updateUrl() const;
    bool isShuttingDown() const;
    bool isTenantValidated() const;
    QStringList allowedModelIds() const;
    double billingCreditsPerSecond() const;
    double billingHdMultiplier() const;
    Q_INVOKABLE bool isModelAllowed(const QString &modelId) const;
    // True only when the bootstrap carries a canonical product identity that
    // belongs to the requested product slot. A backend that silently falls back
    // to another product never validates.
    static bool bootstrapTenantMatches(const QString &requestedProductId,
                                       const QVariantMap &bootstrap);
    // The canonical product identity an accepted bootstrap reported. It is
    // empty when the bootstrap carries no usable product identity.
    static QString canonicalProductId(const QVariantMap &bootstrap);
    // The deep-link schemes a deployment answers to: the application scheme,
    // the configured product id and the canonical product of an accepted
    // bootstrap. Schemes that cannot be URI schemes are ignored.
    static QStringList deepLinkSchemesForBootstrap(const QString &configuredProductId,
                                                   const QVariantMap &bootstrap);

public slots:
    void setWindowWidth(int width);
    void setWindowHeight(int height);
    void setBillingRates(double creditsPerSecond, double hdMultiplier);
    void setCurrentRoute(const QString &route);
    void setCurrentPage(const QString &page);
    void setPage(Page page);
    void setCurrentModel(const QString &modelId);
    void setCurrentVersion(const QString &version);
    void setSurface(Surface surface);
    void setCurrentSurface(const QString &surface);
    void setSelectedModelKey(const QString &key);
    void navigateTo(const QString &route);
    void setCurrentRouteForced(const QString &route);
    void setCurrentPageForced(const QString &page);
    bool goBack();
    bool goForward();
    void goHome();
    void openModel(const QString &modelId);
    void openStudio();
    void openAccessKeys();
    void openUsage();
    void openBilling();
    void openAuth();

    void setSidebarCollapsed(bool collapsed);
    void toggleSidebar();
    void setMobileSidebarOpen(bool open);
    void toggleMobileSidebar();
    void openMobileSidebar();
    void closeMobileSidebar();

    void openDialog(const QString &id, const QVariantMap &data = {});
    void closeDialog(const QString &id = {});
    void closeAllDialogs();
    void requestEscape();

    void setMaintenance(bool active, const QString &message = {}, const QString &until = {});
    void setMaintenanceMode(bool active);
    void setMaintenanceMessage(const QString &message);
    void setMaintenanceUntil(const QString &until);
    void applyMaintenance(const QVariantMap &state);
    void setUpdateState(bool available, const QString &version = {}, const QString &url = {});
    void setUpdateAvailable(bool available);
    void applyUpdate(const QVariantMap &state);
    void clearUpdate();

    void handleDeepLink(const QString &url);
    // Single application-level payment-return entry point. Native platform
    // signals and parsed deep links both navigate before reaching BillingModel.
    void handlePaymentReturn(const QString &orderId, const QString &reference);
    // The schemes this build answers to: the native application scheme plus
    // the configured product id the backend uses for its browser return links.
    void setDeepLinkSchemes(const QStringList &schemes);
    QStringList deepLinkSchemes() const;
    void notify(const QString &message, const QString &type = QStringLiteral("info"));
    void setTenantValidated(bool validated);
    void setAllowedModelIds(const QStringList &modelIds);
    void applyAllowedModels(const QVariantMap &bootstrap);
    void prepareForShutdown();
    void quitApp();

signals:
    void currentRouteChanged();
    void currentPageChanged();
    void currentModelChanged();
    void currentVersionChanged();
    void currentSurfaceChanged();
    void selectedModelKeyChanged();
    void pendingRouteChanged();
    void navigated(const QString &route);
    void readyChanged();
    void authenticatedChanged();
    void authReadyChanged();
    void historyChanged();
    void sidebarCollapsedChanged();
    void mobileSidebarOpenChanged();
    void activeDialogChanged();
    void dialogDataChanged();
    void dialogOpenChanged();
    void openDialogsChanged();
    void windowGeometryChanged();
    void dialogEscapeRequested(const QString &id);
    void dialogClosed(const QString &id);
    void escapeRequested();
    void maintenanceModeChanged();
    void maintenanceMessageChanged();
    void maintenanceUntilChanged();
    void maintenanceChanged();
    void updateAvailableChanged();
    void updateVersionChanged();
    void updateUrlChanged();
    void updateChanged();
    void notification(const QString &message, const QString &type);
    void paymentReturnRequested(const QString &orderId, const QString &reference);
    void quitRequested();
    void shutdownRequested();
    void shuttingDownChanged();
    void tenantValidatedChanged();
    void allowedModelIdsChanged();
    void billingRatesChanged();

private slots:
    void syncAuthentication();
    void handleSignedIn();
    void handleSignedOut();
    void markReady();

private:
    struct DialogEntry
    {
        QString id;
        QVariantMap data;
    };

    struct NavigationLocation
    {
        QString route = QStringLiteral("/");
        Page page = Page::Home;
        QString model;
        QString version;
        Surface surface = Surface::Realtime;
        Surface modelSurface = Surface::Realtime;

        bool operator==(const NavigationLocation &) const = default;
    };

    enum class HistoryMode {
        None,
        Push,
        Replace
    };

    static QString canonicalRoute(const QString &route, const QString &currentModel = {});
    static QString pageForRoute(const QString &route);
    static Page pageTypeForRoute(const QString &route);
    static QString modelForRoute(const QString &route);
    static QString surfaceName(Surface surface);
    static std::optional<Surface> surfaceFromName(const QString &name);
    static QString modelKeyForLocation(const NavigationLocation &location);
    static bool routeRequiresAuthentication(const QString &route);
    static bool booleanProperty(const QObject *object, const char *name, bool fallback = false);
    NavigationLocation authLocation() const;
    bool locationRequiresAuthentication(const NavigationLocation &location) const;
    bool isVersionAllowed(const QString &versionId) const;
    QString allowedVersionForFamily(const QString &familyId, Surface surface) const;
    void connectAuthSignal(const char *signature, const char *slot);
    NavigationLocation locationForRoute(const QString &route) const;
    NavigationLocation currentLocation() const;
    NavigationLocation pendingOrDefaultLocation() const;
    void activateLocation(NavigationLocation location, HistoryMode historyMode,
                          bool respectAuthentication);
    void setPendingLocation(const NavigationLocation &location);
    void clearPendingLocation();
    void updateHistory(const NavigationLocation &location, HistoryMode mode);
    void emitLocationChanged(const NavigationLocation &previous);
    void emitHistoryChanged();
    void emitDialogChanged();
    QString pendingOrDefaultRoute() const;

    QPointer<QObject> m_auth;
    QString m_currentRoute = QStringLiteral("/");
    QString m_currentPage = QStringLiteral("home");
    QString m_currentModel;
    QString m_currentVersion;
    Surface m_currentSurface = Surface::Realtime;
    Surface m_modelSurface = Surface::Realtime;
    std::optional<NavigationLocation> m_pendingLocation;
    QList<NavigationLocation> m_history{NavigationLocation{}};
    qsizetype m_historyIndex = 0;
    bool m_ready = false;
    bool m_authenticated = false;
    bool m_authReady = false;
    bool m_verificationMode = false;
    bool m_sidebarCollapsed = false;
    bool m_mobileSidebarOpen = false;
    QList<DialogEntry> m_dialogStack;
    bool m_maintenanceMode = false;
    QString m_maintenanceMessage;
    QString m_maintenanceUntil;
    bool m_updateAvailable = false;
    QString m_updateVersion;
    QString m_updateUrl;
    bool m_shuttingDown = false;
    bool m_tenantValidated = false;
    double m_billingCreditsPerSecond = 0.0;
    double m_billingHdMultiplier = 0.0;
    QStringList m_allowedModelIds;
    QStringList m_deepLinkSchemes{QStringLiteral("omegamorph")};
    int m_windowWidth = 0;
    int m_windowHeight = 0;
};
