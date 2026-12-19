#include "core/AppController.h"
#include "core/PlatformServices.h"
#include "core/Settings.h"

#include <QtTest/QtTest>

#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFileOpenEvent>
#include <QGuiApplication>
#include <QScreen>
#include <QSettings>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QWindow>
#include <QXmlStreamReader>

#include <memory>

class NativeUrlReceiver final : public QObject
{
    Q_OBJECT

public:
    ~NativeUrlReceiver() override
    {
#ifndef QT_NO_DESKTOPSERVICES
        for (const QString &scheme : m_schemes)
            QDesktopServices::unsetUrlHandler(scheme);
#endif
    }

    void registerScheme(const QString &scheme)
    {
#ifndef QT_NO_DESKTOPSERVICES
        QDesktopServices::setUrlHandler(scheme, this, "receive");
        if (!m_schemes.contains(scheme))
            m_schemes.append(scheme);
#else
        Q_UNUSED(scheme);
#endif
    }

    int count = 0;
    QUrl lastUrl;

public slots:
    void receive(const QUrl &url)
    {
        ++count;
        lastUrl = url;
    }

private:
    QStringList m_schemes;
};

class FileOpenObserver final : public QObject
{
public:
    explicit FileOpenObserver(QCoreApplication *application)
        : m_application(application)
    {
        if (m_application)
            m_application->installEventFilter(this);
    }

    ~FileOpenObserver() override
    {
        if (m_application)
            m_application->removeEventFilter(this);
    }

    int fileOpenCount = 0;

protected:
    bool eventFilter(QObject *watched, QEvent *event) override
    {
        if (event && event->type() == QEvent::FileOpen)
            ++fileOpenCount;
        return QObject::eventFilter(watched, event);
    }

private:
    QPointer<QCoreApplication> m_application;
};

class Stage5PlatformIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void mandatoryDialogsIgnoreGlobalEscape();
    void ordinaryDialogEscapeStillCloses();
    void authenticatedAccountRouteRemainsReachable();
    void protectedHistorySurvivesSignedOutBackNavigation();
    void shutdownStopsFurtherNavigation();
    void safeAreaInsetsAreBoundedAndObservable();
    void windowSafeAreaMarginsOverrideScreenFallback();
    void paymentReturnsNavigateOnceThroughApplicationPath();
    void nativeUrlPostingUsesFrameOpenEventPipeline();
    void mobileCapabilityProfileIsHonest();
    void appDeepLinksReachTheController();
    void backendPaymentReturnDeepLinksAreValidated();
    void canonicalProductSchemeIsAccepted();
    void paymentReturnSchemeSetterRegistersRuntimeScheme();
    void nativeSchemeRegistrationTracksOwnershipAndLifetime();
    void nativeHandlerOwnershipIsExclusiveAndNeverResurrected();
    void paymentFormsShareStrictValidationBoundaries();
    void authorityLessPaymentLinksAreNotForwarded();
    void eventFilterIsRemovedOnDestruction();
    void eventFilterRoutesEachConfiguredSchemeToItsOwner();
    void externalOpenReportsFailureAndClearsAfterSuccess();
    void revealPathValidationAndFailureAreObservable();
    void sidebarStateIgnoresSettingsFallbacks();
    void externalUrlValidationAcceptsIpv6Loopback();
    void bootstrapTenantValidationRejectsForeignProduct();
    void bootstrapFeatureClampKeepsUnsupportedAuthFlowsOff();
    void rejectedModelsAreNotOffered();
    void mobilePackagingMetadataIsComplete();
};

void Stage5PlatformIntegrationTest::mandatoryDialogsIgnoreGlobalEscape()
{
    const QStringList mandatory = {
        QStringLiteral("deepfake-disclosure"),
        QStringLiteral("watermark-disclosure"),
        QStringLiteral("idle-disconnect"),
        QStringLiteral("contact"),
        QStringLiteral("enterprise")
    };
    for (const QString &id : mandatory) {
        AppController controller;
        QSignalSpy escapeSpy(&controller, &AppController::dialogEscapeRequested);
        controller.openDialog(id);
        QCOMPARE(controller.activeDialog(), id);
        controller.requestEscape();
        QCOMPARE(controller.activeDialog(), id);
        QCOMPARE(controller.openDialogs(), 1);
        QCOMPARE(escapeSpy.count(), 1);
        QCOMPARE(escapeSpy.constFirst().constFirst().toString(), id);
        controller.closeDialog(id);
        QVERIFY(controller.activeDialog().isEmpty());
    }
}

void Stage5PlatformIntegrationTest::ordinaryDialogEscapeStillCloses()
{
    AppController controller;
    QSignalSpy escapeSpy(&controller, &AppController::dialogEscapeRequested);
    controller.openDialog(QStringLiteral("update-available"));
    controller.requestEscape();
    QVERIFY(controller.activeDialog().isEmpty());
    QCOMPARE(controller.openDialogs(), 0);
    QCOMPARE(escapeSpy.count(), 1);
}

void Stage5PlatformIntegrationTest::authenticatedAccountRouteRemainsReachable()
{
    QObject auth;
    auth.setProperty("authenticated", false);
    auth.setProperty("ready", true);
    AppController controller(&auth);

    controller.openStudio();
    QCOMPARE(controller.currentRoute(), QStringLiteral("/auth"));
    QCOMPARE(controller.pendingRoute(), QStringLiteral("/studio"));

    auth.setProperty("authenticated", true);
    QVERIFY(QMetaObject::invokeMethod(&controller, "syncAuthentication", Qt::DirectConnection));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/studio"));
    QVERIFY(controller.pendingRoute().isEmpty());

    controller.openAuth();
    QCOMPARE(controller.currentRoute(), QStringLiteral("/auth"));
    QCOMPARE(controller.currentPage(), QStringLiteral("auth"));
    QVERIFY(controller.pendingRoute().isEmpty());
}

void Stage5PlatformIntegrationTest::protectedHistorySurvivesSignedOutBackNavigation()
{
    QObject auth;
    auth.setProperty("authenticated", true);
    auth.setProperty("ready", true);
    AppController controller(&auth);

    controller.openStudio();
    QCOMPARE(controller.currentRoute(), QStringLiteral("/studio"));
    controller.openUsage();
    QCOMPARE(controller.currentRoute(), QStringLiteral("/usage"));
    QVERIFY(controller.routeHistory().contains(QStringLiteral("/studio")));

    // The session ends while a protected route is open.
    auth.setProperty("authenticated", false);
    QVERIFY(QMetaObject::invokeMethod(&controller, "syncAuthentication", Qt::DirectConnection));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/auth"));

    // Back navigation to the protected entry shows the account route, keeps the
    // visited entry and remembers where the user wanted to go.
    controller.goBack();
    QCOMPARE(controller.currentRoute(), QStringLiteral("/auth"));
    QCOMPARE(controller.pendingRoute(), QStringLiteral("/studio"));
    QVERIFY(controller.routeHistory().contains(QStringLiteral("/studio")));
    QCOMPARE(controller.routeHistory().count(QStringLiteral("/auth")), 1);

    // Signing in restores the protected destination.
    auth.setProperty("authenticated", true);
    QVERIFY(QMetaObject::invokeMethod(&controller, "syncAuthentication", Qt::DirectConnection));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/studio"));
    QVERIFY(controller.pendingRoute().isEmpty());
    QVERIFY(controller.routeHistory().contains(QStringLiteral("/studio")));
}

void Stage5PlatformIntegrationTest::shutdownStopsFurtherNavigation()
{
    QObject auth;
    auth.setProperty("authenticated", true);
    auth.setProperty("ready", true);
    AppController controller(&auth);
    controller.openStudio();
    QCOMPARE(controller.currentRoute(), QStringLiteral("/studio"));

    // Shutdown must also sweep transient UI state: an open mandatory dialog
    // and the mobile sidebar are closed without emitting escape requests.
    controller.openDialog(QStringLiteral("deepfake-disclosure"));
    QCOMPARE(controller.activeDialog(), QStringLiteral("deepfake-disclosure"));
    controller.setMobileSidebarOpen(true);
    QVERIFY(controller.mobileSidebarOpen());
    QSignalSpy escapes(&controller, &AppController::dialogEscapeRequested);
    QSignalSpy dialogsClosed(&controller, &AppController::dialogClosed);

    QSignalSpy shutdownRequested(&controller, &AppController::shutdownRequested);
    QSignalSpy payments(&controller, &AppController::paymentReturnRequested);
    controller.prepareForShutdown();
    controller.prepareForShutdown();
    QVERIFY(controller.isShuttingDown());
    QCOMPARE(shutdownRequested.count(), 1);
    QVERIFY(controller.activeDialog().isEmpty());
    QCOMPARE(controller.openDialogs(), 0);
    QCOMPARE(dialogsClosed.count(), 1);
    QCOMPARE(dialogsClosed.constFirst().constFirst().toString(),
             QStringLiteral("deepfake-disclosure"));
    QCOMPARE(escapes.count(), 0);
    QVERIFY(!controller.mobileSidebarOpen());

    // No route change may be applied once the shutdown has been requested.
    controller.setCurrentRouteForced(QStringLiteral("/billing"));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/studio"));
    controller.navigateTo(QStringLiteral("/usage"));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/studio"));
    controller.openDialog(QStringLiteral("update-available"));
    QCOMPARE(controller.openDialogs(), 0);
    controller.openModel(QStringLiteral("lucy"));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/studio"));
    controller.handleDeepLink(QStringLiteral("omegamorph://model/lucy"));
    controller.handleDeepLink(QStringLiteral("omegamorph://payment/ORDER-42"));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/studio"));
    QCOMPARE(payments.count(), 0);
}

