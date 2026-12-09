#include "AppController.h"
#include "DeviceIdentity.h"
#include "PlatformServices.h"
#include "models/ModelRegistry.h"
#include "services/ApiClient.h"

#include <QDateTime>
#include <QMetaObject>
#include <QMetaType>
#include <QSettings>
#include <QUrl>
#include <QUrlQuery>

#include <algorithm>
#include <cmath>
#include <utility>

#ifndef OMEGAMORPH_API_BASE_URL
#define OMEGAMORPH_API_BASE_URL ""
#endif
#ifndef OMEGAMORPH_UPDATE_HOSTS
#define OMEGAMORPH_UPDATE_HOSTS ""
#endif

namespace {
constexpr qsizetype kHistoryLimit = 50;
constexpr qsizetype kDialogIdLimit = 80;
constexpr qsizetype kOrderIdLimit = 160;
constexpr qsizetype kDeepLinkLimit = 4096;

using Surface = AppController::Surface;

struct ModelSelection
{
    QString family;
    QString version;
    Surface surface = Surface::Realtime;
};

bool isGenerationSurface(Surface surface)
{
    return surface == Surface::Realtime || surface == Surface::Batch;
}

ModelSurface registrySurface(Surface surface)
{
    return surface == Surface::Batch ? ModelSurface::Batch : ModelSurface::Realtime;
}

Surface navigationSurface(ModelSurface surface)
{
    return surface == ModelSurface::Batch ? Surface::Batch : Surface::Realtime;
}

const ModelFamilyDefinition *modelFamily(QString value)
{
    value = value.trimmed().toLower();
    if (value.startsWith(QStringLiteral("/models/")))
        value = value.mid(QStringLiteral("/models/").size());
    else if (value.startsWith(QLatin1Char('/')))
        value.removeFirst();
    if (value == QLatin1String("model"))
        value = QStringLiteral("lucy");
    else if (value == QLatin1String("restyle"))
        value = QStringLiteral("lucy-restyle");
    else if (value == QLatin1String("vton") || value == QLatin1String("tryon")
             || value == QLatin1String("try-on"))
        value = QStringLiteral("lucy-vton");
    return ModelRegistry::family(value);
}

std::optional<ModelSelection> resolveModelSelection(const QString &input,
                                                    Surface requestedSurface = Surface::Realtime)
{
    QString value = input.trimmed().toLower();
    if (value.isEmpty())
        return std::nullopt;

    Surface selectedSurface = isGenerationSurface(requestedSurface) ? requestedSurface : Surface::Realtime;
    QString modelId = value;
    if (value.contains(QLatin1Char('|'))) {
        const ModelVersion *keyVersion = ModelRegistry::versionFromKey(value);
        if (!keyVersion)
            return std::nullopt;
        modelId = keyVersion->id;
        selectedSurface = navigationSurface(keyVersion->surface);
    }

    const ModelFamilyDefinition *family = modelFamily(modelId);
    if (family) {
        const ModelVersion *defaultVersion = ModelRegistry::defaultVersion(
            family->family, registrySurface(selectedSurface));
        if (!defaultVersion)
            return std::nullopt;
        return ModelSelection{family->id, defaultVersion->id, selectedSurface};
    }

    modelId = ModelRegistry::normalizeModelId(modelId);
    family = ModelRegistry::familyForModel(modelId);
    if (!family)
        return std::nullopt;
    const ModelVersion *selectedVersion = ModelRegistry::version(modelId, registrySurface(selectedSurface));
    if (!selectedVersion)
        return std::nullopt;
    return ModelSelection{family->id, selectedVersion->id, selectedSurface};
}

std::optional<ModelSelection> resolveVersionSelection(const QString &familyId, const QString &input,
                                                      Surface requestedSurface)
{
    if (const auto selection = resolveModelSelection(input, requestedSurface)) {
        return selection->family == familyId ? selection : std::nullopt;
    }

    const ModelFamilyDefinition *family = ModelRegistry::family(familyId);
    if (!family)
        return std::nullopt;
    const QString value = input.trimmed().toLower();
    const auto versions = ModelRegistry::versionsFor(family->family, registrySurface(requestedSurface));
    for (const ModelVersion *version : versions) {
        if (version->versionLabel.trimmed().compare(value, Qt::CaseInsensitive) == 0
            || (!value.isEmpty() && version->id.endsWith(QLatin1Char('-') + value)))
            return ModelSelection{familyId, version->id, requestedSurface};
    }
    return std::nullopt;
}

QString queryValue(const QUrlQuery &query, const QStringList &names)
{
    for (const QString &name : names) {
        if (query.hasQueryItem(name))
            return query.queryItemValue(name).trimmed();
    }
    return {};
}

QString validatedUpdateUrl(const QString &raw)
{
    const QUrl candidate = PlatformServices::validatedExternalUrl(raw);
    if (candidate.isEmpty())
        return {};

    QStringList trustedHosts;
    const QUrl apiOrigin(QStringLiteral(OMEGAMORPH_API_BASE_URL), QUrl::StrictMode);
    if (!apiOrigin.host().isEmpty())
        trustedHosts.append(apiOrigin.host());
    const QString configuredHosts = QStringLiteral(OMEGAMORPH_UPDATE_HOSTS);
    const QStringList entries = configuredHosts.split(QLatin1Char(','), Qt::SkipEmptyParts);
    for (const QString &entry : entries)
        trustedHosts.append(entry.trimmed());
    if (!PlatformServices::isHostAllowed(candidate, trustedHosts))
        return {};
    return candidate.toString(QUrl::FullyEncoded);
}

bool variantBool(const QVariant &value)
{
    if (value.metaType().id() == QMetaType::QString) {
        const QString text = value.toString().trimmed();
        return text.compare(QStringLiteral("true"), Qt::CaseInsensitive) == 0
            || text == QLatin1String("1")
            || text.compare(QStringLiteral("yes"), Qt::CaseInsensitive) == 0;
    }
    return value.toBool();
}

QString variantText(const QVariant &value)
{
    if (value.metaType().id() == QMetaType::QDateTime)
        return value.toDateTime().toUTC().toString(Qt::ISODateWithMs);
    return value.toString().trimmed();
}

bool validOrderId(const QString &orderId)
{
    if (orderId.isEmpty() || orderId.size() > kOrderIdLimit)
        return false;
    return std::all_of(orderId.cbegin(), orderId.cend(), [](const QChar character) {
        return character.isLetterOrNumber()
            || character == QLatin1Char('-')
            || character == QLatin1Char('_')
            || character == QLatin1Char('.')
            || character == QLatin1Char(':');
    });
}
}

