#include "PlatformServices.h"

#include <QClipboard>
#include <QCoreApplication>
#include <QDesktopServices>
#include <QDir>
#include <QEvent>
#include <QFileInfo>
#include <QFileOpenEvent>
#include <QGuiApplication>
#include <QHash>
#include <QHostAddress>
#include <QMutex>
#include <QProcess>
#include <QRegularExpression>
#include <QScreen>
#include <QStandardPaths>
#include <QThread>
#include <QWindow>

#if defined(Q_OS_ANDROID)
#include <QJniEnvironment>
#include <QJniObject>
#include <QNativeInterface>
#endif

#include <algorithm>

namespace {
constexpr qsizetype kMaximumExternalUrlSize = 16384;
constexpr qsizetype kMaximumDeepLinkSize = 4096;
constexpr qsizetype kMaximumDeepLinkOrderIdSize = 128;
constexpr qsizetype kMaximumDeepLinkReferenceSize = 256;
constexpr qsizetype kMaximumClipboardCharacters = 1024 * 1024;
constexpr qsizetype kMaximumAllowedHostRules = 256;

bool hasUnsafeUrlCharacters(const QString &value)
{
    return std::any_of(value.cbegin(), value.cend(), [](const QChar character) {
        const ushort code = character.unicode();
        return code < 32 || (code >= 127 && code <= 159)
            || character.isSpace() || character == QLatin1Char('\\');
    });
}

bool hasUserInfo(const QUrl &url)
{
    // QUrl::userInfo() is empty for an explicitly empty user-info component,
    // so also reject the authority delimiter itself.
    return !url.userInfo().isEmpty() || url.authority().contains(QLatin1Char('@'));
}

bool openSystemUrl(const QUrl &url)
{
#if defined(QT_NO_DESKTOPSERVICES)
    Q_UNUSED(url);
    return false;
#else
    return QDesktopServices::openUrl(url);
#endif
}

#ifndef QT_NO_DESKTOPSERVICES
struct NativeUrlHandlerRegistry
{
    QMutex mutex;
    QHash<QString, QPointer<PlatformServices>> owners;
};

Q_GLOBAL_STATIC(NativeUrlHandlerRegistry, nativeUrlHandlerRegistry)

void registerNativeUrlHandler(PlatformServices *service, const QString &scheme)
{
    auto *registry = nativeUrlHandlerRegistry();
    if (!registry)
        return;
    QMutexLocker locker(&registry->mutex);
    // QDesktopServices stores this member name and invokes it with Q_ARG(QUrl).
    // SLOT() syntax or an embedded parameter list makes invocation fail.
    QDesktopServices::setUrlHandler(scheme, service, "handleNativeUrl");
    registry->owners.insert(scheme, service);
}

void unregisterNativeUrlHandler(PlatformServices *service, const QString &scheme)
{
    auto *registry = nativeUrlHandlerRegistry();
    if (!registry)
        return;
    QMutexLocker locker(&registry->mutex);
    const auto owner = registry->owners.constFind(scheme);
    if (owner == registry->owners.cend() || owner.value() != service)
        return;
    // Qt requires handlers to be removed before their receiver is destroyed.
    // The ownership check prevents an older service from unregistering a newer
    // service's replacement handler during overlapping teardown.
    QDesktopServices::unsetUrlHandler(scheme);
    registry->owners.erase(owner);
}
#endif

#ifndef QT_NO_CLIPBOARD
QClipboard *systemClipboard()
{
    auto *application = qobject_cast<QGuiApplication *>(QCoreApplication::instance());
    if (!application || QThread::currentThread() != application->thread())
        return nullptr;
    return application->clipboard();
}
#endif

bool normalizedUrlHost(const QUrl &url, QString *host, bool *loopback)
{
    const QString original = url.host();
    if (original.isEmpty() || original.size() > 253 || original.endsWith(QLatin1Char('.')))
        return false;

    // QUrl returns an IPv6 literal with its enclosing square brackets.
    QString addressText = original;
    if (addressText.startsWith(QLatin1Char('[')) && addressText.endsWith(QLatin1Char(']')))
        addressText = addressText.mid(1, addressText.size() - 2);

    QHostAddress address;
    if (address.setAddress(addressText)) {
        if (!address.scopeId().isEmpty())
            return false;
        *host = address.toString().toLower();
        *loopback = address.isLoopback();
        return true;
    }
    if (original.contains(QLatin1Char(':')))
        return false;

    const QByteArray ace = QUrl::toAce(original);
    if (ace.isEmpty() || ace.size() > 253)
        return false;

    const QString normalized = QString::fromLatin1(ace).toLower();
    static const QRegularExpression labelExpression(QStringLiteral("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"));
    const QStringList labels = normalized.split(QLatin1Char('.'), Qt::KeepEmptyParts);
    for (const QString &label : labels) {
        if (!labelExpression.match(label).hasMatch())
            return false;
    }

    *host = normalized;
    *loopback = normalized == QLatin1String("localhost");
    return true;
}

QString normalizedAllowedHost(QString rule, bool *subdomainsOnly)
{
    *subdomainsOnly = false;
    rule = rule.trimmed().toLower();
    if (rule.startsWith(QStringLiteral("*."))) {
        *subdomainsOnly = true;
        rule.remove(0, 2);
    } else if (rule.startsWith(QLatin1Char('.'))) {
        *subdomainsOnly = true;
        rule.remove(0, 1);
    }
    if (rule.endsWith(QLatin1Char('.')))
        rule.chop(1);
    if (rule.isEmpty() || rule.size() > 253 || hasUnsafeUrlCharacters(rule)
        || rule.contains(QLatin1Char('/')) || rule.contains(QLatin1Char('@'))
        || rule.contains(QLatin1Char('?')) || rule.contains(QLatin1Char('#'))) {
        return {};
    }

    QString addressText = rule;
    if (addressText.startsWith(QLatin1Char('[')) && addressText.endsWith(QLatin1Char(']')))
        addressText = addressText.mid(1, addressText.size() - 2);
    QHostAddress address;
    if (address.setAddress(addressText)) {
        if (!address.scopeId().isEmpty())
            return {};
        return *subdomainsOnly ? QString() : address.toString().toLower();
    }
    if (rule.contains(QLatin1Char(':')) || (*subdomainsOnly && addressText != rule))
        return {};

    const QByteArray ace = QUrl::toAce(rule);
    if (ace.isEmpty() || ace.size() > 253)
        return {};
    const QString normalized = QString::fromLatin1(ace).toLower();
    static const QRegularExpression labelExpression(QStringLiteral("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"));
    const QStringList labels = normalized.split(QLatin1Char('.'), Qt::KeepEmptyParts);
    for (const QString &label : labels) {
        if (!labelExpression.match(label).hasMatch())
            return {};
    }
    return normalized;
}

QVariantMap invalidDeepLink()
{
    return {{QStringLiteral("valid"), false}};
}

QVariantMap paymentReturnDeepLink(const QString &orderId, const QString &reference)
{
    return {
        {QStringLiteral("valid"), true},
        {QStringLiteral("route"), QStringLiteral("payment")},
        {QStringLiteral("type"), QStringLiteral("payment")},
        {QStringLiteral("orderId"), orderId},
        {QStringLiteral("order_id"), orderId},
        {QStringLiteral("reference"), reference},
    };
}

int hexDigitValue(const QChar character)
{
    const ushort code = character.unicode();
    if (code >= '0' && code <= '9')
        return code - '0';
    if (code >= 'a' && code <= 'f')
        return code - 'a' + 10;
    if (code >= 'A' && code <= 'F')
        return code - 'A' + 10;
    return -1;
}

// Percent decoding without the lenient fallbacks of QUrl: a malformed escape
// is a rejected link, never a silently repaired value.
bool strictPercentDecode(const QString &encoded, QByteArray *decoded)
{
    decoded->clear();
    for (qsizetype index = 0; index < encoded.size(); ++index) {
        const QChar character = encoded.at(index);
        if (character == QLatin1Char('%')) {
            if (index + 2 >= encoded.size())
                return false;
            const int high = hexDigitValue(encoded.at(index + 1));
            const int low = hexDigitValue(encoded.at(index + 2));
            if (high < 0 || low < 0)
                return false;
            decoded->append(static_cast<char>(high * 16 + low));
            index += 2;
            continue;
        }
        if (character.unicode() > 0x7f)
            return false;
        decoded->append(static_cast<char>(character.toLatin1()));
    }
    return true;
}

bool isUnreservedCharacter(const char character)
{
    const bool alphanumeric = (character >= 'A' && character <= 'Z')
        || (character >= 'a' && character <= 'z') || (character >= '0' && character <= '9');
    return alphanumeric || character == '-' || character == '_' || character == '.'
        || character == '~';
}

// The order id has to be usable by the billing model, which addresses orders
// with the identifier the server issued.
bool isValidReturnOrderId(const QByteArray &value)
{
    if (value.isEmpty() || value.size() > kMaximumDeepLinkOrderIdSize)
        return false;
    for (const char character : value) {
        const bool alphanumeric = (character >= 'A' && character <= 'Z')
            || (character >= 'a' && character <= 'z') || (character >= '0' && character <= '9');
        if (!alphanumeric && character != '-' && character != '_')
            return false;
    }
    return true;
}

// The provider reference may only carry unreserved URI characters. The
// billing model applies its own stricter rule before anything is sent to the
// server.
bool isValidReturnReference(const QByteArray &value)
{
    if (value.isEmpty() || value.size() > kMaximumDeepLinkReferenceSize)
        return false;
    for (const char character : value) {
        if (!isUnreservedCharacter(character))
            return false;
    }
    return true;
}

// {scheme}://payments/return?reference=...&order_id=...
QVariantMap parsePaymentsReturnQuery(const QUrl &url)
{
    const QString query = url.query(QUrl::FullyEncoded);
    if (query.isEmpty())
        return invalidDeepLink();
    const QStringList items = query.split(QLatin1Char('&'), Qt::KeepEmptyParts);
    if (items.isEmpty() || items.size() > 2)
        return invalidDeepLink();

    QByteArray orderId;
    QByteArray reference;
    bool sawOrderId = false;
    bool sawReference = false;
    for (const QString &item : items) {
        const qsizetype separator = item.indexOf(QLatin1Char('='));
        if (separator <= 0)
            return invalidDeepLink();
        const QString key = item.left(separator);
        const QString value = item.mid(separator + 1);
        QByteArray decoded;
        if (!strictPercentDecode(value, &decoded))
            return invalidDeepLink();
        if (key == QLatin1String("order_id")) {
            if (sawOrderId)
                return invalidDeepLink();
            sawOrderId = true;
            orderId = decoded;
        } else if (key == QLatin1String("reference")) {
            if (sawReference)
                return invalidDeepLink();
            sawReference = true;
            reference = decoded;
        } else {
            // Only the two documented parameters are accepted.
            return invalidDeepLink();
        }
    }

    // Without an order id the client cannot address the order at all.
    if (!sawOrderId || !isValidReturnOrderId(orderId))
        return invalidDeepLink();
    if (sawReference && !isValidReturnReference(reference))
        return invalidDeepLink();
    return paymentReturnDeepLink(QString::fromLatin1(orderId), QString::fromLatin1(reference));
}

bool isForwardableAppLink(const QString &raw)
{
    const QString value = raw.trimmed();
    if (value.isEmpty() || value.size() > kMaximumDeepLinkSize || hasUnsafeUrlCharacters(value))
        return false;
    const QUrl url(value, QUrl::StrictMode);
    if (!url.isValid() || url.isRelative())
        return false;
    if (url.scheme().toLower() != QLatin1String("omegamorph"))
        return false;
    if (hasUserInfo(url) || url.port() != -1)
        return false;
    // Payment returns keep their strict platform-level validation. Reserve
    // authority-less payment paths too; otherwise AppController's legacy route
    // compatibility could accept a malformed return through a different parser.
    const QString host = url.host().toLower();
    if (host == QLatin1String("payment") || host == QLatin1String("payments"))
        return false;
    if (host.isEmpty()) {
        const QString path = url.path();
        return !path.startsWith(QLatin1String("/payment/"))
            && !path.startsWith(QLatin1String("payment/"));
    }
    return true;
}

QVariantMap zeroSafeAreaInsets()
{
    return {
        {QStringLiteral("top"), 0},
        {QStringLiteral("right"), 0},
        {QStringLiteral("bottom"), 0},
        {QStringLiteral("left"), 0},
    };
}

QVariantMap safeAreaInsetsForScreen(const QScreen *screen)
{
    if (!screen)
        return zeroSafeAreaInsets();

    const QRect geometry = screen->geometry();
    const QRect available = screen->availableGeometry();
    if (!geometry.isValid() || !available.isValid())
        return zeroSafeAreaInsets();

    // Some platform plugins report work areas outside the screen while their
    // geometry is changing. Never turn those transient values into negative
    // or excessively large QML margins.
    const QRect bounded = available.intersected(geometry);
    if (!bounded.isValid())
        return zeroSafeAreaInsets();

    const qint64 geometryRight = qint64(geometry.x()) + geometry.width();
    const qint64 geometryBottom = qint64(geometry.y()) + geometry.height();
    const qint64 boundedRight = qint64(bounded.x()) + bounded.width();
    const qint64 boundedBottom = qint64(bounded.y()) + bounded.height();
    const auto nonNegative = [](qint64 value) {
        return value > 0 ? static_cast<int>(value) : 0;
    };
    return {
        {QStringLiteral("top"), nonNegative(qint64(bounded.y()) - geometry.y())},
        {QStringLiteral("right"), nonNegative(geometryRight - boundedRight)},
        {QStringLiteral("bottom"), nonNegative(geometryBottom - boundedBottom)},
        {QStringLiteral("left"), nonNegative(qint64(bounded.x()) - geometry.x())},
    };
}

#if defined(Q_OS_ANDROID)
void postAndroidColdStartUrl()
{
    const QJniObject context = QNativeInterface::QAndroidApplication::context();
    if (!context.isValid())
        return;
    QJniEnvironment environment;
    const QJniObject intent = context.callObjectMethod(
        "getIntent", "()Landroid/content/Intent;");
    if (intent.isValid()) {
        const QJniObject action = intent.callObjectMethod(
            "getAction", "()Ljava/lang/String;");
        if (action.isValid()
            && action.toString() == QLatin1String("android.intent.action.VIEW")) {
            const QJniObject data = intent.callObjectMethod(
                "getData", "()Landroid/net/Uri;");
            if (data.isValid()) {
                const QJniObject value = data.callObjectMethod(
                    "toString", "()Ljava/lang/String;");
                if (value.isValid() && !value.toString().isEmpty())
                    PlatformServices::postNativeUrl(QUrl(value.toString(), QUrl::StrictMode));
            }
        }
    }
    // A missing optional Intent/Uri is normal. Clear any JNI exception before
    // returning to Qt, including failures that made an intermediate object
    // invalid; never leave a pending Java exception on the Qt thread.
    if (environment->ExceptionCheck())
        environment->ExceptionClear();
}
#endif
}