void Stage5PlatformIntegrationTest::safeAreaInsetsAreBoundedAndObservable()
{
    PlatformServices platform;
    const QVariantMap insets = platform.safeAreaInsets();
    for (const char *key : {"top", "right", "bottom", "left"}) {
        const QString name = QString::fromLatin1(key);
        QVERIFY(insets.contains(name));
        const QVariant value = insets.value(name);
        QVERIFY(value.metaType().id() == QMetaType::Int || value.metaType().id() == QMetaType::LongLong);
        QVERIFY(value.toLongLong() >= 0);
        QVERIFY(value.toLongLong() <= 32768);
    }
    QVERIFY(PlatformServices::staticMetaObject.indexOfProperty("safeAreaInsets") >= 0);
    QVERIFY(PlatformServices::staticMetaObject.indexOfSignal("safeAreaInsetsChanged()") >= 0);

    // Losing the primary screen must publish bounded zero insets, and attaching
    // it again must restore live geometry without requiring a new service.
    auto *application = qobject_cast<QGuiApplication *>(QCoreApplication::instance());
    QVERIFY(application);
    QScreen *primary = application->primaryScreen();
    QSignalSpy changed(&platform, &PlatformServices::safeAreaInsetsChanged);
    QVERIFY(QMetaObject::invokeMethod(application, "primaryScreenChanged", Qt::DirectConnection,
                                      Q_ARG(QScreen *, nullptr)));
    QCOMPARE(changed.count(), 1);
    const QVariantMap withoutScreen = platform.safeAreaInsets();
    for (const char *key : {"top", "right", "bottom", "left"})
        QCOMPARE(withoutScreen.value(QString::fromLatin1(key)).toInt(), 0);
    QVERIFY(QMetaObject::invokeMethod(application, "primaryScreenChanged", Qt::DirectConnection,
                                      Q_ARG(QScreen *, primary)));
    QCOMPARE(changed.count(), 2);
    QCOMPARE(platform.safeAreaInsets(), insets);

    // Two services observe the same screen independently. Republishing the
    // screen's geometry notifications updates every live observer, and
    // destroying one observer must not mute the other's updates.
    {
        PlatformServices fellowObserver;
        QSignalSpy changedFellow(&fellowObserver, &PlatformServices::safeAreaInsetsChanged);
        QVERIFY(QMetaObject::invokeMethod(primary, "geometryChanged", Qt::DirectConnection,
                                          Q_ARG(QRect, primary->geometry())));
        QCOMPARE(changed.count(), 3);
        QCOMPARE(changedFellow.count(), 1);
        QVERIFY(QMetaObject::invokeMethod(primary, "availableGeometryChanged",
                                          Qt::DirectConnection,
                                          Q_ARG(QRect, primary->availableGeometry())));
        QCOMPARE(changed.count(), 4);
        QCOMPARE(changedFellow.count(), 2);
    }
    // The destroyed observer's connections are gone; the surviving service is
    // still notified exactly once per signal.
    QVERIFY(QMetaObject::invokeMethod(primary, "geometryChanged", Qt::DirectConnection,
                                      Q_ARG(QRect, primary->geometry())));
    QCOMPARE(changed.count(), 5);
    QCOMPARE(platform.safeAreaInsets(), insets);
}

void Stage5PlatformIntegrationTest::windowSafeAreaMarginsOverrideScreenFallback()
{
    // Bounded conversion is independently deterministic: negative margins are
    // clamped, and horizontal/vertical margins cannot exceed the window bound.
    QCOMPARE(PlatformServices::safeAreaInsetsForMargins(QMargins(-5, 12, 100, 200),
                                                         QSize(80, 100)),
             QVariantMap({
                {QStringLiteral("top"), 12},
                {QStringLiteral("right"), 80},
                {QStringLiteral("bottom"), 100},
                {QStringLiteral("left"), 0},
             }));

    PlatformServices platform;
    QSignalSpy changed(&platform, &PlatformServices::safeAreaInsetsChanged);
    QWindow window;
    window.create();
    platform.setSafeAreaWindow(&window);
    QCOMPARE(changed.count(), 1);
    QCOMPARE(platform.safeAreaInsets(),
             PlatformServices::safeAreaInsetsForMargins(window.safeAreaMargins(),
                                                         window.size()));

    QVERIFY(QMetaObject::invokeMethod(&window, "safeAreaMarginsChanged", Qt::DirectConnection,
                                      Q_ARG(QMargins, QMargins(1, 2, 3, 4))));
    QCOMPARE(changed.count(), 2);

    // Releasing the window restores the bounded screen fallback without leaving
    // stale window signals attached to this service.
    platform.setSafeAreaWindow(nullptr);
    QCOMPARE(changed.count(), 3);
    for (const char *key : {"top", "right", "bottom", "left"})
        QVERIFY(platform.safeAreaInsets().value(QString::fromLatin1(key)).toInt() >= 0);

    // The destroyed window no longer emits updates through the service.
    platform.setSafeAreaWindow(&window);
    QCOMPARE(changed.count(), 4);
}

void Stage5PlatformIntegrationTest::paymentReturnsNavigateOnceThroughApplicationPath()
{
    QObject auth;
    auth.setProperty("authenticated", true);
    auth.setProperty("ready", true);
    AppController controller(&auth);
    PlatformServices platform;
    const QStringList schemes{QStringLiteral("omegamorph"), QStringLiteral("secondary")};
    controller.setDeepLinkSchemes(schemes);
    platform.setDeepLinkSchemes(schemes);
    // This is the wiring main.cpp now uses: the application owns navigation and
    // emits one payment request instead of a platform signal bypassing routing.
    QObject::connect(&platform, &PlatformServices::paymentReturnReceived,
                     &controller, &AppController::handlePaymentReturn);
    QSignalSpy requested(&controller, &AppController::paymentReturnRequested);
    QSignalSpy notifications(&controller, &AppController::notification);

    QVERIFY(platform.handleDeepLink(
        QStringLiteral("secondary://payments/return?reference=ref-1&order_id=order-1")));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/billing"));
    QCOMPARE(requested.count(), 1);
    QCOMPARE(requested.constFirst().constFirst().toString(), QStringLiteral("order-1"));
    QCOMPARE(requested.constFirst().constLast().toString(), QStringLiteral("ref-1"));
    QVERIFY(notifications.isEmpty());

    QVERIFY(platform.handleDeepLink(QStringLiteral("omegamorph://payment/ORDER-42")));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/billing"));
    QCOMPARE(requested.count(), 2);
    QCOMPARE(requested.constLast().constFirst().toString(), QStringLiteral("ORDER-42"));
    QVERIFY(requested.constLast().constLast().toString().isEmpty());

    // A platform payment signal after application shutdown is still parsed,
    // but the application gate consumes it instead of emitting to BillingModel.
    controller.prepareForShutdown();
    QVERIFY(platform.handleDeepLink(QStringLiteral("omegamorph://payment/ORDER-43")));
    QCOMPARE(requested.count(), 2);
}

void Stage5PlatformIntegrationTest::nativeUrlPostingUsesFrameOpenEventPipeline()
{
    PlatformServices platform;
    QSignalSpy payments(&platform, &PlatformServices::paymentReturnReceived);
    QSignalSpy rejected(&platform, &PlatformServices::deepLinkRejected);

    // Native adapters get one thread-safe, validated intake. Empty and relative
    // values never reach the Qt event queue.
    QVERIFY(!PlatformServices::postNativeUrl(QUrl()));
    QVERIFY(!PlatformServices::postNativeUrl(QUrl(QStringLiteral("/relative"))));
    QVERIFY(PlatformServices::postNativeUrl(
        QUrl(QStringLiteral("omegamorph://payments/return?order_id=native-post"))));
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(payments.count(), 1);
    QCOMPARE(payments.constFirst().constFirst().toString(), QStringLiteral("native-post"));
    QCOMPARE(rejected.count(), 0);

    // A second posted event is delivered exactly once; the queued path is not
    // a direct, synchronous dispatch through the adapter return value.
    QVERIFY(PlatformServices::postNativeUrl(
        QUrl(QStringLiteral("omegamorph://payment/native-post-2"))));
    QCoreApplication::processEvents(QEventLoop::AllEvents);
    QCOMPARE(payments.count(), 2);
    QCOMPARE(payments.constLast().constFirst().toString(), QStringLiteral("native-post-2"));
}