AppController::AppController(QObject *auth, QObject *parent)
    : QObject(parent)
    , m_auth(auth)
{
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    // The key belongs to the application scope on every platform. Without
    // this, the value could be read from and shared with the organization
    // scope of another installation.
    settings.setFallbacksEnabled(false);
    m_sidebarCollapsed = settings.value(QStringLiteral("ui/sidebarCollapsed"), false).toBool();
    m_authenticated = booleanProperty(m_auth, "authenticated",
                                      booleanProperty(m_auth, "isAuthenticated", false));
    m_authReady = m_auth ? booleanProperty(m_auth, "ready",
                                          booleanProperty(m_auth, "isReady", false))
                         : true;

    connectAuthSignal("authenticatedChanged()", SLOT(syncAuthentication()));
    connectAuthSignal("authenticatedChanged(bool)", SLOT(syncAuthentication()));
    connectAuthSignal("readyChanged()", SLOT(syncAuthentication()));
    connectAuthSignal("readyChanged(bool)", SLOT(syncAuthentication()));
    connectAuthSignal("signedIn()", SLOT(handleSignedIn()));
    connectAuthSignal("loginSucceeded()", SLOT(handleSignedIn()));
    connectAuthSignal("signedOut()", SLOT(handleSignedOut()));
    connectAuthSignal("loggedOut()", SLOT(handleSignedOut()));
    connectAuthSignal("sessionExpired()", SLOT(handleSignedOut()));

    QMetaObject::invokeMethod(this, &AppController::markReady, Qt::QueuedConnection);
}

QString AppController::currentRoute() const
{
    return m_currentRoute;
}

QString AppController::currentPage() const
{
    return m_currentPage;
}

AppController::Page AppController::page() const
{
    return pageTypeForRoute(m_currentRoute);
}

QString AppController::currentModel() const
{
    return m_currentModel;
}

QString AppController::currentVersion() const
{
    return m_currentVersion;
}

AppController::Surface AppController::surface() const
{
    return m_currentSurface;
}

QString AppController::currentSurface() const
{
    return surfaceName(m_currentSurface);
}

QString AppController::selectedModelKey() const
{
    return modelKeyForLocation(currentLocation());
}

QString AppController::pendingRoute() const
{
    return m_pendingLocation ? m_pendingLocation->route : QString();
}

QStringList AppController::routeHistory() const
{
    QStringList routes;
    routes.reserve(m_history.size());
    for (const NavigationLocation &entry : m_history)
        routes.push_back(entry.route);
    return routes;
}

QString AppController::headerTitle() const
{
    if (m_currentRoute == QLatin1String("/models/lucy"))
        return tr("Lucy");
    if (m_currentRoute == QLatin1String("/models/lucy-restyle"))
        return tr("Lucy Restyle");
    if (m_currentRoute == QLatin1String("/models/lucy-vton"))
        return tr("Lucy Try-On");
    if (m_currentRoute == QLatin1String("/studio"))
        return tr("Preset Studio");
    if (m_currentRoute == QLatin1String("/api-keys"))
        return tr("Access Keys");
    if (m_currentRoute == QLatin1String("/usage"))
        return tr("Usage");
    if (m_currentRoute == QLatin1String("/billing"))
        return tr("Billing");
    if (m_currentRoute == QLatin1String("/auth"))
        return tr("Account");
    return tr("Home");
}

QString AppController::appVersion() const
{
    return DeviceIdentity::appVersion();
}

bool AppController::isReady() const
{
    return m_ready;
}

bool AppController::isAuthenticated() const
{
    return m_authenticated;
}

bool AppController::isAuthReady() const
{
    return m_authReady;
}

bool AppController::canGoBack() const
{
    return m_historyIndex > 0;
}

bool AppController::canGoForward() const
{
    return m_historyIndex >= 0 && m_historyIndex + 1 < m_history.size();
}

bool AppController::sidebarCollapsed() const
{
    return m_sidebarCollapsed;
}

bool AppController::mobileSidebarOpen() const
{
    return m_mobileSidebarOpen;
}

QString AppController::activeDialog() const
{
    return m_dialogStack.isEmpty() ? QString() : m_dialogStack.constLast().id;
}

QVariantMap AppController::dialogData() const
{
    return m_dialogStack.isEmpty() ? QVariantMap() : m_dialogStack.constLast().data;
}

bool AppController::isDialogOpen() const
{
    return !m_dialogStack.isEmpty();
}

int AppController::openDialogs() const
{
    return static_cast<int>(m_dialogStack.size());
}

bool AppController::maintenanceMode() const
{
    return m_maintenanceMode;
}

QString AppController::maintenanceMessage() const
{
    return m_maintenanceMessage;
}

QString AppController::maintenanceUntil() const
{
    return m_maintenanceUntil;
}

bool AppController::updateAvailable() const
{
    return m_updateAvailable;
}

QString AppController::updateVersion() const
{
    return m_updateVersion;
}

QString AppController::updateUrl() const
{
    return m_updateUrl;
}

bool AppController::isShuttingDown() const
{
    return m_shuttingDown;
}

bool AppController::isTenantValidated() const
{
    return m_tenantValidated;
}

QStringList AppController::allowedModelIds() const
{
    return m_allowedModelIds;
}

void AppController::setWindowWidth(int width)
{
    const int normalized = width > 0 ? width : 0;
    if (m_windowWidth == normalized)
        return;
    m_windowWidth = normalized;
    emit windowGeometryChanged();
}

void AppController::setWindowHeight(int height)
{
    const int normalized = height > 0 ? height : 0;
    if (m_windowHeight == normalized)
        return;
    m_windowHeight = normalized;
    emit windowGeometryChanged();
}

double AppController::billingCreditsPerSecond() const
{
    return m_billingCreditsPerSecond;
}

double AppController::billingHdMultiplier() const
{
    return m_billingHdMultiplier;
}

