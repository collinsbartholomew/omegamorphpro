#include "Settings.h"

#include "DeviceIdentity.h"
#include "services/ApiClient.h"

#include <QByteArray>
#include <QDebug>
#include <QHostAddress>
#include <QRegularExpression>
#include <QSet>
#include <QStringList>
#include <QUrl>

#include <algorithm>
#include <memory>

#ifndef OMEGAMORPH_API_BASE_URL
#ifdef OMEGAMORPH_API_URL
#define OMEGAMORPH_API_BASE_URL OMEGAMORPH_API_URL
#else
#define OMEGAMORPH_API_BASE_URL ""
#endif
#endif

#ifndef OMEGAMORPH_PRODUCT_ID
#define OMEGAMORPH_PRODUCT_ID "secondary"
#endif

#ifndef OMEGAMORPH_ENABLE_RTC
#define OMEGAMORPH_ENABLE_RTC 0
#endif

#ifndef OMEGAMORPH_ENABLE_STREAM_SERVER
#define OMEGAMORPH_ENABLE_STREAM_SERVER 1
#endif

#ifndef OMEGAMORPH_ENABLE_RECORDING
#define OMEGAMORPH_ENABLE_RECORDING 0
#endif

#ifndef OMEGAMORPH_ENABLE_GLOBAL_SHORTCUTS
#define OMEGAMORPH_ENABLE_GLOBAL_SHORTCUTS 0
#endif