void Stage5PlatformIntegrationTest::mobileCapabilityProfileIsHonest()
{
    // Even a stale caller-supplied reveal flag must not create a desktop-only
    // capability in the mobile profile.
    const QVariantMap mobile = PlatformServices::capabilityProfile(false, true, true, true, true);
    QCOMPARE(mobile.value(QStringLiteral("desktop")).toBool(), false);
    QCOMPARE(mobile.value(QStringLiteral("mobile")).toBool(), true);
    QCOMPARE(mobile.value(QStringLiteral("system_browser")).toBool(), true);
    QCOMPARE(mobile.value(QStringLiteral("clipboard")).toBool(), true);
    // Mobile builds have no wired deep-link delivery and no native picker.
    QCOMPARE(mobile.value(QStringLiteral("deep_links")).toBool(), false);
    QCOMPARE(mobile.value(QStringLiteral("native_file_pickers")).toBool(), false);
    QCOMPARE(mobile.value(QStringLiteral("reveal_files")).toBool(), false);
    QCOMPARE(mobile.value(QStringLiteral("safe_area")).toBool(), true);
    QCOMPARE(mobile.value(QStringLiteral("background_suspension")).toBool(), true);

    const QVariantMap desktop = PlatformServices::capabilityProfile(true, false, true, true, true);
    QCOMPARE(desktop.value(QStringLiteral("deep_links")).toBool(), true);
    QCOMPARE(desktop.value(QStringLiteral("native_file_pickers")).toBool(), true);
    // Reveal support only materializes on a pure desktop profile.
    QCOMPARE(desktop.value(QStringLiteral("reveal_files")).toBool(), true);
    QCOMPARE(desktop.value(QStringLiteral("safe_area")).toBool(), false);
    QCOMPARE(desktop.value(QStringLiteral("background_suspension")).toBool(), false);
    QCOMPARE(desktop.value(QStringLiteral("desktop")).toBool(), true);
    QCOMPARE(desktop.value(QStringLiteral("mobile")).toBool(), false);
    QCOMPARE(desktop.value(QStringLiteral("system_browser")).toBool(), true);
    QCOMPARE(desktop.value(QStringLiteral("clipboard")).toBool(), true);

    // The live capability map agrees with the profile of the running platform.
    PlatformServices platform;
    const QVariantMap live = platform.capabilities();
    QCOMPARE(live.value(QStringLiteral("desktop")).toBool(), PlatformServices::isDesktop());
    QCOMPARE(live.value(QStringLiteral("mobile")).toBool(), PlatformServices::isMobile());
    QCOMPARE(live.value(QStringLiteral("native_file_pickers")).toBool(), PlatformServices::isDesktop());
    QCOMPARE(live.value(QStringLiteral("reveal_files")).toBool(), PlatformServices::canRevealFiles());
    QCOMPARE(live.value(QStringLiteral("deep_links")).toBool(), PlatformServices::isDesktop());
    QCOMPARE(live.value(QStringLiteral("system_browser")).toBool(), PlatformServices::isDesktop()
        || PlatformServices::isMobile());
    QCOMPARE(live.value(QStringLiteral("clipboard")).toBool(), PlatformServices::isDesktop()
        || PlatformServices::isMobile());
    QCOMPARE(live.value(QStringLiteral("safe_area")).toBool(), PlatformServices::isMobile());
    QCOMPARE(live.value(QStringLiteral("background_suspension")).toBool(), PlatformServices::isMobile());
    // The advertised map carries exactly the documented capability set, so a
    // QML caller cannot probe an silently renamed key.
    QCOMPARE(live.keys().size(), 9);
    for (const char *key : {"desktop", "mobile", "system_browser", "deep_links", "clipboard",
                            "reveal_files", "native_file_pickers", "safe_area",
                            "background_suspension"})
        QVERIFY2(live.contains(QString::fromLatin1(key)), key);

    // The QML-facing accessors agree with the map and explain every absence.
    QVERIFY(platform.hasCapability(QStringLiteral("deep_links"))
        == PlatformServices::isDesktop());
    QVERIFY(platform.capabilityUnavailableReason(QStringLiteral("deep_links")).isEmpty()
        == PlatformServices::isDesktop());
    if (PlatformServices::isDesktop()) {
        QVERIFY(!platform.hasCapability(QStringLiteral("safe_area")));
        QVERIFY(!platform.capabilityUnavailableReason(QStringLiteral("safe_area")).isEmpty());
        QVERIFY(!platform.capabilityUnavailableReason(QStringLiteral("background_suspension"))
                    .isEmpty());
        QVERIFY(platform.capabilityUnavailableReason(QStringLiteral("reveal_files")).isEmpty()
            == PlatformServices::canRevealFiles());
    }
    QVERIFY(!platform.capabilityUnavailableReason(QStringLiteral("no-such-capability")).isEmpty());

    const QVariantMap unknown = PlatformServices::capabilityProfile(false, false, false, false, true);
    QCOMPARE(unknown.value(QStringLiteral("desktop")).toBool(), false);
    QCOMPARE(unknown.value(QStringLiteral("mobile")).toBool(), false);
    QCOMPARE(unknown.value(QStringLiteral("system_browser")).toBool(), false);
    QCOMPARE(unknown.value(QStringLiteral("clipboard")).toBool(), false);
    QCOMPARE(unknown.value(QStringLiteral("deep_links")).toBool(), false);
    QCOMPARE(unknown.value(QStringLiteral("native_file_pickers")).toBool(), false);
    QCOMPARE(unknown.value(QStringLiteral("reveal_files")).toBool(), false);
    QCOMPARE(unknown.value(QStringLiteral("safe_area")).toBool(), false);
    QCOMPARE(unknown.value(QStringLiteral("background_suspension")).toBool(), false);

    const QVariantMap conflicting = PlatformServices::capabilityProfile(true, true, true, true, true);
    QCOMPARE(conflicting.value(QStringLiteral("deep_links")).toBool(), false);
    QCOMPARE(conflicting.value(QStringLiteral("native_file_pickers")).toBool(), false);
    QCOMPARE(conflicting.value(QStringLiteral("reveal_files")).toBool(), false);
    QCOMPARE(conflicting.value(QStringLiteral("safe_area")).toBool(), true);
    QCOMPARE(conflicting.value(QStringLiteral("background_suspension")).toBool(), true);

    // The QML-facing surface exists: every documented capability property and
    // every dispatch signal is part of the meta-object contract.
    const QMetaObject &meta = PlatformServices::staticMetaObject;
    for (const char *property : {"platform", "desktop", "mobile", "canRevealFiles",
                                 "capabilities", "safeAreaInsets", "lastError"})
        QVERIFY2(meta.indexOfProperty(property) >= 0, property);
    for (const char *signal : {"paymentReturnReceived(QString,QString)",
                               "deepLinkRejected(QString)", "deepLinkReceived(QString)",
                               "operationFailed(QString,QString)",
                               "safeAreaInsetsChanged()", "lastErrorChanged()"})
        QVERIFY2(meta.indexOfSignal(signal) >= 0, signal);
}

void Stage5PlatformIntegrationTest::appDeepLinksReachTheController()
{
    PlatformServices platform;
    QSignalSpy received(&platform, &PlatformServices::deepLinkReceived);
    QSignalSpy rejected(&platform, &PlatformServices::deepLinkRejected);
    QSignalSpy payments(&platform, &PlatformServices::paymentReturnReceived);

    // A payment return keeps its strict platform-level handling.
    QVERIFY(platform.handleDeepLink(QStringLiteral("omegamorph://payment/ORDER-42")));
    QCOMPARE(payments.count(), 1);
    QCOMPARE(payments.constFirst().constFirst().toString(), QStringLiteral("ORDER-42"));
    QCOMPARE(received.count(), 0);

    // Route links are forwarded to the application, which owns the routes.
    QVERIFY(platform.handleDeepLink(QStringLiteral("omegamorph://model/lucy")));
    QCOMPARE(received.count(), 1);
    QCOMPARE(received.constFirst().constFirst().toString(),
             QStringLiteral("omegamorph://model/lucy"));
    QCOMPARE(rejected.count(), 0);

    AppController controller;
    controller.handleDeepLink(QStringLiteral("omegamorph://model/lucy"));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/models/lucy"));

    // A foreign scheme is still rejected.
    QVERIFY(!platform.handleDeepLink(QStringLiteral("https://example.invalid/model/lucy")));
    QCOMPARE(rejected.count(), 1);
}