void AppController::setBillingRates(double creditsPerSecond, double hdMultiplier)
{
    if (!std::isfinite(creditsPerSecond) || creditsPerSecond <= 0.0
        || !std::isfinite(hdMultiplier) || hdMultiplier <= 0.0)
        return;
    if (qFuzzyCompare(m_billingCreditsPerSecond, creditsPerSecond)
        && qFuzzyCompare(m_billingHdMultiplier, hdMultiplier))
        return;
    m_billingCreditsPerSecond = creditsPerSecond;
    m_billingHdMultiplier = hdMultiplier;
    emit billingRatesChanged();
}

bool AppController::bootstrapTenantMatches(const QString &requestedProductId,
                                           const QVariantMap &bootstrap)
{
    const QVariant reported = bootstrap.value(QStringLiteral("product"));
    if (reported.metaType().id() != QMetaType::QString)
        return false;
    const QString canonical = reported.toString().trimmed();
    if (canonical.isEmpty())
        return false;
    return ApiClient::productIdentityMatches(requestedProductId, canonical);
}

QString AppController::canonicalProductId(const QVariantMap &bootstrap)
{
    const QVariant reported = bootstrap.value(QStringLiteral("product"));
    if (reported.metaType().id() != QMetaType::QString)
        return {};
    return reported.toString().trimmed().toLower();
}

QStringList AppController::deepLinkSchemesForBootstrap(const QString &configuredProductId,
                                                       const QVariantMap &bootstrap)
{
    QStringList schemes{QStringLiteral("omegamorph")};
    const QString configured = configuredProductId.trimmed().toLower();
    if (!configured.isEmpty())
        schemes.append(configured);
    const QString canonical = canonicalProductId(bootstrap);
    if (!canonical.isEmpty())
        schemes.append(canonical);
    // Identifiers that cannot be URI schemes never produce a usable deep
    // link; they are dropped instead of weakening the scheme validation.
    return PlatformServices::normalizedDeepLinkSchemes(schemes);
}

void AppController::setCurrentRoute(const QString &route)
{
    navigateTo(route);
}

void AppController::setCurrentPage(const QString &page)
{
    navigateTo(page);
}

void AppController::setPage(Page page)
{
    switch (page) {
    case Page::Home:
        goHome();
        return;
    case Page::Model:
        openModel(m_currentModel.isEmpty() ? QStringLiteral("lucy") : m_currentModel);
        return;
    case Page::Studio:
        openStudio();
        return;
    case Page::AccessKeys:
        openAccessKeys();
        return;
    case Page::Usage:
        openUsage();
        return;
    case Page::Billing:
        openBilling();
        return;
    case Page::Auth:
        openAuth();
        return;
    }
    notify(tr("The requested page is not available."), QStringLiteral("warning"));
}

void AppController::setCurrentModel(const QString &modelId)
{
    openModel(modelId);
}

void AppController::setCurrentVersion(const QString &version)
{
    if (m_shuttingDown)
        return;
    if (m_currentPage != QLatin1String("model")) {
        navigateTo(version);
        return;
    }
    const auto selection = resolveVersionSelection(m_currentModel, version, m_modelSurface);
    if (!selection) {
        notify(tr("The requested model version is not available."), QStringLiteral("warning"));
        return;
    }
    if (!isVersionAllowed(selection->version)
        && !allowedVersionForFamily(m_currentModel, m_modelSurface).isEmpty()) {
        notify(tr("The selected model version is not available for this deployment."),
               QStringLiteral("warning"));
        return;
    }
    NavigationLocation target = currentLocation();
    target.version = selection->version;
    target.modelSurface = selection->surface;
    if (version.contains(QLatin1Char('|')))
        target.surface = selection->surface;
    activateLocation(target, HistoryMode::Push, true);
}

void AppController::setSurface(Surface surface)
{
    if (m_shuttingDown)
        return;
    if (m_currentPage != QLatin1String("model") || surfaceName(surface).isEmpty()) {
        notify(tr("Select a model before choosing its surface."), QStringLiteral("warning"));
        return;
    }
    NavigationLocation target = currentLocation();
    if (isGenerationSurface(surface)) {
        const auto selection = resolveVersionSelection(m_currentModel, m_currentVersion, surface);
        if (!selection) {
            notify(tr("The requested model surface is not available."), QStringLiteral("warning"));
            return;
        }
        if (!isVersionAllowed(selection->version)
            && !allowedVersionForFamily(m_currentModel, surface).isEmpty()) {
            notify(tr("The selected model surface is not available for this deployment."),
                   QStringLiteral("warning"));
            return;
        }
        target.version = selection->version;
        target.modelSurface = surface;
    }
    target.surface = surface;
    activateLocation(target, HistoryMode::Push, true);
}

void AppController::setCurrentSurface(const QString &surface)
{
    const auto parsed = surfaceFromName(surface);
    if (!parsed) {
        notify(tr("The requested model surface is not available."), QStringLiteral("warning"));
        return;
    }
    setSurface(*parsed);
}

void AppController::setSelectedModelKey(const QString &key)
{
    if (!key.contains(QLatin1Char('|')) || !resolveModelSelection(key)) {
        notify(tr("The requested model version is not available."), QStringLiteral("warning"));
        return;
    }
    const auto selection = resolveModelSelection(key);
    if (selection && !isVersionAllowed(selection->version)
        && !allowedVersionForFamily(selection->family, selection->surface).isEmpty()) {
        notify(tr("The selected model version is not available for this deployment."),
               QStringLiteral("warning"));
        return;
    }
    navigateTo(key);
}

void AppController::navigateTo(const QString &route)
{
    if (m_shuttingDown)
        return;
    NavigationLocation target = locationForRoute(route);
    if (target.route.isEmpty()) {
        notify(tr("The requested page is not available."), QStringLiteral("warning"));
        return;
    }
    activateLocation(target, HistoryMode::Push, true);
}

void AppController::setCurrentRouteForced(const QString &route)
{
    m_verificationMode = true;
    NavigationLocation target = locationForRoute(route);
    if (!target.route.isEmpty())
        activateLocation(target, HistoryMode::Push, false);
}

void AppController::setCurrentPageForced(const QString &page)
{
    setCurrentRouteForced(page);
}