PlatformServices::PlatformServices(QObject *parent)
    : QObject(parent)
{
    auto *application = qobject_cast<QGuiApplication *>(QCoreApplication::instance());
    if (!application)
        return;
    m_application = application;

    // setUrlHandler only dispatches QDesktopServices::openUrl() calls made by
    // this process; it does not register OmegaMorph with the operating system.
    // Native launches use argv/desktop forwarding in main.cpp and Qt's
    // QFileOpenEvent where the platform plugin provides it (notably Apple).
#ifndef QT_NO_DESKTOPSERVICES
    registerNativeUrlHandler(this, QStringLiteral("omegamorph"));
    m_registeredUrlSchemes.append(QStringLiteral("omegamorph"));
#endif
    application->installEventFilter(this);

    // Android's cold VIEW intent is pulled here; the packaged QtActivity
    // subclass forwards singleTop/onNewIntent through postNativeUrl(). iOS uses
    // Qt's native QFileOpenEvent delivery. Neither path is an OS-delivery claim
    // until its activity/bundle integration and target-device run are verified.
    connect(application, &QGuiApplication::primaryScreenChanged, this,
            [this](QScreen *screen) {
        if (!m_safeAreaWindow)
            setSafeAreaScreen(screen);
    });
    setSafeAreaScreen(application->primaryScreen());
#if defined(Q_OS_ANDROID)
    postAndroidColdStartUrl();
#endif
}