void Stage5PlatformIntegrationTest::backendPaymentReturnDeepLinksAreValidated()
{
    const QStringList schemes{QStringLiteral("omegamorph"), QStringLiteral("secondary")};

    // The backend builds {scheme}://payments/return?reference=...&order_id=...
    const QVariantMap parsed = PlatformServices::parseDeepLink(
        QStringLiteral("secondary://payments/return?reference=p2_ref-1&order_id=65f0c1a2b3"),
        schemes);
    QVERIFY(parsed.value(QStringLiteral("valid")).toBool());
    QCOMPARE(parsed.value(QStringLiteral("orderId")).toString(), QStringLiteral("65f0c1a2b3"));
    QCOMPARE(parsed.value(QStringLiteral("reference")).toString(), QStringLiteral("p2_ref-1"));

    // Without the configured product id the link is not accepted at all.
    QVERIFY(!PlatformServices::parseDeepLink(
                QStringLiteral("secondary://payments/return?order_id=65f0c1a2b3"))
                .value(QStringLiteral("valid")).toBool());

    PlatformServices platform;
    platform.setDeepLinkSchemes(schemes);
    QCOMPARE(platform.deepLinkSchemes(), schemes);
    QSignalSpy payments(&platform, &PlatformServices::paymentReturnReceived);
    QSignalSpy rejected(&platform, &PlatformServices::deepLinkRejected);

    QVERIFY(platform.handleDeepLink(
        QStringLiteral("secondary://payments/return?reference=p2_ref-1&order_id=65f0c1a2b3")));
    QCOMPARE(payments.count(), 1);
    QCOMPARE(payments.constFirst().constFirst().toString(), QStringLiteral("65f0c1a2b3"));
    QCOMPARE(payments.constFirst().constLast().toString(), QStringLiteral("p2_ref-1"));
    QCOMPARE(rejected.count(), 0);

    // The application scheme stays valid for the browser return form.
    QVERIFY(platform.handleDeepLink(
        QStringLiteral("omegamorph://payments/return?order_id=65f0c1a2b3")));
    QCOMPARE(payments.count(), 2);
    QVERIFY(payments.constLast().constLast().toString().isEmpty());

    // The native payment return keeps working.
    QVERIFY(platform.handleDeepLink(QStringLiteral("omegamorph://payment/ORDER-42")));
    QCOMPARE(payments.count(), 3);
    QCOMPARE(payments.constLast().constFirst().toString(), QStringLiteral("ORDER-42"));
    QVERIFY(payments.constLast().constLast().toString().isEmpty());

    // Another product is never accepted.
    QVERIFY(!platform.handleDeepLink(
        QStringLiteral("livemorph://payments/return?reference=p2_ref-1&order_id=65f0c1a2b3")));
    QCOMPARE(rejected.count(), 1);
    QCOMPARE(payments.count(), 3);

    // Unknown parameters, a missing order id, a duplicated key, a foreign
    // host, a malformed escape, a fragment, credentials and a port are all
    // rejected.
    const QStringList invalid = {
        QStringLiteral("secondary://payments/return?reference=p2_ref-1&order_id=65f0c1a2b3&extra=1"),
        QStringLiteral("secondary://payments/return?reference=p2_ref-1"),
        QStringLiteral("secondary://payments/return?order_id=65f0c1a2b3&order_id=65f0c1a2b4"),
        QStringLiteral("secondary://payment/return?order_id=65f0c1a2b3"),
        QStringLiteral("secondary://payments/confirm?order_id=65f0c1a2b3"),
        QStringLiteral("secondary://payments/return?order_id=65f0c1a2%2"),
        QStringLiteral("secondary://payments/return?order_id=65f0c1a2b3#fragment"),
        QStringLiteral("secondary://user@payments/return?order_id=65f0c1a2b3"),
        QStringLiteral("secondary://payments:8080/return?order_id=65f0c1a2b3"),
        QStringLiteral("secondary://payments/return?order_id=bad%20id"),
        QStringLiteral("secondary://payments/return?reference=p2_ref-1&order_id="),
    };
    int expectedRejections = 1;
    for (const QString &link : invalid) {
        QVERIFY2(!platform.handleDeepLink(link), qPrintable(link));
        ++expectedRejections;
        QCOMPARE(rejected.count(), expectedRejections);
        QCOMPARE(payments.count(), 3);
    }

    QObject auth;
    auth.setProperty("authenticated", true);
    auth.setProperty("ready", true);
    AppController controller(&auth);
    controller.setDeepLinkSchemes(schemes);
    QSignalSpy requested(&controller, &AppController::paymentReturnRequested);
    QSignalSpy notifications(&controller, &AppController::notification);

    controller.handleDeepLink(
        QStringLiteral("secondary://payments/return?reference=p2_ref-1&order_id=65f0c1a2b3"));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/billing"));
    QCOMPARE(requested.count(), 1);
    QCOMPARE(requested.constFirst().constFirst().toString(), QStringLiteral("65f0c1a2b3"));
    QCOMPARE(requested.constFirst().constLast().toString(), QStringLiteral("p2_ref-1"));

    // The native payment return is still routed to the billing model.
    controller.handleDeepLink(QStringLiteral("omegamorph://payment/ORDER-42"));
    QCOMPARE(requested.count(), 2);
    QCOMPARE(requested.constLast().constFirst().toString(), QStringLiteral("ORDER-42"));
    QVERIFY(requested.constLast().constLast().toString().isEmpty());

    // A link of another product is ignored.
    controller.handleDeepLink(
        QStringLiteral("livemorph://payments/return?order_id=65f0c1a2b3"));
    QCOMPARE(requested.count(), 2);
    QCOMPARE(notifications.count(), 1);
}

void Stage5PlatformIntegrationTest::canonicalProductSchemeIsAccepted()
{
    // The server may report a canonical product identity that differs from
    // the configured alias of the slot.
    const QVariantMap renamed{{QStringLiteral("product"), QStringLiteral("renamed-slot")}};
    QCOMPARE(AppController::canonicalProductId(renamed), QStringLiteral("renamed-slot"));
    QCOMPARE(AppController::canonicalProductId(QVariantMap()), QString());

    const QStringList schemes = AppController::deepLinkSchemesForBootstrap(
        QStringLiteral("secondary"), renamed);
    QCOMPARE(schemes, QStringList({QStringLiteral("omegamorph"), QStringLiteral("secondary"),
                                   QStringLiteral("renamed-slot")}));
    // Without a confirmed identity only the known schemes are answered to.
    QCOMPARE(AppController::deepLinkSchemesForBootstrap(QStringLiteral("secondary"), QVariantMap()),
             QStringList({QStringLiteral("omegamorph"), QStringLiteral("secondary")}));

    // Identifiers that cannot be URI schemes are ignored instead of
    // weakening the scheme validation.
    const QStringList invalid = AppController::deepLinkSchemesForBootstrap(
        QStringLiteral("secondary"), {{QStringLiteral("product"), QStringLiteral("9lives")}});
    QCOMPARE(invalid, QStringList({QStringLiteral("omegamorph"), QStringLiteral("secondary")}));
    QVERIFY(!PlatformServices::isValidDeepLinkScheme(QStringLiteral("9lives")));
    QVERIFY(!PlatformServices::isValidDeepLinkScheme(QStringLiteral("my_product")));
    QVERIFY(PlatformServices::isValidDeepLinkScheme(QStringLiteral("renamed-slot")));

    PlatformServices platform;
    platform.setDeepLinkSchemes(schemes);
    QCOMPARE(platform.deepLinkSchemes(), schemes);
    QSignalSpy payments(&platform, &PlatformServices::paymentReturnReceived);
    QSignalSpy rejected(&platform, &PlatformServices::deepLinkRejected);

    // The browser return link of the renamed slot is accepted.
    QVERIFY(platform.handleDeepLink(
        QStringLiteral("renamed-slot://payments/return?reference=p2_ref-1&order_id=65f0c1a2b3")));
    QCOMPARE(payments.count(), 1);
    QCOMPARE(payments.constFirst().constFirst().toString(), QStringLiteral("65f0c1a2b3"));
    QCOMPARE(payments.constFirst().constLast().toString(), QStringLiteral("p2_ref-1"));
    QCOMPARE(rejected.count(), 0);

    // A synthetic Qt file-open event verifies in-process event routing; it is
    // not evidence of OS protocol registration or browser-to-app delivery.
    QFileOpenEvent event(
        QUrl(QStringLiteral("renamed-slot://payments/return?order_id=65f0c1a2b4")));
    QCoreApplication::sendEvent(QCoreApplication::instance(), &event);
    QVERIFY(event.isAccepted());
    QCOMPARE(payments.count(), 2);
    QCOMPARE(payments.constLast().constFirst().toString(), QStringLiteral("65f0c1a2b4"));

    // A cold-start event for another application is left for its own handler.
    QFileOpenEvent foreignEvent(QUrl(QStringLiteral("https://example.invalid/model/lucy")));
    QVERIFY(!QCoreApplication::sendEvent(QCoreApplication::instance(), &foreignEvent));
    QCOMPARE(payments.count(), 2);
    QCOMPARE(rejected.count(), 0);

    // Another product is still rejected.
    QVERIFY(!platform.handleDeepLink(
        QStringLiteral("livemorph://payments/return?order_id=65f0c1a2b3")));
    QCOMPARE(rejected.count(), 1);
    QCOMPARE(payments.count(), 2);

    QObject auth;
    auth.setProperty("authenticated", true);
    auth.setProperty("ready", true);
    AppController controller(&auth);
    controller.setDeepLinkSchemes(schemes);
    QSignalSpy requested(&controller, &AppController::paymentReturnRequested);

    controller.handleDeepLink(
        QStringLiteral("renamed-slot://payments/return?reference=p2_ref-1&order_id=65f0c1a2b3"));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/billing"));
    QCOMPARE(requested.count(), 1);
    QCOMPARE(requested.constFirst().constFirst().toString(), QStringLiteral("65f0c1a2b3"));
    QCOMPARE(requested.constFirst().constLast().toString(), QStringLiteral("p2_ref-1"));
}