bool AppController::goBack()
{
    if (!canGoBack() || m_shuttingDown)
        return false;
    const NavigationLocation target = m_history.at(m_historyIndex - 1);
    if (locationRequiresAuthentication(target)) {
        // The visited entry stays in the history. The account route is shown and
        // the protected destination is restored once the session is signed in.
        setPendingLocation(target);
        activateLocation(authLocation(), HistoryMode::None, false);
        return currentLocation().route == QLatin1String("/auth");
    }
    --m_historyIndex;
    activateLocation(target, HistoryMode::None, true);
    return currentLocation() == target;
}

bool AppController::goForward()
{
    if (!canGoForward() || m_shuttingDown)
        return false;
    const NavigationLocation target = m_history.at(m_historyIndex + 1);
    if (locationRequiresAuthentication(target)) {
        setPendingLocation(target);
        activateLocation(authLocation(), HistoryMode::None, false);
        return currentLocation().route == QLatin1String("/auth");
    }
    ++m_historyIndex;
    activateLocation(target, HistoryMode::None, true);
    return currentLocation() == target;
}

void AppController::goHome()
{
    navigateTo(QStringLiteral("/"));
}

void AppController::openModel(const QString &modelId)
{
    navigateTo(modelId);
}

void AppController::openStudio()
{
    navigateTo(QStringLiteral("/studio"));
}

void AppController::openAccessKeys()
{
    navigateTo(QStringLiteral("/api-keys"));
}

void AppController::openUsage()
{
    navigateTo(QStringLiteral("/usage"));
}

void AppController::openBilling()
{
    navigateTo(QStringLiteral("/billing"));
}

void AppController::openAuth()
{
    navigateTo(QStringLiteral("/auth"));
}

void AppController::setSidebarCollapsed(bool collapsed)
{
    if (m_sidebarCollapsed == collapsed)
        return;
    m_sidebarCollapsed = collapsed;
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.setFallbacksEnabled(false);
    settings.setValue(QStringLiteral("ui/sidebarCollapsed"), collapsed);
    emit sidebarCollapsedChanged();
}

void AppController::toggleSidebar()
{
    setSidebarCollapsed(!m_sidebarCollapsed);
}

void AppController::setMobileSidebarOpen(bool open)
{
    if (m_mobileSidebarOpen == open)
        return;
    m_mobileSidebarOpen = open;
    emit mobileSidebarOpenChanged();
}

void AppController::toggleMobileSidebar()
{
    setMobileSidebarOpen(!m_mobileSidebarOpen);
}

void AppController::openMobileSidebar()
{
    setMobileSidebarOpen(true);
}

void AppController::closeMobileSidebar()
{
    setMobileSidebarOpen(false);
}

void AppController::openDialog(const QString &id, const QVariantMap &data)
{
    const QString normalized = id.trimmed();
    if (m_shuttingDown || normalized.isEmpty() || normalized.size() > kDialogIdLimit)
        return;
    for (qsizetype index = 0; index < m_dialogStack.size(); ++index) {
        if (m_dialogStack.at(index).id == normalized)
            m_dialogStack.removeAt(index);
    }
    m_dialogStack.push_back({normalized, data});
    emitDialogChanged();
}

void AppController::closeDialog(const QString &id)
{
    if (m_dialogStack.isEmpty())
        return;
    const QString normalized = id.trimmed();
    QString closedId;
    if (normalized.isEmpty()) {
        closedId = m_dialogStack.constLast().id;
        m_dialogStack.removeLast();
    } else {
        for (qsizetype index = m_dialogStack.size() - 1; index >= 0; --index) {
            if (m_dialogStack.at(index).id == normalized) {
                closedId = normalized;
                m_dialogStack.removeAt(index);
                break;
            }
        }
    }
    if (closedId.isEmpty())
        return;
    emitDialogChanged();
    emit dialogClosed(closedId);
}

void AppController::closeAllDialogs()
{
    if (m_dialogStack.isEmpty())
        return;
    const QStringList closed = [&] {
        QStringList ids;
        ids.reserve(m_dialogStack.size());
        for (const DialogEntry &entry : std::as_const(m_dialogStack))
            ids.push_back(entry.id);
        return ids;
    }();
    m_dialogStack.clear();
    emitDialogChanged();
    for (const QString &id : closed)
        emit dialogClosed(id);
}

void AppController::requestEscape()
{
    if (!m_dialogStack.isEmpty()) {
        const QString id = activeDialog();
        emit dialogEscapeRequested(id);
        static const QStringList mandatoryDialogs = {
            QStringLiteral("deepfake-disclosure"),
            QStringLiteral("watermark-disclosure"),
            QStringLiteral("idle-disconnect"),
            QStringLiteral("contact"),
            QStringLiteral("enterprise")
        };
        if (mandatoryDialogs.contains(id))
            return;
        closeDialog(id);
        return;
    }
    if (m_mobileSidebarOpen) {
        closeMobileSidebar();
        return;
    }
    emit escapeRequested();
}

void AppController::setMaintenance(bool active, const QString &message, const QString &until)
{
    const QString nextMessage = active
        ? (message.trimmed().isEmpty()
               ? tr("OmegaMorph is temporarily unavailable. Please try again later.")
               : message.trimmed())
        : QString();
    const QString nextUntil = active ? until.trimmed() : QString();
    bool changed = false;
    if (m_maintenanceMode != active) {
        m_maintenanceMode = active;
        changed = true;
        emit maintenanceModeChanged();
    }
    if (m_maintenanceMessage != nextMessage) {
        m_maintenanceMessage = nextMessage;
        changed = true;
        emit maintenanceMessageChanged();
    }
    if (m_maintenanceUntil != nextUntil) {
        m_maintenanceUntil = nextUntil;
        changed = true;
        emit maintenanceUntilChanged();
    }
    if (changed)
        emit maintenanceChanged();
}

void AppController::setMaintenanceMode(bool active)
{
    setMaintenance(active, active ? m_maintenanceMessage : QString(),
                   active ? m_maintenanceUntil : QString());
}

void AppController::setMaintenanceMessage(const QString &message)
{
    setMaintenance(m_maintenanceMode, message, m_maintenanceUntil);
}