PlatformServices::~PlatformServices()
{
    // Qt never removes a destroyed filter object from the objects it was
    // installed on. Remove it from the exact application that was observed at
    // construction; QCoreApplication::instance() may already be null or changed.
    if (m_application)
        m_application->removeEventFilter(this);
#ifndef QT_NO_DESKTOPSERVICES
    for (const QString &scheme : m_registeredUrlSchemes)
        unregisterNativeUrlHandler(this, scheme);
#endif
}

bool PlatformServices::eventFilter(QObject *watched, QEvent *event)
{
    if (event && event->type() == QEvent::FileOpen) {
        auto *openEvent = static_cast<QFileOpenEvent *>(event);
        const QUrl url = openEvent->url();
        if (m_deepLinkSchemes.contains(url.scheme().toLower())) {
            openEvent->accept();
            handleNativeUrl(url);
            return true;
        }
    }
    return QObject::eventFilter(watched, event);
}

void PlatformServices::handleNativeUrl(const QUrl &url)
{
    handleDeepLink(url.toString(QUrl::FullyEncoded));
}

bool PlatformServices::postNativeUrl(const QUrl &url)
{
    QCoreApplication *application = QCoreApplication::instance();
    if (!application || !url.isValid() || url.isRelative() || url.isEmpty())
        return false;
    // QCoreApplication::postEvent is thread-safe. The receiver's event filter
    // performs the current scheme check and strict payment/route validation on
    // the application thread; native adapters never call BillingModel directly.
    QCoreApplication::postEvent(application, new QFileOpenEvent(url));
    return true;
}