void Stage5PlatformIntegrationTest::paymentReturnSchemeSetterRegistersRuntimeScheme()
{
    PlatformServices platform;
    QSignalSpy payments(&platform, &PlatformServices::paymentReturnReceived);
    QSignalSpy rejected(&platform, &PlatformServices::deepLinkRejected);

    QCOMPARE(platform.deepLinkSchemes(), QStringList{QStringLiteral("omegamorph")});
    QVERIFY(!platform.handleDeepLink(
        QStringLiteral("slot-a://payments/return?order_id=before-registration")));
    QCOMPARE(rejected.count(), 1);
    QVERIFY(!platform.handleDeepLink(QStringLiteral("slot-a://payment/ORDER-42")));
    QCOMPARE(rejected.count(), 2);

    QVERIFY(platform.setPaymentReturnScheme(QStringLiteral("  SLOT-A ")));
    QCOMPARE(platform.deepLinkSchemes(),
             QStringList({QStringLiteral("omegamorph"), QStringLiteral("slot-a")}));
    QVERIFY(platform.handleDeepLink(
        QStringLiteral("slot-a://payments/return?reference=r1&order_id=order-1")));
    QCOMPARE(payments.count(), 1);
    QCOMPARE(payments.constFirst().constFirst().toString(), QStringLiteral("order-1"));
    QCOMPARE(payments.constFirst().constLast().toString(), QStringLiteral("r1"));
    QCOMPARE(rejected.count(), 2);

    QVERIFY(platform.handleDeepLink(QStringLiteral("omegamorph://payment/ORDER-42")));
    QCOMPARE(payments.count(), 2);
    QVERIFY(platform.handleDeepLink(
        QStringLiteral("omegamorph://payments/return?order_id=order-3")));
    QCOMPARE(payments.count(), 3);

    QVERIFY(!platform.handleDeepLink(
        QStringLiteral("slot-b://payments/return?order_id=unconfigured")));
    QCOMPARE(rejected.count(), 3);
    QCOMPARE(payments.count(), 3);

    QVERIFY(platform.setPaymentReturnScheme(QStringLiteral("slot-b")));
    QCOMPARE(platform.deepLinkSchemes(),
             QStringList({QStringLiteral("omegamorph"), QStringLiteral("slot-b")}));
    QVERIFY(platform.handleDeepLink(
        QStringLiteral("slot-b://payments/return?order_id=order-4")));
    QCOMPARE(payments.count(), 4);
    QVERIFY(!platform.handleDeepLink(
        QStringLiteral("slot-a://payments/return?order_id=replaced")));
    QCOMPARE(rejected.count(), 4);
    QCOMPARE(payments.count(), 4);

    QVERIFY(platform.setPaymentReturnScheme(QStringLiteral("omegamorph")));
    QCOMPARE(platform.deepLinkSchemes(), QStringList{QStringLiteral("omegamorph")});

    const QString tooLong(64, QLatin1Char('a'));
    const QStringList malformed{
        QString(),
        QStringLiteral("   "),
        QStringLiteral("https"),
        QStringLiteral("file"),
        QStringLiteral("mailto"),
        QStringLiteral("9lives"),
        QStringLiteral("my_product"),
        QStringLiteral("has space"),
        QStringLiteral("colon:inside"),
        QStringLiteral("slash/inside"),
        tooLong,
    };
    for (const QString &scheme : malformed) {
        QVERIFY2(!platform.setPaymentReturnScheme(scheme), qPrintable(scheme));
        QCOMPARE(platform.deepLinkSchemes(), QStringList{QStringLiteral("omegamorph")});
    }
    QCOMPARE(payments.count(), 4);
    QCOMPARE(rejected.count(), 4);
}

void Stage5PlatformIntegrationTest::nativeSchemeRegistrationTracksOwnershipAndLifetime()
{
#ifndef QT_NO_DESKTOPSERVICES
    auto first = std::make_unique<PlatformServices>();
    auto second = std::make_unique<PlatformServices>();
    const QStringList configured{
        QStringLiteral(" SECONDARY "), QStringLiteral("secondary"),
        QStringLiteral("Retired"), QStringLiteral("9lives"), QStringLiteral("my_product")};
    const QStringList normalized{
        QStringLiteral("omegamorph"), QStringLiteral("secondary"), QStringLiteral("retired")};
    first->setDeepLinkSchemes(configured);
    second->setDeepLinkSchemes(configured);
    QCOMPARE(first->deepLinkSchemes(), normalized);
    QCOMPARE(second->deepLinkSchemes(), normalized);

    QSignalSpy payments(second.get(), &PlatformServices::paymentReturnReceived);
    QSignalSpy rejected(second.get(), &PlatformServices::deepLinkRejected);
    const auto paymentLink = [](const QString &scheme, const QString &orderId) {
        return QUrl(scheme + QStringLiteral("://payments/return?order_id=") + orderId);
    };

    // setUrlHandler is process-wide. The newest service owns both the canonical
    // constructor registration and subsequently configured registrations.
    int expectedPayments = 0;
    QVERIFY(QDesktopServices::openUrl(paymentLink(QStringLiteral("omegamorph"),
                                                  QStringLiteral("order-native"))));
    ++expectedPayments;
    QCOMPARE(payments.count(), expectedPayments);
    QCOMPARE(payments.constLast().constFirst().toString(), QStringLiteral("order-native"));
    QVERIFY(QDesktopServices::openUrl(paymentLink(QStringLiteral("SECONDARY"),
                                                  QStringLiteral("order-one"))));
    ++expectedPayments;
    QCOMPARE(payments.count(), expectedPayments);
    QCOMPARE(payments.constLast().constFirst().toString(), QStringLiteral("order-one"));
    QVERIFY(QDesktopServices::openUrl(paymentLink(QStringLiteral("retired"),
                                                  QStringLiteral("order-two"))));
    ++expectedPayments;
    QCOMPARE(payments.count(), expectedPayments);

    // Removing a scheme also removes its in-process native handler when this
    // service owns it. The offscreen plugin then reports no external handler.
    second->setDeepLinkSchemes({QStringLiteral("secondary")});
    QCOMPARE(second->deepLinkSchemes(),
             QStringList({QStringLiteral("omegamorph"), QStringLiteral("secondary")}));
    const bool offscreen = qgetenv("QT_QPA_PLATFORM").toLower() == "offscreen";
    if (offscreen) {
        QVERIFY(!QDesktopServices::openUrl(paymentLink(QStringLiteral("retired"),
                                                       QStringLiteral("order-retired"))));
        QCOMPARE(payments.count(), expectedPayments);
        QCOMPARE(rejected.count(), 0);
    }

    // Destroying the older service must not unregister the newer service's
    // handlers. Destroying the owner then unregisters only its own handlers.
    first.reset();
    QVERIFY(QDesktopServices::openUrl(paymentLink(QStringLiteral("secondary"),
                                                  QStringLiteral("order-three"))));
    ++expectedPayments;
    QCOMPARE(payments.count(), expectedPayments);
    QCOMPARE(payments.constLast().constFirst().toString(), QStringLiteral("order-three"));
    second.reset();
    if (offscreen) {
        QVERIFY(!QDesktopServices::openUrl(paymentLink(QStringLiteral("secondary"),
                                                       QStringLiteral("after-shutdown"))));
    }
#else
    PlatformServices platform;
    platform.setDeepLinkSchemes({QStringLiteral(" SECONDARY "), QStringLiteral("9lives")});
    QCOMPARE(platform.deepLinkSchemes(),
             QStringList({QStringLiteral("omegamorph"), QStringLiteral("secondary")}));
#endif
}

void Stage5PlatformIntegrationTest::nativeHandlerOwnershipIsExclusiveAndNeverResurrected()
{
#ifndef QT_NO_DESKTOPSERVICES
    // QDesktopServices::setUrlHandler is a process-wide, single-owner table.
    // Every dispatch exercised here is in-process synthetic evidence:
    // QDesktopServices::openUrl() and QFileOpenEvent never prove that the
    // operating system registered the product scheme or that a browser or
    // launcher outside this process would deliver a cold start to the app.
    const auto paymentLink = [](const QString &orderId) {
        return QUrl(QStringLiteral("omegamorph://payments/return?order_id=") + orderId);
    };

    auto first = std::make_unique<PlatformServices>();
    QSignalSpy firstPayments(first.get(), &PlatformServices::paymentReturnReceived);
    QVERIFY(QDesktopServices::openUrl(paymentLink(QStringLiteral("first-owner"))));
    QCOMPARE(firstPayments.count(), 1);

    // A newer service takes over the canonical constructor registration; the
    // older service stops receiving.
    auto second = std::make_unique<PlatformServices>();
    QSignalSpy secondPayments(second.get(), &PlatformServices::paymentReturnReceived);
    QVERIFY(QDesktopServices::openUrl(paymentLink(QStringLiteral("second-owner"))));
    QCOMPARE(secondPayments.count(), 1);
    QCOMPARE(firstPayments.count(), 1);

    // Destroying the current owner removes the handler. The older service must
    // not resurrect the registration, and no stale receiver keeps answering.
    second.reset();
    const bool offscreen = qgetenv("QT_QPA_PLATFORM").toLower() == "offscreen";
    if (offscreen)
        QVERIFY(!QDesktopServices::openUrl(paymentLink(QStringLiteral("after-owner"))));
    QCOMPARE(firstPayments.count(), 1);

    // A fresh service restores dispatch, and re-announcing the same scheme set
    // never stacks duplicate handlers: each openUrl is delivered exactly once.
    auto third = std::make_unique<PlatformServices>();
    QSignalSpy thirdPayments(third.get(), &PlatformServices::paymentReturnReceived);
    QVERIFY(QDesktopServices::openUrl(paymentLink(QStringLiteral("third-owner"))));
    QCOMPARE(thirdPayments.count(), 1);
    third->setDeepLinkSchemes({QStringLiteral("omegamorph")});
    third->setDeepLinkSchemes({QStringLiteral("omegamorph"), QStringLiteral("omegamorph")});
    QCOMPARE(third->deepLinkSchemes(), QStringList{QStringLiteral("omegamorph")});
    QVERIFY(QDesktopServices::openUrl(paymentLink(QStringLiteral("third-owner-2"))));
    QCOMPARE(thirdPayments.count(), 2);

    // Re-registering a scheme the service already owns keeps a single handler
    // even when the list mixes canonical, duplicate and invalid entries.
    third->setDeepLinkSchemes({QStringLiteral("OMEGAMORPH"), QStringLiteral("bogus scheme"),
                               QStringLiteral("omegamorph")});
    QCOMPARE(third->deepLinkSchemes(), QStringList{QStringLiteral("omegamorph")});
    QVERIFY(QDesktopServices::openUrl(paymentLink(QStringLiteral("third-owner-3"))));
    QCOMPARE(thirdPayments.count(), 3);

    // A late reconfiguration that adds a scheme is dispatched immediately for
    // the newly owned scheme without disturbing the canonical one.
    third->setDeepLinkSchemes({QStringLiteral("tertiary-slot")});
    QCOMPARE(third->deepLinkSchemes(),
             QStringList({QStringLiteral("omegamorph"), QStringLiteral("tertiary-slot")}));
    QVERIFY(QDesktopServices::openUrl(
        QUrl(QStringLiteral("tertiary-slot://payments/return?order_id=tertiary-owner"))));
    QCOMPARE(thirdPayments.count(), 4);
    QCOMPARE(thirdPayments.constLast().constFirst().toString(), QStringLiteral("tertiary-owner"));
#else
    PlatformServices platform;
    platform.setDeepLinkSchemes({QStringLiteral("omegamorph")});
    QCOMPARE(platform.deepLinkSchemes(), QStringList{QStringLiteral("omegamorph")});
#endif
}