void AppController::setMaintenanceUntil(const QString &until)
{
    setMaintenance(m_maintenanceMode, m_maintenanceMessage, until);
}

void AppController::applyMaintenance(const QVariantMap &state)
{
    QVariantMap values = state;
    const QVariant nested = state.value(QStringLiteral("maintenance"));
    if (nested.metaType().id() == QMetaType::QVariantMap)
        values = nested.toMap();
    const bool active = values.contains(QStringLiteral("active"))
        ? variantBool(values.value(QStringLiteral("active")))
        : values.contains(QStringLiteral("enabled"))
            ? variantBool(values.value(QStringLiteral("enabled")))
            : values.contains(QStringLiteral("maintenance_mode"))
                ? variantBool(values.value(QStringLiteral("maintenance_mode")))
                : variantBool(values.value(QStringLiteral("maintenance")));
    const QString message = variantText(values.value(QStringLiteral("message"),
        values.value(QStringLiteral("maintenance_message"))));
    const QString until = variantText(values.value(QStringLiteral("until"),
        values.value(QStringLiteral("maintenance_until"))));
    setMaintenance(active, message, until);
}

void AppController::setUpdateState(bool available, const QString &version, const QString &url)
{
    const QString nextVersion = available ? version.trimmed() : QString();
    const QString requestedUrl = available ? url.trimmed() : QString();
    const QString nextUrl = requestedUrl.isEmpty() ? QString() : validatedUpdateUrl(requestedUrl);
    if (!requestedUrl.isEmpty() && nextUrl.isEmpty())
        notify(tr("Ignored an update download address from an untrusted origin."), QStringLiteral("warning"));
    bool changed = false;
    if (m_updateAvailable != available) {
        m_updateAvailable = available;
        changed = true;
        emit updateAvailableChanged();
    }
    if (m_updateVersion != nextVersion) {
        m_updateVersion = nextVersion;
        changed = true;
        emit updateVersionChanged();
    }
    if (m_updateUrl != nextUrl) {
        m_updateUrl = nextUrl;
        changed = true;
        emit updateUrlChanged();
    }
    if (changed)
        emit updateChanged();
}

void AppController::setUpdateAvailable(bool available)
{
    setUpdateState(available, m_updateVersion, m_updateUrl);
}

void AppController::applyUpdate(const QVariantMap &state)
{
    const bool available = state.contains(QStringLiteral("available"))
        ? variantBool(state.value(QStringLiteral("available")))
        : variantBool(state.value(QStringLiteral("update_available")));
    const QString version = variantText(state.value(QStringLiteral("version"),
        state.value(QStringLiteral("latest_version"))));
    const QString url = variantText(state.value(QStringLiteral("url"),
        state.value(QStringLiteral("download_url"))));
    setUpdateState(available, version, url);
}

void AppController::clearUpdate()
{
    setUpdateState(false);
}

void AppController::setTenantValidated(bool validated)
{
    if (m_tenantValidated == validated)
        return;
    m_tenantValidated = validated;
    emit tenantValidatedChanged();
}

void AppController::setAllowedModelIds(const QStringList &modelIds)
{
    QStringList normalized;
    for (const QString &modelId : modelIds) {
        const QString id = ModelRegistry::normalizeModelId(modelId.trimmed());
        if (!id.isEmpty() && !normalized.contains(id))
            normalized.append(id);
    }
    if (normalized == m_allowedModelIds)
        return;
    m_allowedModelIds = normalized;
    emit allowedModelIdsChanged();
}

void AppController::applyAllowedModels(const QVariantMap &bootstrap)
{
    setAllowedModelIds(ModelRegistry::allowedModelIds(bootstrap));
}

void AppController::handleDeepLink(const QString &url)
{
    const QString raw = url.trimmed();
    if (m_shuttingDown)
        return;
    if (raw.size() > kDeepLinkLimit) {
        notify(tr("Ignored a link from an unrecognized origin."), QStringLiteral("warning"));
        return;
    }

    // Both payment return forms are validated once, in the platform layer, so
    // the native link and the browser return link the backend builds share
    // exactly the same rules.
    const QVariantMap payment = PlatformServices::parseDeepLink(raw, m_deepLinkSchemes);
    if (payment.value(QStringLiteral("valid"), false).toBool()) {
        handlePaymentReturn(payment.value(QStringLiteral("orderId")).toString(),
                            payment.value(QStringLiteral("reference")).toString());
        return;
    }

    const QUrl link(raw);
    if (!link.isValid()
        || link.scheme().compare(QStringLiteral("omegamorph"), Qt::CaseInsensitive) != 0
        || !link.userInfo().isEmpty() || link.port() != -1) {
        notify(tr("Ignored a link from an unrecognized origin."), QStringLiteral("warning"));
        return;
    }

    const QString host = link.host().toLower();
    const QString path = link.path();
    if (host == QLatin1String("payments")) {
        // The browser return form did not pass the shared validation.
        notify(tr("The payment return link is incomplete."), QStringLiteral("warning"));
        return;
    }
    const bool paymentLink = host == QLatin1String("payment")
        || (host.isEmpty() && (path.startsWith(QStringLiteral("/payment/"))
                              || path.startsWith(QStringLiteral("payment/"))));
    if (paymentLink) {
        QString paymentPath = path;
        if (host == QLatin1String("payment")) {
            paymentPath = QStringLiteral("/payment");
            if (!path.startsWith(QLatin1Char('/')))
                paymentPath += QLatin1Char('/');
            paymentPath += path;
        }
        if (!paymentPath.startsWith(QLatin1Char('/')))
            paymentPath.prepend(QLatin1Char('/'));
        while (paymentPath.size() > 1 && paymentPath.endsWith(QLatin1Char('/')))
            paymentPath.chop(1);
        const QString prefix = QStringLiteral("/payment/");
        const QString orderId = paymentPath.startsWith(prefix) ? paymentPath.mid(prefix.size()) : QString();
        if (!validOrderId(orderId)) {
            notify(tr("The payment return link is incomplete."), QStringLiteral("warning"));
            return;
        }
        handlePaymentReturn(orderId, QString());
        return;
    }

    QString destination = path;
    if (!host.isEmpty()) {
        if (host == QLatin1String("model")) {
            QString modelPath = path;
            while (modelPath.size() > 1 && modelPath.endsWith(QLatin1Char('/')))
                modelPath.chop(1);
            if (modelPath.size() < 2 || !modelPath.startsWith(QLatin1Char('/'))
                || modelPath.mid(1).contains(QLatin1Char('/'))) {
                notify(tr("The link does not identify a supported page."), QStringLiteral("warning"));
                return;
            }
            destination = QStringLiteral("/models/") + modelPath.mid(1);
        } else if (host == QLatin1String("home")) {
            destination = QStringLiteral("/");
        } else {
            destination = QLatin1Char('/') + host + path;
        }
    }
    if (link.hasQuery())
        destination += QLatin1Char('?') + link.query(QUrl::FullyEncoded);
    const NavigationLocation target = locationForRoute(destination);
    if (target.route.isEmpty()) {
        notify(tr("The link does not identify a supported page."), QStringLiteral("warning"));
        return;
    }
    activateLocation(target, HistoryMode::Push, true);
}