namespace {
constexpr qsizetype kMaximumGenericValueBytes = 64 * 1024;
constexpr int kMaximumGenericContainerDepth = 8;
constexpr int kMaximumGenericContainerElements = 256;
constexpr bool kRtcBuildEnabled = OMEGAMORPH_ENABLE_RTC != 0;
constexpr bool kStreamServerBuildEnabled = OMEGAMORPH_ENABLE_STREAM_SERVER != 0;
constexpr bool kRecordingBuildEnabled = OMEGAMORPH_ENABLE_RECORDING != 0;
constexpr bool kGlobalShortcutsBuildEnabled = OMEGAMORPH_ENABLE_GLOBAL_SHORTCUTS != 0;

bool containsUnsafeUrlCharacters(const QString &value)
{
    return std::any_of(value.cbegin(), value.cend(), [](const QChar character) {
        const ushort code = character.unicode();
        return code < 32 || (code >= 127 && code <= 159)
            || character.isSpace() || character == QLatin1Char('\\');
    });
}

bool normalizeHost(const QUrl &url, QString *normalizedHost, bool *loopback)
{
    const QString host = url.host();
    if (host.isEmpty() || host.size() > 253 || host.endsWith(QLatin1Char('.')))
        return false;

    QHostAddress address;
    if (address.setAddress(host)) {
        *normalizedHost = address.toString().toLower();
        *loopback = address.isLoopback();
        return true;
    }

    if (host.contains(QLatin1Char(':')))
        return false;

    const QByteArray ace = QUrl::toAce(host);
    if (ace.isEmpty() || ace.size() > 253)
        return false;

    const QString normalized = QString::fromLatin1(ace).toLower();
    const QStringList labels = normalized.split(QLatin1Char('.'), Qt::KeepEmptyParts);
    static const QRegularExpression labelExpression(QStringLiteral("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"));
    for (const QString &label : labels) {
        if (!labelExpression.match(label).hasMatch())
            return false;
    }

    *normalizedHost = normalized;
    *loopback = normalized == QLatin1String("localhost");
    return true;
}

bool consumeGenericBudget(qsizetype amount, qsizetype *remaining)
{
    if (amount < 0 || amount > *remaining)
        return false;
    *remaining -= amount;
    return true;
}

bool isValidGenericString(const QString &value, qsizetype *remaining)
{
    if (value.size() > kMaximumGenericValueBytes)
        return false;
    const QByteArray encoded = value.toUtf8();
    return QString::fromUtf8(encoded) == value
        && consumeGenericBudget(encoded.size() + 1, remaining);
}

bool isValidGenericValue(const QVariant &value, qsizetype *remaining, int depth = 0)
{
    if (!value.isValid() || depth > kMaximumGenericContainerDepth
        || !consumeGenericBudget(1, remaining)) {
        return false;
    }

    switch (value.metaType().id()) {
    case QMetaType::Bool:
    case QMetaType::Int:
    case QMetaType::UInt:
    case QMetaType::LongLong:
    case QMetaType::ULongLong:
    case QMetaType::Float:
    case QMetaType::Double:
        return true;
    case QMetaType::QString:
        return isValidGenericString(value.toString(), remaining);
    case QMetaType::QByteArray:
        return consumeGenericBudget(value.toByteArray().size(), remaining);
    case QMetaType::QStringList: {
        const QStringList values = value.toStringList();
        if (values.size() > kMaximumGenericContainerElements)
            return false;
        for (const QString &entry : values) {
            if (!isValidGenericString(entry, remaining))
                return false;
        }
        return true;
    }
    case QMetaType::QVariantList: {
        const QVariantList values = value.toList();
        if (values.size() > kMaximumGenericContainerElements)
            return false;
        for (const QVariant &entry : values) {
            if (!isValidGenericValue(entry, remaining, depth + 1))
                return false;
        }
        return true;
    }
    case QMetaType::QVariantMap: {
        const QVariantMap values = value.toMap();
        if (values.size() > kMaximumGenericContainerElements)
            return false;
        for (auto iterator = values.cbegin(); iterator != values.cend(); ++iterator) {
            if (iterator.key().size() > 128
                || !isValidGenericString(iterator.key(), remaining)
                || !isValidGenericValue(iterator.value(), remaining, depth + 1)) {
                return false;
            }
        }
        return true;
    }
    default:
        return false;
    }
}

bool isValidGenericValue(const QVariant &value)
{
    qsizetype remaining = kMaximumGenericValueBytes;
    return isValidGenericValue(value, &remaining);
}

QVariantMap defaultFeatures()
{
    return {
        {QStringLiteral("google_oauth"), false},
        {QStringLiteral("otp_auth"), false},
        {QStringLiteral("password_auth"), true},
        {QStringLiteral("catalog"), false},
        {QStringLiteral("license_keys"), true},
        {QStringLiteral("obs_mjpeg"), true},
        {QStringLiteral("recording"), false},
        {QStringLiteral("referrals"), true},
        {QStringLiteral("crypto_payments"), false},
        {QStringLiteral("access_gate"), true},
        {QStringLiteral("starter_activation"), true},
    };
}

bool isFeatureName(const QString &name)
{
    static const QRegularExpression expression(QStringLiteral("^[a-z][a-z0-9_]{0,63}$"));
    return expression.match(name).hasMatch();
}

bool isRecordingQuality(const QString &quality)
{
    return quality == QLatin1String("balanced") || quality == QLatin1String("high");
}
}