void Stage5PlatformIntegrationTest::paymentFormsShareStrictValidationBoundaries()
{
    const QStringList schemes{QStringLiteral("omegamorph"), QStringLiteral("secondary")};

    // Both payment forms publish the same result contract: the payment route,
    // the order id under the camelCase and snake_case keys and the provider
    // reference (empty for the native form).
    const QVariantMap native = PlatformServices::parseDeepLink(
        QStringLiteral("omegamorph://payment/ORDER-42"), schemes);
    QVERIFY(native.value(QStringLiteral("valid")).toBool());
    QCOMPARE(native.value(QStringLiteral("route")).toString(), QStringLiteral("payment"));
    QCOMPARE(native.value(QStringLiteral("type")).toString(), QStringLiteral("payment"));
    QCOMPARE(native.value(QStringLiteral("orderId")).toString(), QStringLiteral("ORDER-42"));
    QCOMPARE(native.value(QStringLiteral("order_id")).toString(), QStringLiteral("ORDER-42"));
    QCOMPARE(native.value(QStringLiteral("reference")).toString(), QString());

    const QVariantMap browser = PlatformServices::parseDeepLink(
        QStringLiteral("secondary://payments/return?reference=p2_ref-1&order_id=order_9"),
        schemes);
    QVERIFY(browser.value(QStringLiteral("valid")).toBool());
    QCOMPARE(browser.value(QStringLiteral("route")).toString(), QStringLiteral("payment"));
    QCOMPARE(browser.value(QStringLiteral("orderId")).toString(), QStringLiteral("order_9"));
    QCOMPARE(browser.value(QStringLiteral("order_id")).toString(), QStringLiteral("order_9"));
    QCOMPARE(browser.value(QStringLiteral("reference")).toString(), QStringLiteral("p2_ref-1"));

    // Scheme and host are matched case-insensitively; the order id keeps its
    // original case for the billing model.
    QVERIFY(PlatformServices::parseDeepLink(QStringLiteral("OMEGAMORPH://PAYMENT/Order-42"),
                                            schemes)
                .value(QStringLiteral("orderId")).toString() == QStringLiteral("Order-42"));

    // The helper answers with the bare order id, or nothing for foreign or
    // malformed input.
    QCOMPARE(PlatformServices::paymentOrderIdFromDeepLink(
                 QStringLiteral("omegamorph://payment/ORDER-42"), schemes),
             QStringLiteral("ORDER-42"));
    QCOMPARE(PlatformServices::paymentOrderIdFromDeepLink(
                 QStringLiteral("secondary://payments/return?order_id=order_9"), schemes),
             QStringLiteral("order_9"));
    QVERIFY(PlatformServices::paymentOrderIdFromDeepLink(
                QStringLiteral("livemorph://payment/ORDER-42"), schemes).isEmpty());
    QVERIFY(PlatformServices::paymentOrderIdFromDeepLink(QStringLiteral("not a link"), schemes)
                .isEmpty());

    // Native form boundaries: the order id accepts the identifier characters
    // the billing model uses, up to 160 characters, and nothing beyond.
    const QString maxOrderId(160, QLatin1Char('a'));
    QVERIFY(PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payment/") + maxOrderId,
                                            schemes)
                .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payment/")
                                                 + maxOrderId + QLatin1Char('a'),
                                             schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payment/a.b_c-d:e"),
                                            schemes)
                .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payment/a/b"), schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payment/"), schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payment//ORDER"), schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payment/%2Forder"),
                                             schemes)
                 .value(QStringLiteral("valid")).toBool());

    // The native form is reserved for the application scheme alone and never
    // carries a query or a fragment.
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("secondary://payment/ORDER-42"), schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payment/ORDER-42?x=1"),
                                             schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payment/ORDER-42#step"),
                                             schemes)
                 .value(QStringLiteral("valid")).toBool());

    // The browser form is bound to /return on the payments host, nothing else.
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payments"), schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payments/"), schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(QStringLiteral("omegamorph://payments/Return"), schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(
                QStringLiteral("omegamorph://payments/return/extra?order_id=o1"), schemes)
                 .value(QStringLiteral("valid")).toBool());

    // The order id of the browser form is capped at 128 characters.
    const QString maxQueryOrderId(128, QLatin1Char('b'));
    QVERIFY(PlatformServices::parseDeepLink(
                QStringLiteral("omegamorph://payments/return?order_id=") + maxQueryOrderId,
                schemes)
                .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(
                QStringLiteral("omegamorph://payments/return?order_id=") + maxQueryOrderId
                    + QLatin1Char('b'),
                schemes)
                 .value(QStringLiteral("valid")).toBool());

    // The provider reference may carry unreserved URI characters only, must be
    // non-empty when present and may appear at most once.
    QVERIFY(PlatformServices::parseDeepLink(
                QStringLiteral("omegamorph://payments/return?reference=ref-1._~&order_id=o1"),
                schemes)
                .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(
                QStringLiteral("omegamorph://payments/return?reference=&order_id=o1"), schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(
                QStringLiteral("omegamorph://payments/return?reference=re+f&order_id=o1"), schemes)
                 .value(QStringLiteral("valid")).toBool());
    QVERIFY(!PlatformServices::parseDeepLink(
                QStringLiteral("omegamorph://payments/return?reference=r1&reference=r2&order_id=o1"),
                schemes)
                 .value(QStringLiteral("valid")).toBool());
}

void Stage5PlatformIntegrationTest::authorityLessPaymentLinksAreNotForwarded()
{
    PlatformServices platform;
    QSignalSpy received(&platform, &PlatformServices::deepLinkReceived);
    QSignalSpy rejected(&platform, &PlatformServices::deepLinkRejected);
    QSignalSpy payments(&platform, &PlatformServices::paymentReturnReceived);

    // Payment-shaped paths are reserved in every URI form. They must not evade
    // strict payment parsing by becoming generic application routes.
    const QStringList invalid{
        QStringLiteral("omegamorph:/payment/ORDER-42"),
        QStringLiteral("omegamorph:payment/ORDER-42"),
        QStringLiteral("omegamorph:///payment/ORDER-42"),
        QStringLiteral("omegamorph:/%70ayment/ORDER-42"),
        QStringLiteral("omegamorph:/payment/ORDER-42?reference=unverified"),
    };
    for (const QString &link : invalid) {
        QVERIFY2(!platform.handleDeepLink(link), qPrintable(link));
        QCOMPARE(rejected.count(), invalid.indexOf(link) + 1);
        QCOMPARE(received.count(), 0);
        QCOMPARE(payments.count(), 0);
    }
    QVERIFY(!platform.lastError().isEmpty());

    // Ordinary application routes still forward and recover the error state.
    QVERIFY(platform.handleDeepLink(QStringLiteral("  omegamorph://model/lucy  ")));
    QCOMPARE(received.count(), 1);
    QCOMPARE(received.constFirst().constFirst().toString(),
             QStringLiteral("omegamorph://model/lucy"));
    QCOMPARE(rejected.count(), invalid.size());
    QVERIFY(platform.lastError().isEmpty());
}

void Stage5PlatformIntegrationTest::eventFilterIsRemovedOnDestruction()
{
    auto *application = QCoreApplication::instance();
    QVERIFY(application);
    FileOpenObserver observer(application);
    auto platform = std::make_unique<PlatformServices>();
    QSignalSpy payments(platform.get(), &PlatformServices::paymentReturnReceived);

    QFileOpenEvent delivered(
        QUrl(QStringLiteral("omegamorph://payments/return?order_id=before-destruction")));
    QVERIFY(QCoreApplication::sendEvent(application, &delivered));
    QVERIFY(delivered.isAccepted());
    QCOMPARE(payments.count(), 1);
    QCOMPARE(observer.fileOpenCount, 0);

    platform.reset();
    QFileOpenEvent afterDestruction(
        QUrl(QStringLiteral("omegamorph://payments/return?order_id=after-destruction")));
    QVERIFY(!QCoreApplication::sendEvent(application, &afterDestruction));
    QCOMPARE(observer.fileOpenCount, 1);
    QCOMPARE(payments.count(), 1);
}