void AppController::handlePaymentReturn(const QString &orderId, const QString &reference)
{
    if (m_shuttingDown)
        return;
    if (!validOrderId(orderId)) {
        notify(tr("The payment return link is incomplete."), QStringLiteral("warning"));
        return;
    }
    openBilling();
    if (m_shuttingDown)
        return;
    emit paymentReturnRequested(orderId, reference);
}

void AppController::setDeepLinkSchemes(const QStringList &schemes)
{
    m_deepLinkSchemes = PlatformServices::normalizedDeepLinkSchemes(schemes);
}

QStringList AppController::deepLinkSchemes() const
{
    return m_deepLinkSchemes;
}

void AppController::notify(const QString &message, const QString &type)
{
    if (message.trimmed().isEmpty())
        return;
    emit notification(message, type.isEmpty() ? QStringLiteral("info") : type);
}

void AppController::prepareForShutdown()
{
    if (m_shuttingDown)
        return;
    m_shuttingDown = true;
    closeAllDialogs();
    closeMobileSidebar();
    emit shuttingDownChanged();
    emit shutdownRequested();
}

void AppController::quitApp()
{
    emit quitRequested();
}

void AppController::syncAuthentication()
{
    const bool authenticated = booleanProperty(m_auth, "authenticated",
        booleanProperty(m_auth, "isAuthenticated", false));
    const bool authReady = m_auth ? booleanProperty(m_auth, "ready",
        booleanProperty(m_auth, "isReady", m_authReady)) : true;
    const bool wasAuthenticated = m_authenticated;
    const bool wasAuthReady = m_authReady;
    m_authenticated = authenticated;
    m_authReady = authReady;
    if (wasAuthenticated != authenticated)
        emit authenticatedChanged();
    if (wasAuthReady != authReady)
        emit authReadyChanged();

    if (!authenticated && routeRequiresAuthentication(m_currentRoute) && !m_verificationMode) {
        setPendingLocation(currentLocation());
        activateLocation(authLocation(), HistoryMode::Replace, false);
    } else if (authenticated && !wasAuthenticated) {
        if (m_currentRoute == QLatin1String("/auth")) {
            const NavigationLocation target = pendingOrDefaultLocation();
            clearPendingLocation();
            activateLocation(target, HistoryMode::Replace, false);
        } else {
            clearPendingLocation();
        }
    }
}

void AppController::handleSignedIn()
{
    syncAuthentication();
}

void AppController::handleSignedOut()
{
    syncAuthentication();
    closeAllDialogs();
    closeMobileSidebar();
}

void AppController::markReady()
{
    if (m_ready)
        return;
    syncAuthentication();
    m_ready = true;
    emit readyChanged();
}

QString AppController::canonicalRoute(const QString &route, const QString &currentModel)
{
    QString value = route.trimmed();
    if (value.isEmpty() || value == QLatin1String("home") || value == QLatin1String("/"))
        return QStringLiteral("/");
    for (const QChar character : std::as_const(value)) {
        if (character.unicode() < 32 || character.unicode() == 127)
            return {};
    }
    const QUrl parsed(value);
    if (parsed.isValid() && (!parsed.scheme().isEmpty() || !parsed.host().isEmpty()))
        return {};

    value = value.section(QLatin1Char('?'), 0, 0).section(QLatin1Char('#'), 0, 0);
    if (!value.startsWith(QLatin1Char('/')))
        value.prepend(QLatin1Char('/'));
    while (value.size() > 1 && value.endsWith(QLatin1Char('/')))
        value.chop(1);
    if (value == QLatin1String("/"))
        return value;
    if (value.contains(QStringLiteral(".."), Qt::CaseSensitive))
        return {};

    const QString alias = value.toLower();
    if (alias == QLatin1String("/lucy") || alias == QLatin1String("/model")
        || alias == QLatin1String("/models/lucy"))
        return QStringLiteral("/models/lucy");
    if (alias == QLatin1String("/restyle") || alias == QLatin1String("/lucy-restyle")
        || alias == QLatin1String("/models/lucy-restyle"))
        return QStringLiteral("/models/lucy-restyle");
    if (alias == QLatin1String("/vton") || alias == QLatin1String("/tryon")
        || alias == QLatin1String("/try-on") || alias == QLatin1String("/lucy-vton")
        || alias == QLatin1String("/models/lucy-vton"))
        return QStringLiteral("/models/lucy-vton");
    if (alias == QLatin1String("/model-workspace")) {
        const QString model = currentModel.isEmpty() ? QStringLiteral("lucy") : currentModel;
        return canonicalRoute(model);
    }
    if (alias == QLatin1String("/studio") || alias == QLatin1String("/presets")
        || alias == QLatin1String("/preset-library"))
        return QStringLiteral("/studio");
    if (alias == QLatin1String("/keys") || alias == QLatin1String("/accesskeys")
        || alias == QLatin1String("/access-keys") || alias == QLatin1String("/api-keys"))
        return QStringLiteral("/api-keys");
    if (alias == QLatin1String("/usage"))
        return QStringLiteral("/usage");
    if (alias == QLatin1String("/billing") || alias == QLatin1String("/credits"))
        return QStringLiteral("/billing");
    if (alias == QLatin1String("/auth") || alias == QLatin1String("/login")
        || alias == QLatin1String("/sign-in"))
        return QStringLiteral("/auth");

    QString modelValue = alias;
    if (modelValue.startsWith(QStringLiteral("/models/")))
        modelValue = modelValue.mid(QStringLiteral("/models/").size());
    else if (modelValue.startsWith(QLatin1Char('/')))
        modelValue.removeFirst();
    if (!modelValue.contains(QLatin1Char('/'))) {
        if (const auto selection = resolveModelSelection(modelValue))
            return QStringLiteral("/models/") + selection->family;
    }
    return {};
}