Settings::Settings(QObject *parent)
    : QObject(parent)
    , m_settings(std::make_unique<QSettings>(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph")))
    , m_features(defaultFeatures())
{
    // Keys must stay in the application scope on every platform (INI file on
    // Unix, plist on macOS, registry on Windows); without this, QSettings may
    // silently fall back to organization-level storage shared with other
    // OmegaMorph builds.
    m_settings->setFallbacksEnabled(false);
    if (m_settings->status() != QSettings::NoError) {
        qWarning() << "OmegaMorph settings storage is not usable:" << m_settings->fileName()
                   << "status" << int(m_settings->status());
    }
}

void Settings::reloadSettings()
{
    m_storageRecoveryNeeded = false;
    m_settings = std::make_unique<QSettings>(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    // The handle may still refuse writes (locked profile, transient crypto
    // error); writes re-evaluate the status on every attempt.
    m_settings->setFallbacksEnabled(false);
    if (m_settings->status() != QSettings::NoError) {
        qWarning() << "OmegaMorph settings storage is not usable:" << m_settings->fileName()
                   << "status" << int(m_settings->status());
    }
}

QString Settings::appName()
{
    return QStringLiteral("OmegaMorph");
}

QString Settings::organizationName()
{
    return QStringLiteral("OmegaMorph");
}

QString Settings::appVersion()
{
    return DeviceIdentity::appVersion();
}

QString Settings::productId() const
{
    return buildProductId();
}

QString Settings::normalizeApiBaseUrl(const QString &raw)
{
    const QString value = raw.trimmed();
    if (value.isEmpty() || value.size() > 2048 || containsUnsafeUrlCharacters(value))
        return {};

    QUrl url(value, QUrl::StrictMode);
    if (!url.isValid() || url.isRelative() || !url.userInfo().isEmpty()
        || url.hasQuery() || url.hasFragment()) {
        return {};
    }

    const QString scheme = url.scheme().toLower();
    if (scheme != QLatin1String("http") && scheme != QLatin1String("https"))
        return {};
    if (url.path() != QLatin1String("/") && !url.path().isEmpty())
        return {};

    const int port = url.port();
    if (port != -1 && (port < 1 || port > 65535))
        return {};

    QString host;
    bool loopback = false;
    if (!normalizeHost(url, &host, &loopback))
        return {};
    if (scheme == QLatin1String("http") && !loopback)
        return {};

    url.setScheme(scheme);
    url.setHost(host);
    url.setPath(QString());
    if ((scheme == QLatin1String("http") && port == 80)
        || (scheme == QLatin1String("https") && port == 443)) {
        url.setPort(-1);
    }

    const QString normalized = url.toString(QUrl::FullyEncoded);
    return normalized.size() <= 2048 ? normalized : QString();
}

bool Settings::isValidApiBaseUrl(const QString &raw)
{
    return !normalizeApiBaseUrl(raw).isEmpty();
}

QString Settings::normalizeProductId(const QString &raw)
{
    // Product tenancy (which aliases belong to the primary product, which ids
    // are valid custom slots) is owned by ApiClient and applied by the main
    // bootstrap. Settings delegates instead of restating the rules so the
    // persisted configuration and bootstrap validation can never disagree;
    // every valid custom id normalizes unchanged, primary aliases are rejected.
    return ApiClient::isValidProductId(raw) ? raw.trimmed().toLower() : QString();
}

bool Settings::isValidProductId(const QString &raw)
{
    return !normalizeProductId(raw).isEmpty();
}

QString Settings::buildApiBaseUrl()
{
    return normalizeApiBaseUrl(QStringLiteral(OMEGAMORPH_API_BASE_URL));
}

QString Settings::buildProductId()
{
    return normalizeProductId(QStringLiteral(OMEGAMORPH_PRODUCT_ID));
}

bool Settings::envApiUrlOverrideActive()
{
    return qEnvironmentVariableIsSet("OMEGAMORPH_API_URL")
        && !normalizeApiBaseUrl(qEnvironmentVariable("OMEGAMORPH_API_URL")).isEmpty();
}

QString Settings::apiBaseUrl() const
{
    if (qEnvironmentVariableIsSet("OMEGAMORPH_API_URL"))
        return normalizeApiBaseUrl(qEnvironmentVariable("OMEGAMORPH_API_URL"));

    if (readBool(*m_settings, QStringLiteral("api/baseUrlUserSet"), false)) {
        const QString saved = normalizeApiBaseUrl(m_settings->value(QStringLiteral("api/baseUrl")).toString());
        if (!saved.isEmpty())
            return saved;
    }

    return buildApiBaseUrl();
}

bool Settings::apiUrlReadOnly() const
{
    return qEnvironmentVariableIsSet("OMEGAMORPH_API_URL");
}

void Settings::setApiBaseUrl(const QString &url)
{
    trySetApiBaseUrl(url);
}

bool Settings::trySetApiBaseUrl(const QString &url)
{
    if (apiUrlReadOnly())
        return false;

    const QString normalized = normalizeApiBaseUrl(url);
    if (normalized.isEmpty())
        return false;

    if (m_storageRecoveryNeeded)
        reloadSettings();

    const QString previous = apiBaseUrl();
    const bool hadSavedUrl = m_settings->contains(QStringLiteral("api/baseUrl"));
    const QVariant savedUrl = m_settings->value(QStringLiteral("api/baseUrl"));
    const bool hadUserSetFlag = m_settings->contains(QStringLiteral("api/baseUrlUserSet"));
    const QVariant userSetFlag = m_settings->value(QStringLiteral("api/baseUrlUserSet"));

    m_settings->setValue(QStringLiteral("api/baseUrl"), normalized);
    m_settings->setValue(QStringLiteral("api/baseUrlUserSet"), true);
    m_settings->sync();
    if (m_settings->status() != QSettings::NoError) {
        // The write never reached durable storage; restore the in-memory cache
        // so it keeps matching what is actually persisted on disk.
        m_storageRecoveryNeeded = true;
        if (hadSavedUrl)
            m_settings->setValue(QStringLiteral("api/baseUrl"), savedUrl);
        else
            m_settings->remove(QStringLiteral("api/baseUrl"));
        if (hadUserSetFlag)
            m_settings->setValue(QStringLiteral("api/baseUrlUserSet"), userSetFlag);
        else
            m_settings->remove(QStringLiteral("api/baseUrlUserSet"));
        return false;
    }

    m_storageRecoveryNeeded = false;

    if (previous != normalized)
        emit apiBaseUrlChanged();
    emit settingChanged(QStringLiteral("api/baseUrl"));
    emit configurationChanged();
    emit configChanged();
    return true;
}

bool Settings::resetApiBaseUrl()
{
    if (apiUrlReadOnly())
        return false;

    if (m_storageRecoveryNeeded)
        reloadSettings();

    const QString previous = apiBaseUrl();
    const bool existed = m_settings->contains(QStringLiteral("api/baseUrl"))
        || m_settings->contains(QStringLiteral("api/baseUrlUserSet"));
    if (!existed)
        return true;

    const bool hadSavedUrl = m_settings->contains(QStringLiteral("api/baseUrl"));
    const QVariant savedUrl = m_settings->value(QStringLiteral("api/baseUrl"));
    const bool hadUserSetFlag = m_settings->contains(QStringLiteral("api/baseUrlUserSet"));
    const QVariant userSetFlag = m_settings->value(QStringLiteral("api/baseUrlUserSet"));

    m_settings->remove(QStringLiteral("api/baseUrl"));
    m_settings->remove(QStringLiteral("api/baseUrlUserSet"));
    m_settings->sync();
    if (m_settings->status() != QSettings::NoError) {
        // Restoration keeps the in-memory cache consistent with the persisted
        // state that could not be cleared.
        m_storageRecoveryNeeded = true;
        if (hadSavedUrl)
            m_settings->setValue(QStringLiteral("api/baseUrl"), savedUrl);
        if (hadUserSetFlag)
            m_settings->setValue(QStringLiteral("api/baseUrlUserSet"), userSetFlag);
        return false;
    }

    m_storageRecoveryNeeded = false;

    if (previous != apiBaseUrl())
        emit apiBaseUrlChanged();
    emit settingChanged(QStringLiteral("api/baseUrl"));
    emit configurationChanged();
    emit configChanged();
    return true;
}

bool Settings::configurationValid() const
{
    return !productId().isEmpty() && !apiBaseUrl().isEmpty();
}

QString Settings::configurationError() const
{
    if (productId().isEmpty())
        return tr("The build product identifier is invalid.");
    if (qEnvironmentVariableIsSet("OMEGAMORPH_API_URL")
        && normalizeApiBaseUrl(qEnvironmentVariable("OMEGAMORPH_API_URL")).isEmpty()) {
        return tr("OMEGAMORPH_API_URL is not a valid API origin.");
    }
    if (buildApiBaseUrl().isEmpty() && apiBaseUrl().isEmpty())
        return tr("The configured build API origin is invalid.");
    if (apiBaseUrl().isEmpty())
        return tr("No valid API origin is configured.");
    return {};
}

QVariantMap Settings::features() const
{
    return m_features;
}

void Settings::applyBootstrapFeatures(const QVariantMap &features)
{
    if (features.size() > 64)
        return;

    QVariantMap updated = defaultFeatures();
    for (auto iterator = features.cbegin(); iterator != features.cend(); ++iterator) {
        if (!isFeatureName(iterator.key()) || iterator.value().metaType().id() != QMetaType::Bool)
            return;
        updated.insert(iterator.key(), iterator.value());
    }

    if (updated == m_features)
        return;
    m_features = updated;
    emit featuresChanged();
}

bool Settings::hasFeature(const QString &name) const
{
    return isFeatureName(name) && m_features.value(name, false).toBool();
}

QVariantMap Settings::capabilities() const
{
    const bool desktop = isDesktopPlatform();
    const bool mobile = isMobilePlatform();
    const bool nativePlatform = desktop || mobile;
#if defined(QT_NO_DESKTOPSERVICES)
    const bool systemBrowser = false;
    const bool revealFiles = false;
#else
    const bool systemBrowser = nativePlatform;
    const bool revealFiles = desktop;
#endif
#if defined(QT_NO_CLIPBOARD)
    const bool clipboard = false;
#else
    const bool clipboard = nativePlatform;
#endif
    return capabilityProfile(desktop, mobile, systemBrowser, clipboard, revealFiles);
}

QVariantMap Settings::capabilityProfile(bool desktop, bool mobile, bool systemBrowser,
                                        bool clipboard, bool revealFiles)
{
    const bool rtc = rtcEnabled();
    return {
        {QStringLiteral("desktop"), desktop},
        {QStringLiteral("mobile"), mobile},
        {QStringLiteral("rtc"), rtc},
        {QStringLiteral("obs_mjpeg"), desktop && rtc && kStreamServerBuildEnabled},
        {QStringLiteral("recording"), kRecordingBuildEnabled},
        {QStringLiteral("native_window"), desktop},
        {QStringLiteral("global_shortcuts"), desktop && kGlobalShortcutsBuildEnabled},
        {QStringLiteral("rich_camera_controls"), desktop && rtc},
        {QStringLiteral("safe_area"), mobile},
        // QtQuick.Dialogs uses the host dialog on desktop and its QML fallback
        // on Android/iOS. Mobile native picker forwarding is not implemented.
        {QStringLiteral("native_file_pickers"), desktop},
        {QStringLiteral("background_suspension"), mobile},
        {QStringLiteral("system_browser"), systemBrowser},
        // Desktop delivery is wired. Android VIEW/onNewIntent and a custom
        // iOS application delegate are not, so mobile delivery is not claimed.
        {QStringLiteral("deep_links"), desktop},
        {QStringLiteral("clipboard"), clipboard},
        {QStringLiteral("reveal_files"), revealFiles},
    };
}

bool Settings::hasCapability(const QString &name) const
{
    return capabilities().value(name, false).toBool();
}

QString Settings::capabilityUnavailableReason(const QString &name) const
{
    if (hasCapability(name))
        return {};
    if (name == QLatin1String("rtc"))
        return tr("Realtime media support is disabled in this build.");
    if (name == QLatin1String("obs_mjpeg"))
        return tr("OBS and MJPEG output are unavailable on this platform or in this build.");
    if (name == QLatin1String("recording"))
        return tr("Recording support is disabled in this build.");
    if (name == QLatin1String("global_shortcuts"))
        return tr("Global shortcuts are unavailable on this platform or in this build.");
    if (name == QLatin1String("reveal_files"))
        return tr("Revealing files is unavailable on this platform.");
    if (name == QLatin1String("native_file_pickers"))
        return tr("Native file pickers are unavailable on this platform.");
    if (name == QLatin1String("deep_links"))
        return tr("Deep link delivery is available only on desktop platforms.");
    if (name == QLatin1String("safe_area") || name == QLatin1String("background_suspension"))
        return tr("This capability is available only on mobile platforms.");
    if (name == QLatin1String("native_window") || name == QLatin1String("rich_camera_controls"))
        return tr("This capability requires a supported desktop realtime build.");
    return tr("The requested capability is unavailable.");
}

bool Settings::rtcEnabled()
{
    return kRtcBuildEnabled;
}

bool Settings::isDesktopPlatform()
{
#if defined(Q_OS_ANDROID) || defined(Q_OS_IOS)
    return false;
#elif defined(Q_OS_WIN) || defined(Q_OS_MACOS) || defined(Q_OS_LINUX) || defined(Q_OS_OPENBSD) || defined(Q_OS_UNIX)
    return true;
#else
    return false;
#endif
}

bool Settings::isMobilePlatform()
{
#if defined(Q_OS_ANDROID) || defined(Q_OS_IOS)
    return true;
#else
    return false;
#endif
}

bool Settings::isValidModelId(const QString &model)
{
    static const QRegularExpression expression(QStringLiteral("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"));
    return expression.match(model).hasMatch();
}

QString Settings::defaultModel() const
{
    const QString saved = m_settings->value(QStringLiteral("models/default")).toString().trimmed();
    if (isValidModelId(saved))
        return saved;
    return isValidModelId(m_serverDefaultModel) ? m_serverDefaultModel : QString();
}

void Settings::setDefaultModel(const QString &model)
{
    const QString normalized = model.trimmed();
    if (!isValidModelId(normalized))
        return;

    const QString saved = m_settings->value(QStringLiteral("models/default")).toString().trimmed();
    if (saved == normalized)
        return;

    const QString previous = defaultModel();
    if (!writeValue(QStringLiteral("models/default"), normalized))
        return;
    if (previous != defaultModel())
        emit defaultModelChanged();
}

void Settings::setServerDefaultModel(const QString &model)
{
    const QString normalized = model.trimmed();
    if (!normalized.isEmpty() && !isValidModelId(normalized))
        return;
    if (normalized == m_serverDefaultModel)
        return;

    const QString previous = defaultModel();
    m_serverDefaultModel = normalized;
    if (previous != defaultModel())
        emit defaultModelChanged();
}

bool Settings::isValidLanguage(const QString &language)
{
    static const QRegularExpression expression(QStringLiteral("^[A-Za-z]{2,8}(?:[-_][A-Za-z0-9]{1,8}){0,3}$"));
    return expression.match(language).hasMatch();
}

QString Settings::language() const
{
    const QString saved = m_settings->value(QStringLiteral("ui/language"), QStringLiteral("en")).toString().trimmed();
    return isValidLanguage(saved) ? saved : QStringLiteral("en");
}

void Settings::setLanguage(const QString &language)
{
    const QString normalized = language.trimmed();
    if (!isValidLanguage(normalized) || normalized == this->language())
        return;
    if (!writeValue(QStringLiteral("ui/language"), normalized))
        return;
    emit languageChanged();
}

bool Settings::startWithCamera() const
{
    return readBool(*m_settings, QStringLiteral("camera/startWithCamera"), true);
}

void Settings::setStartWithCamera(bool enabled)
{
    if (startWithCamera() == enabled || !writeValue(QStringLiteral("camera/startWithCamera"), enabled))
        return;
    emit startWithCameraChanged();
}

bool Settings::mirrorCamera() const
{
    return readBool(*m_settings, QStringLiteral("camera/mirror"), true);
}

void Settings::setMirrorCamera(bool enabled)
{
    if (mirrorCamera() == enabled || !writeValue(QStringLiteral("camera/mirror"), enabled))
        return;
    emit mirrorCameraChanged();
}

bool Settings::autoRecord() const
{
    return readBool(*m_settings, QStringLiteral("recording/autoRecord"), false);
}

void Settings::setAutoRecord(bool enabled)
{
    if (autoRecord() == enabled || !writeValue(QStringLiteral("recording/autoRecord"), enabled))
        return;
    emit autoRecordChanged();
}

int Settings::streamPort() const
{
    bool ok = false;
    const int port = m_settings->value(QStringLiteral("stream/port"), 4789).toInt(&ok);
    return ok && port >= 1024 && port <= 65535 ? port : 4789;
}

void Settings::setStreamPort(int port)
{
    if (port < 1024 || port > 65535 || streamPort() == port)
        return;
    if (!writeValue(QStringLiteral("stream/port"), port))
        return;
    emit streamPortChanged();
}

bool Settings::productNotifications() const
{
    return readBool(*m_settings, QStringLiteral("notifications/product"), true);
}

void Settings::setProductNotifications(bool enabled)
{
    if (productNotifications() == enabled || !writeValue(QStringLiteral("notifications/product"), enabled))
        return;
    emit productNotificationsChanged();
}

bool Settings::desktopNotifications() const
{
    return readBool(*m_settings, QStringLiteral("notifications/desktop"), true);
}

void Settings::setDesktopNotifications(bool enabled)
{
    if (desktopNotifications() == enabled || !writeValue(QStringLiteral("notifications/desktop"), enabled))
        return;
    emit desktopNotificationsChanged();
}

bool Settings::onboardingDone() const
{
    return readBool(*m_settings, QStringLiteral("ui/onboardingDone"), false);
}

void Settings::setOnboardingDone(bool done)
{
    if (onboardingDone() == done || !writeValue(QStringLiteral("ui/onboardingDone"), done))
        return;
    emit onboardingDoneChanged();
}

QString Settings::recordingExtension() const
{
    const QString extension = m_settings->value(QStringLiteral("recording/extension"), QStringLiteral("mp4"))
                                  .toString().trimmed().toLower();
    static const QRegularExpression expression(QStringLiteral("^[a-z0-9]{1,8}$"));
    return expression.match(extension).hasMatch() ? extension : QStringLiteral("mp4");
}

void Settings::setRecordingExtension(const QString &extension)
{
    const QString normalized = extension.trimmed().toLower();
    static const QRegularExpression expression(QStringLiteral("^[a-z0-9]{1,8}$"));
    if (!expression.match(normalized).hasMatch() || recordingExtension() == normalized)
        return;
    if (!writeValue(QStringLiteral("recording/extension"), normalized))
        return;
    emit recordingExtensionChanged();
}

QString Settings::recordingQuality() const
{
    const QString quality = m_settings->value(QStringLiteral("recording/quality"), QStringLiteral("balanced"))
                                .toString().trimmed().toLower();
    return isRecordingQuality(quality) ? quality : QStringLiteral("balanced");
}

void Settings::setRecordingQuality(const QString &quality)
{
    const QString normalized = quality.trimmed().toLower();
    if (!isRecordingQuality(normalized) || recordingQuality() == normalized)
        return;
    if (!writeValue(QStringLiteral("recording/quality"), normalized))
        return;
    emit recordingQualityChanged();
}

bool Settings::isGenericKeyAllowed(const QString &key)
{
    static const QRegularExpression expression(
        QStringLiteral("^[A-Za-z][A-Za-z0-9_-]{0,31}(?:/[A-Za-z][A-Za-z0-9_-]{0,63}){1,3}$"));
    if (!expression.match(key).hasMatch())
        return false;

    static const QSet<QString> allowedGroups = {
        QStringLiteral("ui"),
        QStringLiteral("camera"),
        QStringLiteral("recording"),
        QStringLiteral("notifications"),
        QStringLiteral("session"),
        QStringLiteral("catalog"),
        QStringLiteral("workspace"),
        QStringLiteral("presets"),
    };
    const QStringList parts = key.split(QLatin1Char('/'));
    if (!allowedGroups.contains(parts.constFirst().toLower()))
        return false;

    static const QSet<QString> reservedNames = {
        QStringLiteral("api"), QStringLiteral("auth"), QStringLiteral("identity"),
        QStringLiteral("device"), QStringLiteral("secure"), QStringLiteral("security"),
        QStringLiteral("pending"), QStringLiteral("token"), QStringLiteral("secret"),
        QStringLiteral("password"), QStringLiteral("credential"), QStringLiteral("credentials"),
        QStringLiteral("key"), QStringLiteral("license"), QStringLiteral("licensekey"),
    };
    for (const QString &part : parts) {
        const QString lowered = part.toLower();
        if (reservedNames.contains(lowered) || lowered.contains(QStringLiteral("token"))
            || lowered.contains(QStringLiteral("secret")) || lowered.contains(QStringLiteral("password"))
            || lowered.contains(QStringLiteral("credential"))) {
            return false;
        }
    }
    return true;
}

QVariant Settings::value(const QString &key, const QVariant &defaultValue) const
{
    if (!isGenericKeyAllowed(key))
        return defaultValue;
    const QVariant stored = m_settings->value(key, defaultValue);
    return isValidGenericValue(stored) ? stored : defaultValue;
}

bool Settings::setValue(const QString &key, const QVariant &value)
{
    if (!isGenericKeyAllowed(key) || !isValidGenericValue(value))
        return false;
    return writeValue(key, value);
}

bool Settings::readBool(const QSettings &settings, const QString &key, bool fallback)
{
    const QVariant stored = settings.value(key);
    if (!stored.isValid())
        return fallback;
    if (stored.metaType().id() == QMetaType::Bool)
        return stored.toBool();
    const int type = stored.metaType().id();
    if (type == QMetaType::Int || type == QMetaType::UInt
        || type == QMetaType::LongLong || type == QMetaType::ULongLong) {
        const int value = stored.toInt();
        return value == 0 || value == 1 ? value == 1 : fallback;
    }
    if (type == QMetaType::QString) {
        const QString value = stored.toString().trimmed();
        if (value.compare(QStringLiteral("true"), Qt::CaseInsensitive) == 0 || value == QLatin1String("1"))
            return true;
        if (value.compare(QStringLiteral("false"), Qt::CaseInsensitive) == 0 || value == QLatin1String("0"))
            return false;
    }
    return fallback;
}

bool Settings::writeValue(const QString &key, const QVariant &value)
{
    // A previous sync failure leaves a sticky error status on the handle;
    // rebuild it before writing so recovered storage can accept writes again.
    if (m_storageRecoveryNeeded)
        reloadSettings();
    const bool existed = m_settings->contains(key);
    const QVariant previous = m_settings->value(key);
    m_settings->setValue(key, value);
    m_settings->sync();
    if (m_settings->status() != QSettings::NoError) {
        // Persistence failed (full disk, denied access, registry error); roll
        // back the cached write so reads stay consistent with durable state.
        m_storageRecoveryNeeded = true;
        if (existed)
            m_settings->setValue(key, previous);
        else
            m_settings->remove(key);
        return false;
    }
    m_storageRecoveryNeeded = false;
    emit settingChanged(key);
    emit configChanged();
    return true;
}