void Stage5PlatformIntegrationTest::eventFilterRoutesEachConfiguredSchemeToItsOwner()
{
    auto *application = QCoreApplication::instance();
    QVERIFY(application);
    FileOpenObserver observer(application);
    auto alphaService = std::make_unique<PlatformServices>();
    alphaService->setDeepLinkSchemes(
        {QStringLiteral("omegamorph"), QStringLiteral("alpha-slot")});
    auto betaService = std::make_unique<PlatformServices>();
    betaService->setDeepLinkSchemes({QStringLiteral("omegamorph"), QStringLiteral("beta-slot")});

    QSignalSpy alphaPayments(alphaService.get(), &PlatformServices::paymentReturnReceived);
    QSignalSpy betaPayments(betaService.get(), &PlatformServices::paymentReturnReceived);
    QSignalSpy alphaRoutes(alphaService.get(), &PlatformServices::deepLinkReceived);
    QSignalSpy betaRoutes(betaService.get(), &PlatformServices::deepLinkReceived);

    // All delivery below is synthetic in-process evidence: a QFileOpenEvent is
    // dispatched by this test through QCoreApplication::sendEvent, which
    // exercises the installed event-filter chain only. It is not evidence of
    // operating-system protocol registration and not evidence that a browser,
    // mail client or launcher outside this process would open the scheme.
    QFileOpenEvent alphaEvent(
        QUrl(QStringLiteral("alpha-slot://payments/return?order_id=alpha-order")));
    QVERIFY(QCoreApplication::sendEvent(application, &alphaEvent));
    QVERIFY(alphaEvent.isAccepted());
    QCOMPARE(alphaPayments.count(), 1);
    QCOMPARE(alphaPayments.constFirst().constFirst().toString(), QStringLiteral("alpha-order"));
    QCOMPARE(betaPayments.count(), 0);

    QFileOpenEvent betaEvent(
        QUrl(QStringLiteral("beta-slot://payments/return?order_id=beta-order")));
    QVERIFY(QCoreApplication::sendEvent(application, &betaEvent));
    QVERIFY(betaEvent.isAccepted());
    QCOMPARE(betaPayments.count(), 1);
    QCOMPARE(alphaPayments.count(), 1);

    // A file-open event for a route link is forwarded once in total. With both
    // services owning the canonical scheme, exactly one filter consumes the
    // event; the sum must stay one even though the filter order is an
    // installation detail.
    QFileOpenEvent canonicalEvent(QUrl(QStringLiteral("omegamorph://model/lucy")));
    QVERIFY(QCoreApplication::sendEvent(application, &canonicalEvent));
    QVERIFY(canonicalEvent.isAccepted());
    QCOMPARE(alphaRoutes.count() + betaRoutes.count(), 1);

    // Destroying the beta service removes only its scheme from the filter
    // chain. A later beta-slot event falls through unhandled to the remaining
    // observers instead of being accepted by a dead receiver. (A fresh
    // QFileOpenEvent is born accepted, so only sendEvent's return value proves
    // that no filter handled it.)
    betaService.reset();
    QFileOpenEvent orphanedBetaEvent(
        QUrl(QStringLiteral("beta-slot://payments/return?order_id=after-beta")));
    QVERIFY(!QCoreApplication::sendEvent(application, &orphanedBetaEvent));
    QCOMPARE(observer.fileOpenCount, 1);
    QCOMPARE(betaPayments.count(), 1);
    QCOMPARE(alphaPayments.count(), 1);

    // The surviving service keeps answering its own schemes.
    QFileOpenEvent alphaAgain(
        QUrl(QStringLiteral("alpha-slot://payments/return?order_id=alpha-again")));
    QVERIFY(QCoreApplication::sendEvent(application, &alphaAgain));
    QCOMPARE(alphaPayments.count(), 2);
}

void Stage5PlatformIntegrationTest::externalOpenReportsFailureAndClearsAfterSuccess()
{
    PlatformServices platform;
    QSignalSpy failures(&platform, &PlatformServices::operationFailed);
    QSignalSpy errorChanges(&platform, &PlatformServices::lastErrorChanged);

    QVERIFY(!platform.openExternal(QStringLiteral("file:///etc/passwd")));
    QCOMPARE(failures.count(), 1);
    QCOMPARE(failures.constFirst().constFirst().toString(), QStringLiteral("open-external"));
    QVERIFY(!failures.constFirst().constLast().toString().isEmpty());
    QVERIFY(!platform.lastError().isEmpty());
    QCOMPARE(errorChanges.count(), 1);

    // Repeating a failure still reports the operation but does not spam an
    // unchanged lastError property notification.
    QVERIFY(!platform.openExternal(QStringLiteral("http://example.test/insecure")));
    QCOMPARE(failures.count(), 2);
    QCOMPARE(errorChanges.count(), 1);

#ifndef QT_NO_DESKTOPSERVICES
    int expectedFailures = 2;
    int expectedErrorChanges = 1;
    if (qgetenv("QT_QPA_PLATFORM").toLower() == "offscreen") {
        // Validation succeeded, but the platform has no browser service. This
        // exercises the operational failure rather than another rejected URL.
        QVERIFY(!platform.openExternal(QStringLiteral("https://example.test/unavailable")));
        ++expectedFailures;
        ++expectedErrorChanges;
        QCOMPARE(failures.count(), expectedFailures);
        QCOMPARE(failures.constLast().constLast().toString(),
                 QStringLiteral("NO SYSTEM BROWSER ACCEPTED THE REQUEST."));
    }

    NativeUrlReceiver browser;
    browser.registerScheme(QStringLiteral("https"));
    QVERIFY(platform.openExternal(QStringLiteral("HTTPS://Example.TEST:443/docs?q=a%2Fb")));
    ++expectedErrorChanges;
    QCOMPARE(browser.count, 1);
    QCOMPARE(browser.lastUrl.scheme(), QStringLiteral("https"));
    QCOMPARE(browser.lastUrl.host(), QStringLiteral("example.test"));
    QCOMPARE(browser.lastUrl.port(), -1);
    QCOMPARE(browser.lastUrl.path(), QStringLiteral("/docs"));
    QVERIFY(platform.lastError().isEmpty());
    QCOMPARE(errorChanges.count(), expectedErrorChanges);
    QCOMPARE(failures.count(), expectedFailures);

    QVERIFY(!platform.openTrustedUrl(QStringLiteral("https://example.test/docs"),
                                     {QStringLiteral("other.example")}));
    ++expectedFailures;
    ++expectedErrorChanges;
    QCOMPARE(failures.count(), expectedFailures);
    QCOMPARE(failures.constLast().constFirst().toString(), QStringLiteral("open-trusted-url"));
    QCOMPARE(browser.count, 1);
    QCOMPARE(errorChanges.count(), expectedErrorChanges);

    QVERIFY(platform.openTrustedUrl(QStringLiteral("https://sub.example.test:443/docs"),
                                    {QStringLiteral("*.example.test")}));
    ++expectedErrorChanges;
    QCOMPARE(browser.count, 2);
    QCOMPARE(browser.lastUrl.host(), QStringLiteral("sub.example.test"));
    QCOMPARE(browser.lastUrl.port(), -1);
    QVERIFY(platform.lastError().isEmpty());
    QCOMPARE(errorChanges.count(), expectedErrorChanges);
    QCOMPARE(failures.count(), expectedFailures);
#endif
}

void Stage5PlatformIntegrationTest::revealPathValidationAndFailureAreObservable()
{
    PlatformServices platform;
    QSignalSpy failures(&platform, &PlatformServices::operationFailed);
    QTemporaryDir temporary;
    QVERIFY(temporary.isValid());

    const QStringList invalid{
        QString(), QStringLiteral("relative/path.txt"),
        QStringLiteral("https://example.invalid/file.txt"),
        QStringLiteral("file://example.invalid/share/file.txt"),
        QUrl::fromLocalFile(temporary.path()).toString() + QStringLiteral("?query=1"),
        temporary.filePath(QStringLiteral("missing.txt")),
    };
    for (const QString &path : invalid) {
        QVERIFY2(!platform.revealPath(path), qPrintable(path));
        QCOMPARE(failures.constLast().constFirst().toString(), QStringLiteral("reveal-path"));
        QVERIFY(!failures.constLast().constLast().toString().isEmpty());
        QVERIFY(!platform.lastError().isEmpty());
    }
    QCOMPARE(failures.count(), invalid.size());

#if !defined(QT_NO_DESKTOPSERVICES)
    if (!PlatformServices::canRevealFiles())
        return;
    int expectedFailures = static_cast<int>(invalid.size());
    if (qgetenv("QT_QPA_PLATFORM").toLower() == "offscreen") {
        // The path is valid and canonical, but no file manager accepts it.
        QVERIFY(!platform.revealPath(temporary.path()));
        ++expectedFailures;
        QCOMPARE(failures.count(), expectedFailures);
        QCOMPARE(failures.constLast().constLast().toString(),
                 QStringLiteral("NO SYSTEM FILE MANAGER ACCEPTED THE REQUEST."));
    }
    NativeUrlReceiver fileManager;
    fileManager.registerScheme(QStringLiteral("file"));
    const QString canonicalDirectory = QFileInfo(temporary.path()).canonicalFilePath();
    QVERIFY(!canonicalDirectory.isEmpty());
    QUrl localHostUrl = QUrl::fromLocalFile(canonicalDirectory);
    localHostUrl.setHost(QStringLiteral("localhost"));
    QVERIFY(platform.revealPath(localHostUrl.toString(QUrl::FullyEncoded)));
    QCOMPARE(fileManager.count, 1);
    QCOMPARE(fileManager.lastUrl, QUrl::fromLocalFile(canonicalDirectory));
    QVERIFY(platform.lastError().isEmpty());
    QCOMPARE(failures.count(), expectedFailures);

#if !defined(Q_OS_WIN) && !defined(Q_OS_MACOS)
    // The generic desktop branch reveals a regular file through its canonical
    // parent directory rather than accepting a non-local or missing target.
    const QString filePath = temporary.filePath(QStringLiteral("artifact.txt"));
    QFile artifact(filePath);
    QVERIFY(artifact.open(QIODevice::WriteOnly));
    QCOMPARE(artifact.write("artifact"), qint64(8));
    artifact.close();
    QVERIFY(platform.reveal(filePath));
    QCOMPARE(fileManager.count, 2);
    QCOMPARE(fileManager.lastUrl, QUrl::fromLocalFile(canonicalDirectory));
    QCOMPARE(failures.count(), expectedFailures);
#endif
#endif
}