QString AppController::pageForRoute(const QString &route)
{
    if (route.startsWith(QStringLiteral("/models/")))
        return QStringLiteral("model");
    if (route == QLatin1String("/studio"))
        return QStringLiteral("studio");
    if (route == QLatin1String("/api-keys"))
        return QStringLiteral("access-keys");
    if (route == QLatin1String("/usage"))
        return QStringLiteral("usage");
    if (route == QLatin1String("/billing"))
        return QStringLiteral("billing");
    if (route == QLatin1String("/auth"))
        return QStringLiteral("auth");
    return QStringLiteral("home");
}

QString AppController::modelForRoute(const QString &route)
{
    if (!route.startsWith(QStringLiteral("/models/")))
        return {};
    return route.mid(QStringLiteral("/models/").size());
}

AppController::Page AppController::pageTypeForRoute(const QString &route)
{
    if (route.startsWith(QStringLiteral("/models/")))
        return Page::Model;
    if (route == QLatin1String("/studio"))
        return Page::Studio;
    if (route == QLatin1String("/api-keys"))
        return Page::AccessKeys;
    if (route == QLatin1String("/usage"))
        return Page::Usage;
    if (route == QLatin1String("/billing"))
        return Page::Billing;
    if (route == QLatin1String("/auth"))
        return Page::Auth;
    return Page::Home;
}

QString AppController::surfaceName(Surface surface)
{
    switch (surface) {
    case Surface::Realtime:
        return QStringLiteral("realtime");
    case Surface::Batch:
        return QStringLiteral("batch");
    case Surface::Api:
        return QStringLiteral("api");
    case Surface::About:
        return QStringLiteral("about");
    }
    return {};
}

std::optional<AppController::Surface> AppController::surfaceFromName(const QString &name)
{
    const QString value = name.trimmed().toLower();
    if (value == QLatin1String("realtime"))
        return Surface::Realtime;
    if (value == QLatin1String("batch"))
        return Surface::Batch;
    if (value == QLatin1String("api"))
        return Surface::Api;
    if (value == QLatin1String("about"))
        return Surface::About;
    return std::nullopt;
}

QString AppController::modelKeyForLocation(const NavigationLocation &location)
{
    if (location.model.isEmpty() || location.version.isEmpty())
        return {};
    return location.version + QLatin1Char('|') + surfaceName(location.modelSurface);
}

bool AppController::routeRequiresAuthentication(const QString &route)
{
    return route == QLatin1String("/studio") || route == QLatin1String("/api-keys")
        || route == QLatin1String("/usage") || route == QLatin1String("/billing");
}

AppController::NavigationLocation AppController::authLocation() const
{
    NavigationLocation location;
    location.route = QStringLiteral("/auth");
    location.page = Page::Auth;
    return location;
}

bool AppController::locationRequiresAuthentication(const NavigationLocation &location) const
{
    if (m_verificationMode || m_authenticated)
        return false;
    return routeRequiresAuthentication(location.route);
}

bool AppController::isVersionAllowed(const QString &versionId) const
{
    if (m_allowedModelIds.isEmpty())
        return true;
    const QString id = ModelRegistry::normalizeModelId(versionId.trimmed());
    if (id.isEmpty())
        return false;
    return m_allowedModelIds.contains(id);
}

QString AppController::allowedVersionForFamily(const QString &familyId, Surface surface) const
{
    if (m_allowedModelIds.isEmpty())
        return {};
    const auto allowed = ModelRegistry::allowedVersions(m_allowedModelIds, registrySurface(surface));
    for (const ModelVersion *version : allowed) {
        const ModelFamilyDefinition *family = ModelRegistry::familyForModel(version->id);
        if (family && family->id == familyId)
            return version->id;
    }
    return {};
}

bool AppController::isModelAllowed(const QString &modelId) const
{
    if (m_allowedModelIds.isEmpty())
        return true;
    const QString value = modelId.trimmed();
    if (value.isEmpty())
        return false;
    if (isVersionAllowed(value))
        return true;
    const ModelFamilyDefinition *family = modelFamily(value);
    if (!family)
        return false;
    for (const ModelVersion *version : ModelRegistry::allowedVersions(m_allowedModelIds)) {
        if (version->family == family->family)
            return true;
    }
    return false;
}

bool AppController::booleanProperty(const QObject *object, const char *name, bool fallback)
{
    if (!object)
        return fallback;
    const QVariant value = object->property(name);
    return value.isValid() ? value.toBool() : fallback;
}

void AppController::connectAuthSignal(const char *signature, const char *slot)
{
    if (!m_auth)
        return;
    const QByteArray signalName = QMetaObject::normalizedSignature(signature);
    const QByteArray slotName = QMetaObject::normalizedSignature(slot);
    if (m_auth->metaObject()->indexOfSignal(signalName.constData()) < 0)
        return;
    const QByteArray signalReference = QByteArrayLiteral("2") + signalName;
    const QByteArray slotReference = slotName;
    QObject::connect(m_auth.data(), signalReference.constData(), this, slotReference.constData(),
                     Qt::UniqueConnection);
}