#if defined(Q_OS_ANDROID)
extern "C" JNIEXPORT void JNICALL
Java_org_omegamorph_app_OmegaMorphActivity_nativeUrlReceived(
    JNIEnv *environment, jclass, jstring rawUrl)
{
    if (!environment || !rawUrl)
        return;
    const jchar *characters = environment->GetStringChars(rawUrl, nullptr);
    if (!characters)
        return;
    const QString value = QString::fromUtf16(
        reinterpret_cast<const char16_t *>(characters),
        environment->GetStringLength(rawUrl));
    environment->ReleaseStringChars(rawUrl, characters);
    PlatformServices::postNativeUrl(QUrl(value, QUrl::StrictMode));
}
#endif

QString PlatformServices::platform()
{
#if defined(Q_OS_ANDROID)
    return QStringLiteral("android");
#elif defined(Q_OS_IOS)
    return QStringLiteral("ios");
#elif defined(Q_OS_WIN)
    return QStringLiteral("windows");
#elif defined(Q_OS_MACOS)
    return QStringLiteral("macos");
#elif defined(Q_OS_OPENBSD)
    return QStringLiteral("openbsd");
#elif defined(Q_OS_LINUX)
    return QStringLiteral("linux");
#elif defined(Q_OS_UNIX)
    return QStringLiteral("unix");
#else
    return QStringLiteral("unknown");
#endif
}

bool PlatformServices::isDesktop()
{
#if defined(Q_OS_ANDROID) || defined(Q_OS_IOS)
    return false;
#elif defined(Q_OS_WIN) || defined(Q_OS_MACOS) || defined(Q_OS_LINUX) || defined(Q_OS_OPENBSD) || defined(Q_OS_UNIX)
    return true;
#else
    return false;
#endif
}

bool PlatformServices::isMobile()
{
#if defined(Q_OS_ANDROID) || defined(Q_OS_IOS)
    return true;
#else
    return false;
#endif
}

bool PlatformServices::canRevealFiles()
{
#if defined(QT_NO_DESKTOPSERVICES)
    return false;
#else
    return isDesktop();
#endif
}

QVariantMap PlatformServices::safeAreaInsets() const
{
    if (m_safeAreaWindow)
        return safeAreaInsetsForMargins(m_safeAreaWindow->safeAreaMargins(),
                                        m_safeAreaWindow->size());
    return safeAreaInsetsForScreen(m_safeAreaScreen.data());
}