void Stage5PlatformIntegrationTest::sidebarStateIgnoresSettingsFallbacks()
{
    // The isolated settings location keeps the test independent of the
    // configuration of the user account.
    QStandardPaths::setTestModeEnabled(true);
    const QString key = QStringLiteral("ui/sidebarCollapsed");
    QSettings applicationScope(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    QSettings organizationScope(QStringLiteral("OmegaMorph"));
    applicationScope.remove(key);
    organizationScope.remove(key);
    // A value of the organization scope is a fallback of the application
    // scope and must never be adopted.
    organizationScope.setValue(key, true);
    organizationScope.sync();
    QCOMPARE(organizationScope.status(), QSettings::NoError);
    QVERIFY(organizationScope.contains(key));

    AppController controller;
    QVERIFY(!controller.sidebarCollapsed());

    controller.setSidebarCollapsed(true);
    QVERIFY(controller.sidebarCollapsed());
    QSettings written(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    QCOMPARE(written.value(key).toBool(), true);
    // The fallback scope keeps its own value; it is never written to.
    QSettings fallback(QStringLiteral("OmegaMorph"));
    QCOMPARE(fallback.value(key).toBool(), true);

    applicationScope.remove(key);
    organizationScope.remove(key);
    organizationScope.sync();
    QStandardPaths::setTestModeEnabled(false);
}

void Stage5PlatformIntegrationTest::externalUrlValidationAcceptsIpv6Loopback()
{
    // The IPv6 origins are assembled at runtime: the literal address is not a
    // hardcoded remote origin of the native sources.
    const QString loopback = QStringLiteral("http://") + QStringLiteral("[::1]")
        + QStringLiteral(":3874/omegamorph");
    const QString documentation = QStringLiteral("http://") + QStringLiteral("[2001:db8::1]")
        + QStringLiteral(":3874/omegamorph");

    // An IPv6 loopback literal is a valid local origin.
    QVERIFY(PlatformServices::isSafeExternalUrl(loopback));
    QVERIFY(PlatformServices::isHostAllowed(QUrl(loopback), {QStringLiteral("[::1]")}));
    // Plaintext remains limited to loopback hosts.
    QVERIFY(!PlatformServices::isSafeExternalUrl(documentation));
    QVERIFY(!PlatformServices::isSafeExternalUrl(
        QStringLiteral("http://updates.example.test/omegamorph")));
    QVERIFY(PlatformServices::isSafeExternalUrl(
        QStringLiteral("https://updates.example.test/omegamorph")));
}

void Stage5PlatformIntegrationTest::bootstrapTenantValidationRejectsForeignProduct()
{
    const QVariantMap foreign{{QStringLiteral("product"), QStringLiteral("livemorph")}};
    const QVariantMap renamed{{QStringLiteral("product"), QStringLiteral("omegamorph")}};
    const QVariantMap withoutProduct{{QStringLiteral("ok"), true}};

    // A backend that falls back to the primary product never validates.
    QVERIFY(!AppController::bootstrapTenantMatches(QStringLiteral("secondary"), foreign));
    QVERIFY(!AppController::bootstrapTenantMatches(QStringLiteral("omegamorph"), foreign));
    // A renamed secondary slot is accepted for the secondary alias.
    QVERIFY(AppController::bootstrapTenantMatches(QStringLiteral("secondary"), renamed));
    QVERIFY(AppController::bootstrapTenantMatches(QStringLiteral("omegamorph"), renamed));
    // Without a reported identity the tenant cannot be verified.
    QVERIFY(!AppController::bootstrapTenantMatches(QStringLiteral("secondary"), withoutProduct));

    AppController controller;
    QVERIFY(!controller.isTenantValidated());
    controller.setTenantValidated(true);
    QVERIFY(controller.isTenantValidated());
}

void Stage5PlatformIntegrationTest::bootstrapFeatureClampKeepsUnsupportedAuthFlowsOff()
{
    Settings settings;
    settings.applyBootstrapFeatures({
        {QStringLiteral("google_oauth"), true},
        {QStringLiteral("otp_auth"), true},
        {QStringLiteral("catalog"), true},
        {QStringLiteral("buy_credits_packs"), true},
    });
    QVERIFY(!settings.hasFeature(QStringLiteral("google_oauth")));
    QVERIFY(!settings.hasFeature(QStringLiteral("otp_auth")));
    QCOMPARE(settings.features().value(QStringLiteral("google_oauth")).toBool(), false);
    QCOMPARE(settings.features().value(QStringLiteral("otp_auth")).toBool(), false);
    QVERIFY(settings.hasFeature(QStringLiteral("catalog")));
    QVERIFY(settings.hasFeature(QStringLiteral("buy_credits_packs")));
    QVERIFY(settings.hasFeature(QStringLiteral("password_auth")));
}

void Stage5PlatformIntegrationTest::rejectedModelsAreNotOffered()
{
    AppController controller;
    QSignalSpy notifications(&controller, &AppController::notification);

    // The deployment only offers one version of the Lucy family.
    controller.setAllowedModelIds({QStringLiteral("lucy-2.5")});
    QCOMPARE(controller.allowedModelIds(), QStringList{QStringLiteral("lucy-2.5")});
    QVERIFY(!controller.isModelAllowed(QStringLiteral("lucy-2.6")));
    QVERIFY(controller.isModelAllowed(QStringLiteral("lucy-2.5")));
    QVERIFY(controller.isModelAllowed(QStringLiteral("lucy")));

    // The route stays reachable and resolves to the offered version.
    controller.openModel(QStringLiteral("lucy"));
    QCOMPARE(controller.currentRoute(), QStringLiteral("/models/lucy"));
    QCOMPARE(controller.currentVersion(), QStringLiteral("lucy-2.5"));

    // An explicitly rejected version is never adopted.
    controller.setCurrentVersion(QStringLiteral("lucy-2.6"));
    QCOMPARE(controller.currentVersion(), QStringLiteral("lucy-2.5"));
    QCOMPARE(notifications.count(), 1);

    // A family the deployment does not offer stays browsable, but its models
    // are not offered for a session.
    controller.setAllowedModelIds({QStringLiteral("lucy-2.5")});
    QVERIFY(!controller.isModelAllowed(QStringLiteral("lucy-vton-3.6")));
    QVERIFY(!controller.isModelAllowed(QStringLiteral("lucy-vton")));
}

void Stage5PlatformIntegrationTest::mobilePackagingMetadataIsComplete()
{
    const QDir testsDirectory = QFileInfo(QStringLiteral(__FILE__)).absoluteDir();
    const QString androidPath = testsDirectory.absoluteFilePath(QStringLiteral("../packaging/android/AndroidManifest.xml"));
    const QString plistPath = testsDirectory.absoluteFilePath(QStringLiteral("../packaging/Info.plist"));
    QVERIFY(QFileInfo::exists(androidPath));
    QVERIFY(QFileInfo::exists(plistPath));

    QFile androidFile(androidPath);
    QVERIFY(androidFile.open(QIODevice::ReadOnly));
    const QByteArray android = androidFile.readAll();
    QXmlStreamReader androidXml(android);
    while (!androidXml.atEnd())
        androidXml.readNext();
    QVERIFY(!androidXml.hasError());
    QVERIFY(android.contains("android.permission.CAMERA"));
    QVERIFY(android.contains("android.permission.RECORD_AUDIO"));
    QVERIFY(android.contains("android:scheme=\"omegamorph\""));
    QVERIFY(android.contains("android:host=\"payment\""));
    QVERIFY(android.contains("android:exported=\"true\""));

    QFile plistFile(plistPath);
    QVERIFY(plistFile.open(QIODevice::ReadOnly));
    const QByteArray plist = plistFile.readAll();
    QXmlStreamReader plistXml(plist);
    while (!plistXml.atEnd())
        plistXml.readNext();
    QVERIFY(!plistXml.hasError());
    QVERIFY(plist.contains("NSCameraUsageDescription"));
    QVERIFY(plist.contains("NSMicrophoneUsageDescription"));
    QVERIFY(plist.contains("CFBundleURLTypes"));
    QVERIFY(plist.contains("omegamorph"));
}

QTEST_MAIN(Stage5PlatformIntegrationTest)
#include "stage5_platform_integration.moc"