AppController::NavigationLocation AppController::locationForRoute(const QString &route) const
{
    NavigationLocation location;
    location.route = canonicalRoute(route, m_currentModel);
    if (location.route.isEmpty())
        return location;
    location.page = pageTypeForRoute(location.route);
    if (location.page != Page::Model)
        return location;

    location.model = modelForRoute(location.route);
    auto selection = resolveModelSelection(location.model);
    if (!selection) {
        location.route.clear();
        return location;
    }

    QString rawValue = route.trimmed().section(QLatin1Char('?'), 0, 0).section(QLatin1Char('#'), 0, 0);
    if (rawValue.startsWith(QStringLiteral("/models/")))
        rawValue = rawValue.mid(QStringLiteral("/models/").size());
    else if (rawValue.startsWith(QLatin1Char('/')))
        rawValue.removeFirst();
    if (!rawValue.contains(QLatin1Char('/')) && !rawValue.isEmpty()) {
        if (const auto rawSelection = resolveModelSelection(rawValue)) {
            if (rawSelection->family != location.model) {
                location.route.clear();
                return location;
            }
            selection = rawSelection;
        }
    }

    const QUrlQuery query(QUrl(route.trimmed()));
    const QString requestedVersion = queryValue(query, {
        QStringLiteral("modelKey"), QStringLiteral("model_key"),
        QStringLiteral("model"), QStringLiteral("version")
    });
    if (!requestedVersion.isEmpty()) {
        selection = resolveVersionSelection(location.model, requestedVersion, selection->surface);
        if (!selection) {
            location.route.clear();
            return location;
        }
    }

    const auto tab = surfaceFromName(queryValue(query, {QStringLiteral("tab")}));
    const auto requestedSurface = surfaceFromName(queryValue(query, {QStringLiteral("surface")}));
    Surface generationSurface = selection->surface;
    if (tab && isGenerationSurface(*tab))
        generationSurface = *tab;
    else if (requestedSurface && isGenerationSurface(*requestedSurface))
        generationSurface = *requestedSurface;

    selection = resolveVersionSelection(location.model, selection->version, generationSurface);
    if (!selection) {
        location.route.clear();
        return location;
    }
    location.version = selection->version;
    location.modelSurface = generationSurface;
    location.surface = tab ? *tab : generationSurface;
    if (!isVersionAllowed(location.version)) {
        const QString replacement = allowedVersionForFamily(location.model, generationSurface);
        if (!replacement.isEmpty())
            location.version = replacement;
    }
    return location;
}

AppController::NavigationLocation AppController::currentLocation() const
{
    return {
        m_currentRoute,
        pageTypeForRoute(m_currentRoute),
        m_currentModel,
        m_currentVersion,
        m_currentSurface,
        m_modelSurface
    };
}

AppController::NavigationLocation AppController::pendingOrDefaultLocation() const
{
    return m_pendingLocation.value_or(NavigationLocation{});
}

void AppController::activateLocation(NavigationLocation location, HistoryMode historyMode,
                                     bool respectAuthentication)
{
    if (location.route.isEmpty() || m_shuttingDown)
        return;
    if (respectAuthentication && !m_verificationMode) {
        if (!m_authenticated && routeRequiresAuthentication(location.route)) {
            setPendingLocation(location);
            location = authLocation();
        }
    }
    if (location.page == Page::Model && !isVersionAllowed(location.version)) {
        // A deployment may offer only part of a model family. The family stays
        // reachable, but the offered version is the one the server accepts.
        const QString replacement = allowedVersionForFamily(location.model, location.modelSurface);
        if (!replacement.isEmpty())
            location.version = replacement;
    }
    closeMobileSidebar();

    const NavigationLocation previous = currentLocation();
    if (previous != location) {
        m_currentRoute = location.route;
        m_currentPage = pageForRoute(location.route);
        m_currentModel = location.model;
        m_currentVersion = location.version;
        m_currentSurface = location.surface;
        m_modelSurface = location.modelSurface;
        emitLocationChanged(previous);
    }
    updateHistory(location, historyMode);
    emitHistoryChanged();
}

void AppController::setPendingLocation(const NavigationLocation &location)
{
    const QString previousRoute = pendingRoute();
    if (m_pendingLocation && *m_pendingLocation == location)
        return;
    m_pendingLocation = location;
    if (previousRoute != location.route)
        emit pendingRouteChanged();
}

void AppController::clearPendingLocation()
{
    if (!m_pendingLocation)
        return;
    m_pendingLocation.reset();
    emit pendingRouteChanged();
}

void AppController::updateHistory(const NavigationLocation &location, HistoryMode mode)
{
    if (m_history.isEmpty()) {
        m_history.push_back(location);
        m_historyIndex = 0;
        return;
    }
    if (m_historyIndex < 0 || m_historyIndex >= m_history.size())
        m_historyIndex = m_history.size() - 1;

    if (mode == HistoryMode::Push && m_history.at(m_historyIndex) == location)
        return;
    if (mode == HistoryMode::Push || mode == HistoryMode::Replace) {
        while (m_history.size() - 1 > m_historyIndex)
            m_history.removeLast();
    }
    if (mode == HistoryMode::Push) {
        m_history.push_back(location);
        m_historyIndex = m_history.size() - 1;
    } else {
        m_history[m_historyIndex] = location;
    }
    if (mode == HistoryMode::None) {
        while (m_historyIndex + 1 < m_history.size()
               && m_history.at(m_historyIndex + 1) == location)
            m_history.removeAt(m_historyIndex + 1);
    }
    if (mode != HistoryMode::Push) {
        while (m_historyIndex > 0 && m_history.at(m_historyIndex - 1) == location) {
            m_history.removeAt(m_historyIndex);
            --m_historyIndex;
        }
    }
    while (m_history.size() > kHistoryLimit) {
        m_history.removeFirst();
        --m_historyIndex;
    }
    if (m_historyIndex < 0)
        m_historyIndex = 0;
}

void AppController::emitLocationChanged(const NavigationLocation &previous)
{
    const NavigationLocation current = currentLocation();
    if (current.route != previous.route)
        emit currentRouteChanged();
    if (current.page != previous.page)
        emit currentPageChanged();
    if (current.model != previous.model)
        emit currentModelChanged();
    if (current.version != previous.version)
        emit currentVersionChanged();
    if (current.surface != previous.surface)
        emit currentSurfaceChanged();
    if (modelKeyForLocation(current) != modelKeyForLocation(previous))
        emit selectedModelKeyChanged();
    emit navigated(current.route);
}

void AppController::emitHistoryChanged()
{
    emit historyChanged();
}

void AppController::emitDialogChanged()
{
    emit activeDialogChanged();
    emit dialogDataChanged();
    emit dialogOpenChanged();
    emit openDialogsChanged();
}

QString AppController::pendingOrDefaultRoute() const
{
    return m_pendingLocation ? m_pendingLocation->route : QStringLiteral("/");
}