QVariantMap PlatformServices::safeAreaInsetsForMargins(const QMargins &margins,
                                                       const QSize &windowSize)
{
    const int horizontalLimit = std::max(0, windowSize.width());
    const int verticalLimit = std::max(0, windowSize.height());
    const auto bounded = [](int value, int limit) {
        return std::clamp(value, 0, limit);
    };
    return {
        {QStringLiteral("top"), bounded(margins.top(), verticalLimit)},
        {QStringLiteral("right"), bounded(margins.right(), horizontalLimit)},
        {QStringLiteral("bottom"), bounded(margins.bottom(), verticalLimit)},
        {QStringLiteral("left"), bounded(margins.left(), horizontalLimit)},
    };
}

void PlatformServices::setSafeAreaWindow(QWindow *window)
{
    if (m_safeAreaWindow == window)
        return;
    QObject::disconnect(m_safeAreaMarginsConnection);
    QObject::disconnect(m_safeAreaWindowScreenConnection);
    QObject::disconnect(m_safeAreaWindowWidthConnection);
    QObject::disconnect(m_safeAreaWindowHeightConnection);
    m_safeAreaMarginsConnection = {};
    m_safeAreaWindowScreenConnection = {};
    m_safeAreaWindowWidthConnection = {};
    m_safeAreaWindowHeightConnection = {};
    m_safeAreaWindow = window;

    if (window) {
        m_safeAreaMarginsConnection = connect(
            window, &QWindow::safeAreaMarginsChanged, this,
            [this](const QMargins &) { emit safeAreaInsetsChanged(); });
        m_safeAreaWindowScreenConnection = connect(
            window, &QWindow::screenChanged, this,
            &PlatformServices::setSafeAreaScreen);
        m_safeAreaWindowWidthConnection = connect(
            window, &QWindow::widthChanged, this,
            [this](int) { emit safeAreaInsetsChanged(); });
        m_safeAreaWindowHeightConnection = connect(
            window, &QWindow::heightChanged, this,
            [this](int) { emit safeAreaInsetsChanged(); });
    }
    setSafeAreaScreen(window ? window->screen()
                             : (m_application ? m_application->primaryScreen() : nullptr));
}

void PlatformServices::setSafeAreaScreen(QScreen *screen)
{
    QObject::disconnect(m_safeAreaGeometryConnection);
    QObject::disconnect(m_safeAreaAvailableGeometryConnection);
    m_safeAreaGeometryConnection = {};
    m_safeAreaAvailableGeometryConnection = {};
    m_safeAreaScreen = screen;

    if (screen) {
        m_safeAreaGeometryConnection = connect(
            screen, &QScreen::geometryChanged, this,
            [this](const QRect &) { emit safeAreaInsetsChanged(); });
        m_safeAreaAvailableGeometryConnection = connect(
            screen, &QScreen::availableGeometryChanged, this,
            [this](const QRect &) { emit safeAreaInsetsChanged(); });
    }
    emit safeAreaInsetsChanged();
}

QVariantMap PlatformServices::capabilities() const
{
    const bool nativePlatform = isDesktop() || isMobile();
#if defined(QT_NO_DESKTOPSERVICES)
    const bool systemBrowser = false;
#else
    const bool systemBrowser = nativePlatform;
#endif
#if defined(QT_NO_CLIPBOARD)
    const bool clipboard = false;
#else
    const bool clipboard = nativePlatform;
#endif
    return capabilityProfile(isDesktop(), isMobile(), systemBrowser, clipboard, canRevealFiles());
}

QVariantMap PlatformServices::capabilityProfile(bool desktop, bool mobile, bool systemBrowser,
                                                bool clipboard, bool revealFiles)
{
    const bool desktopOnly = desktop && !mobile;
    return {
        {QStringLiteral("desktop"), desktop},
        {QStringLiteral("mobile"), mobile},
        {QStringLiteral("system_browser"), systemBrowser},
        // Desktop delivery is wired (argv forwarding, single-instance server,
        // QFileOpenEvent and QDesktopServices::setUrlHandler in main.cpp).
        // Android/iOS cold and warm delivery is not wired yet, so deep links
        // must not be advertised there.
        {QStringLiteral("deep_links"), desktopOnly},
        {QStringLiteral("clipboard"), clipboard},
        {QStringLiteral("reveal_files"), revealFiles && desktopOnly},
        // QtQuick.Dialogs opens the host file dialog on desktop only. Mobile
        // builds fall back to the QML dialog, so no native picker is claimed.
        {QStringLiteral("native_file_pickers"), desktopOnly},
        {QStringLiteral("safe_area"), mobile},
        {QStringLiteral("background_suspension"), mobile},
    };
}

bool PlatformServices::hasCapability(const QString &name) const
{
    return capabilities().value(name, false).toBool();
}

QString PlatformServices::capabilityUnavailableReason(const QString &name) const
{
    if (hasCapability(name))
        return {};
    if (name == QLatin1String("reveal_files"))
        return tr("Revealing files is unavailable on this platform.");
    if (name == QLatin1String("native_file_pickers"))
        return tr("Native file pickers are unavailable on this platform.");
    if (name == QLatin1String("safe_area") || name == QLatin1String("background_suspension"))
        return tr("This capability is available only on mobile platforms.");
    if (name == QLatin1String("deep_links"))
        return tr("Deep link delivery is available only on desktop platforms.");
    return tr("The requested capability is unavailable.");
}

QUrl PlatformServices::validatedExternalUrl(const QString &raw)
{
    const QString value = raw.trimmed();
    if (value.isEmpty() || value.size() > kMaximumExternalUrlSize || hasUnsafeUrlCharacters(value))
        return {};

    QUrl url(value, QUrl::StrictMode);
    if (!url.isValid() || url.isRelative() || hasUserInfo(url))
        return {};

    const QString scheme = url.scheme().toLower();
    if (scheme != QLatin1String("https") && scheme != QLatin1String("http"))
        return {};
    const int port = url.port();
    if (port != -1 && (port < 1 || port > 65535))
        return {};

    QString host;
    bool loopback = false;
    if (!normalizedUrlHost(url, &host, &loopback))
        return {};
    if (scheme == QLatin1String("http") && !loopback)
        return {};

    url.setScheme(scheme);
    url.setHost(host);
    if ((scheme == QLatin1String("http") && port == 80)
        || (scheme == QLatin1String("https") && port == 443)) {
        url.setPort(-1);
    }
    return url.isValid() ? url : QUrl();
}

bool PlatformServices::isSafeExternalUrl(const QString &raw)
{
    return !validatedExternalUrl(raw).isEmpty();
}

bool PlatformServices::isHostAllowed(const QUrl &url, const QStringList &allowedHosts)
{
    if (allowedHosts.isEmpty() || allowedHosts.size() > kMaximumAllowedHostRules)
        return false;
    const QUrl validated = validatedExternalUrl(url.toString(QUrl::FullyEncoded));
    if (validated.isEmpty())
        return false;

    QString host;
    bool loopback = false;
    if (!normalizedUrlHost(validated, &host, &loopback))
        return false;

    for (const QString &candidate : allowedHosts) {
        bool subdomainsOnly = false;
        const QString allowed = normalizedAllowedHost(candidate, &subdomainsOnly);
        if (allowed.isEmpty())
            continue;
        if (!subdomainsOnly && host == allowed)
            return true;
        if (subdomainsOnly && host.size() > allowed.size() + 1
            && host.endsWith(QLatin1Char('.') + allowed)) {
            return true;
        }
    }
    return false;
}

QVariantMap PlatformServices::parseDeepLink(const QString &raw)
{
    return parseDeepLink(raw, QStringList());
}

QVariantMap PlatformServices::parseDeepLink(const QString &raw, const QStringList &allowedSchemes)
{
    const QString value = raw.trimmed();
    if (value.isEmpty() || value.size() > kMaximumDeepLinkSize || hasUnsafeUrlCharacters(value))
        return invalidDeepLink();

    const QStringList schemes = normalizedDeepLinkSchemes(allowedSchemes);
    const QUrl url(value, QUrl::StrictMode);
    if (!url.isValid() || url.isRelative() || hasUserInfo(url) || url.port() != -1
        || url.hasFragment()) {
        return invalidDeepLink();
    }

    const QString scheme = url.scheme().toLower();
    if (!schemes.contains(scheme))
        return invalidDeepLink();

    const QString host = url.host().toLower();
    if (host == QLatin1String("payment")) {
        // The native payment return keeps its strict shape: the application
        // scheme, one order id and no query at all.
        if (scheme != QLatin1String("omegamorph") || url.hasQuery())
            return invalidDeepLink();
        static const QRegularExpression pathExpression(
            QStringLiteral("^/([A-Za-z0-9][A-Za-z0-9._:-]{0,159})$"));
        const QRegularExpressionMatch match = pathExpression.match(url.path(QUrl::FullyEncoded));
        if (!match.hasMatch())
            return invalidDeepLink();
        return paymentReturnDeepLink(match.captured(1), QString());
    }

    // The browser return form the backend builds:
    // {scheme}://payments/return?reference=...&order_id=...
    if (host == QLatin1String("payments")) {
        if (url.path(QUrl::FullyEncoded) != QLatin1String("/return"))
            return invalidDeepLink();
        return parsePaymentsReturnQuery(url);
    }

    return invalidDeepLink();
}

QString PlatformServices::paymentOrderIdFromDeepLink(const QString &raw)
{
    return paymentOrderIdFromDeepLink(raw, QStringList());
}

QString PlatformServices::paymentOrderIdFromDeepLink(const QString &raw,
                                                     const QStringList &allowedSchemes)
{
    const QVariantMap parsed = parseDeepLink(raw, allowedSchemes);
    return parsed.value(QStringLiteral("valid"), false).toBool()
        ? parsed.value(QStringLiteral("orderId")).toString()
        : QString();
}

QStringList PlatformServices::normalizedDeepLinkSchemes(const QStringList &schemes)
{
    QStringList normalized;
    for (const QString &candidate : schemes) {
        const QString scheme = candidate.trimmed().toLower();
        if (!isValidDeepLinkScheme(scheme))
            continue;
        if (!normalized.contains(scheme))
            normalized.append(scheme);
    }
    if (!normalized.contains(QStringLiteral("omegamorph")))
        normalized.prepend(QStringLiteral("omegamorph"));
    return normalized;
}

bool PlatformServices::isValidDeepLinkScheme(const QString &scheme)
{
    // A URI scheme starts with a letter; an identifier that cannot be a scheme
    // never produces a usable deep link.
    static const QRegularExpression schemeExpression(
        QStringLiteral("^[a-z][a-z0-9+.-]{0,62}$"));
    return schemeExpression.match(scheme.trimmed().toLower()).hasMatch();
}

void PlatformServices::setDeepLinkSchemes(const QStringList &schemes)
{
    m_deepLinkSchemes = normalizedDeepLinkSchemes(schemes);
#ifndef QT_NO_DESKTOPSERVICES
    const QStringList previouslyRegistered = m_registeredUrlSchemes;
    for (const QString &scheme : previouslyRegistered) {
        if (m_deepLinkSchemes.contains(scheme))
            continue;
        unregisterNativeUrlHandler(this, scheme);
        m_registeredUrlSchemes.removeAll(scheme);
    }
    for (const QString &scheme : m_deepLinkSchemes) {
        if (m_registeredUrlSchemes.contains(scheme))
            continue;
        registerNativeUrlHandler(this, scheme);
        m_registeredUrlSchemes.append(scheme);
    }
#endif
}

QStringList PlatformServices::deepLinkSchemes() const
{
    return m_deepLinkSchemes;
}

bool PlatformServices::setPaymentReturnScheme(const QString &scheme)
{
    static const QStringList reservedSchemes{
        QStringLiteral("data"), QStringLiteral("file"), QStringLiteral("ftp"),
        QStringLiteral("http"), QStringLiteral("https"), QStringLiteral("javascript"),
        QStringLiteral("mailto"), QStringLiteral("tel"), QStringLiteral("ws"),
        QStringLiteral("wss")};
    const QString normalized = scheme.trimmed().toLower();
    if (!isValidDeepLinkScheme(normalized) || reservedSchemes.contains(normalized))
        return false;
    if (normalized == m_paymentReturnScheme)
        return true;
    QStringList schemes = m_deepLinkSchemes;
    if (!m_paymentReturnScheme.isEmpty()
        && m_paymentReturnScheme != QLatin1String("omegamorph"))
        schemes.removeAll(m_paymentReturnScheme);
    m_paymentReturnScheme = normalized;
    if (!schemes.contains(normalized))
        schemes.append(normalized);
    setDeepLinkSchemes(schemes);
    return true;
}

bool PlatformServices::openExternal(const QString &url)
{
    const QUrl validated = validatedExternalUrl(url);
    if (validated.isEmpty())
        return fail(QStringLiteral("open-external"), tr("The external URL is invalid or uses an untrusted transport."));
    if (!openSystemUrl(validated))
        return fail(QStringLiteral("open-external"), tr("No system browser accepted the request."));
    clearError();
    return true;
}

bool PlatformServices::openBrowser(const QString &url)
{
    return openExternal(url);
}

bool PlatformServices::openTrustedUrl(const QString &url, const QStringList &allowedHosts)
{
    const QUrl validated = validatedExternalUrl(url);
    if (validated.isEmpty())
        return fail(QStringLiteral("open-trusted-url"), tr("The external URL is invalid or uses an untrusted transport."));
    if (!isHostAllowed(validated, allowedHosts))
        return fail(QStringLiteral("open-trusted-url"), tr("The external URL host is not approved."));
    if (!openSystemUrl(validated))
        return fail(QStringLiteral("open-trusted-url"), tr("No system browser accepted the request."));
    clearError();
    return true;
}

bool PlatformServices::handleDeepLink(const QString &url)
{
    const QVariantMap parsed = parseDeepLink(url, m_deepLinkSchemes);
    if (!parsed.value(QStringLiteral("valid"), false).toBool()) {
        if (isForwardableAppLink(url)) {
            // Route links are validated by the application, which owns the
            // navigation rules; only the scheme is checked here.
            clearError();
            emit deepLinkReceived(url.trimmed());
            return true;
        }
        const QString reason = tr("The OmegaMorph deep link is invalid.");
        fail(QStringLiteral("deep-link"), reason);
        emit deepLinkRejected(reason);
        return false;
    }

    clearError();
    emit paymentReturnReceived(parsed.value(QStringLiteral("orderId")).toString(),
                              parsed.value(QStringLiteral("reference")).toString());
    return true;
}

bool PlatformServices::copyText(const QString &text)
{
    if (text.size() > kMaximumClipboardCharacters)
        return fail(QStringLiteral("copy-text"), tr("The text is too large for the system clipboard."));
#if defined(QT_NO_CLIPBOARD)
    return fail(QStringLiteral("copy-text"), tr("The system clipboard is unavailable."));
#else
    QClipboard *clipboard = systemClipboard();
    if (!clipboard)
        return fail(QStringLiteral("copy-text"), tr("The system clipboard is unavailable."));
    clipboard->setText(text, QClipboard::Clipboard);
    clearError();
    return true;
#endif
}

bool PlatformServices::copyToClipboard(const QString &text)
{
    return copyText(text);
}

bool PlatformServices::clearClipboard()
{
#if defined(QT_NO_CLIPBOARD)
    return fail(QStringLiteral("clear-clipboard"), tr("The system clipboard is unavailable."));
#else
    QClipboard *clipboard = systemClipboard();
    if (!clipboard)
        return fail(QStringLiteral("clear-clipboard"), tr("The system clipboard is unavailable."));
    clipboard->clear(QClipboard::Clipboard);
    clearError();
    return true;
#endif
}

bool PlatformServices::revealPath(const QString &path)
{
    if (!canRevealFiles())
        return fail(QStringLiteral("reveal-path"), tr("Revealing files is unavailable on this platform."));

    QString localPath = path.trimmed();
    if (localPath.isEmpty() || localPath.size() > 4096 || localPath.contains(QChar::Null))
        return fail(QStringLiteral("reveal-path"), tr("The local file path is invalid."));

    if (localPath.startsWith(QStringLiteral("file:"), Qt::CaseInsensitive)) {
        const QUrl url(localPath, QUrl::StrictMode);
        if (!url.isValid() || url.scheme().toLower() != QLatin1String("file")
            || (!url.host().isEmpty() && url.host().compare(QStringLiteral("localhost"), Qt::CaseInsensitive) != 0)
            || hasUserInfo(url) || url.port() != -1 || url.hasQuery() || url.hasFragment()) {
            return fail(QStringLiteral("reveal-path"), tr("Only local file URLs can be revealed."));
        }
        // QUrl preserves even the localhost authority as a UNC-style prefix
        // ("//localhost/path"). The authority was validated above, so remove
        // it before conversion instead of mistaking this local URL for a share.
        QUrl localUrl = url;
        localUrl.setHost(QString());
        localPath = localUrl.toLocalFile();
        if (localPath.isEmpty() || localPath.size() > 4096 || localPath.contains(QChar::Null))
            return fail(QStringLiteral("reveal-path"), tr("The local file path is invalid."));
    } else if (localPath.contains(QStringLiteral("://"))) {
        return fail(QStringLiteral("reveal-path"), tr("Only local file paths can be revealed."));
    }

    if (localPath.startsWith(QStringLiteral("\\\\")) || localPath.startsWith(QStringLiteral("//")))
        return fail(QStringLiteral("reveal-path"), tr("Network paths cannot be revealed as local files."));
    if (!QDir::isAbsolutePath(localPath))
        return fail(QStringLiteral("reveal-path"), tr("An absolute local file path is required."));

    const QFileInfo requested(QDir::cleanPath(localPath));
    if (!requested.exists())
        return fail(QStringLiteral("reveal-path"), tr("The requested file or directory does not exist."));
    const QString canonicalPath = requested.canonicalFilePath();
    if (canonicalPath.isEmpty())
        return fail(QStringLiteral("reveal-path"), tr("The local file path cannot be resolved."));
    const QFileInfo canonical(canonicalPath);
    if (!canonical.exists() || !canonical.isAbsolute()
        || (!canonical.isFile() && !canonical.isDir())) {
        return fail(QStringLiteral("reveal-path"), tr("The local file path cannot be resolved."));
    }

    const bool opened = canonical.isDir() ? openLocalDirectory(canonicalPath) : revealNativeFile(canonicalPath);
    if (!opened)
        return fail(QStringLiteral("reveal-path"), tr("No system file manager accepted the request."));
    clearError();
    return true;
}

bool PlatformServices::reveal(const QString &path)
{
    return revealPath(path);
}

QString PlatformServices::lastError() const
{
    return m_lastError;
}

bool PlatformServices::fail(const QString &operation, const QString &reason)
{
    if (m_lastError != reason) {
        m_lastError = reason;
        emit lastErrorChanged();
    }
    emit operationFailed(operation, reason);
    return false;
}

void PlatformServices::clearError()
{
    if (m_lastError.isEmpty())
        return;
    m_lastError.clear();
    emit lastErrorChanged();
}

bool PlatformServices::revealNativeFile(const QString &path)
{
#if defined(Q_OS_WIN)
    QString executable;
    const QString systemRoot = QDir::fromNativeSeparators(qEnvironmentVariable("SystemRoot"));
    if (QDir::isAbsolutePath(systemRoot)) {
        executable = QStandardPaths::findExecutable(QStringLiteral("explorer.exe"), {systemRoot});
    }
    if (executable.isEmpty())
        executable = QStandardPaths::findExecutable(QStringLiteral("explorer.exe"));
    const QString nativePath = QDir::toNativeSeparators(path);
    if (executable.isEmpty() || nativePath.contains(QLatin1Char('"')))
        return false;

    // Explorer expects /select and the quoted path in one native argument.
    // QProcess::setArguments() would quote the entire switch when it contains
    // spaces, which Explorer does not interpret reliably.
    QProcess process;
    process.setProgram(executable);
    process.setNativeArguments(QStringLiteral("/select,\"%1\"").arg(nativePath));
    return process.startDetached();
#elif defined(Q_OS_MACOS)
    const QString executable = QStringLiteral("/usr/bin/open");
    const QFileInfo executableInfo(executable);
    return executableInfo.isFile() && executableInfo.isExecutable()
        && QProcess::startDetached(executable, {QStringLiteral("-R"), path});
#else
    return openLocalDirectory(QFileInfo(path).absolutePath());
#endif
}

bool PlatformServices::openLocalDirectory(const QString &path)
{
    if (!QFileInfo(path).isDir())
        return false;
    return openSystemUrl(QUrl::fromLocalFile(path));
}
