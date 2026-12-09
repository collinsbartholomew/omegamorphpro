#include "settings_securestore_integration.h"

#include "core/DeviceIdentity.h"
#include "core/PlatformServices.h"
#include "core/SecureStore.h"
#include "core/Settings.h"
#include "models/PresetModel.h"
#include "services/ApiClient.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QSettings>
#include <QStandardPaths>
#include <QSysInfo>
#include <QUrl>
#include <QtTest/QtTest>

namespace {
constexpr qsizetype kMaximumSecretBytes = 256 * 1024;
constexpr qsizetype kMaximumGenericBytes = 64 * 1024;

const QStringList &integrationKeys()
{
    static const QStringList keys = {
        QStringLiteral("integration.roundtrip"),
        QStringLiteral("integration.limits"),
        QStringLiteral("integration.corruption"),
        QStringLiteral("integration.permissions"),
        QStringLiteral("integration.outage"),
        QStringLiteral("integration.coldvault"),
        QStringLiteral("integration.coldvault.other"),
        QStringLiteral("integration.nativeonly"),
        QStringLiteral("integration.nativeoutage"),
        QStringLiteral("integration.outage.cycles"),
        QStringLiteral("integration.corrupt.outage"),
        QStringLiteral("integration.nativechurn"),
        QStringLiteral("integration.nativecycles"),
    };
    return keys;
}

QString secureDirectory()
{
    const QString base = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    return base.isEmpty() ? QString() : QDir(base).filePath(QStringLiteral("secure"));
}

QString secureFilePath(const QString &key)
{
    const QByteArray digest = QCryptographicHash::hash(key.toUtf8(), QCryptographicHash::Sha256).toHex();
    return QDir(secureDirectory()).filePath(QString::fromLatin1(digest) + QStringLiteral(".vault"));
}

bool isFileBackend()
{
    const QString backend = SecureStore::backendName();
    return backend == QLatin1String("windows-dpapi")
        || backend == QLatin1String("aes-256-gcm-vault");
}

// Every ad-hoc application-scope store in this suite must stay confined to the
// application scope; the production classes disable fallbacks for the same
// reason (organization-scope values from other builds must not leak in).
void disableFallbacks(QSettings &settings)
{
    settings.setFallbacksEnabled(false);
}

void restoreEnvironment(const QByteArray &name, bool wasSet, const QByteArray &value)
{
    if (wasSet)
        qputenv(name.constData(), value);
    else
        qunsetenv(name.constData());
}

class EnvironmentGuard final
{
public:
    explicit EnvironmentGuard(const QByteArray &name)
        : m_name(name)
        , m_value(qgetenv(name.constData()))
        , m_wasSet(qEnvironmentVariableIsSet(name.constData()))
    {
    }

    ~EnvironmentGuard()
    {
        restoreEnvironment(m_name, m_wasSet, m_value);
    }

    void set(const QByteArray &value)
    {
        qputenv(m_name.constData(), value);
    }

    void unset()
    {
        qunsetenv(m_name.constData());
    }

    // Restores the value captured at construction without waiting for scope
    // exit; the destructor still guarantees restoration after every test.
    void restoreOriginal()
    {
        restoreEnvironment(m_name, m_wasSet, m_value);
    }

private:
    QByteArray m_name;
    QByteArray m_value;
    bool m_wasSet;
};

QFileDevice::Permissions groupAndOtherPermissions(const QFileInfo &info)
{
    return info.permissions()
        & (QFileDevice::ReadGroup | QFileDevice::WriteGroup | QFileDevice::ExeGroup
           | QFileDevice::ReadOther | QFileDevice::WriteOther | QFileDevice::ExeOther);
}

bool fileContains(const QString &path, const QByteArray &needle)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return false;
    return file.readAll().contains(needle);
}

bool vaultContains(const QByteArray &needle)
{
    QDirIterator iterator(secureDirectory(), QDir::Files | QDir::NoDotAndDotDot,
                          QDirIterator::Subdirectories);
    while (iterator.hasNext()) {
        if (fileContains(iterator.next(), needle))
            return true;
    }
    return false;
}

// Restores the original file permissions even when a QVERIFY aborts the test,
// so a blocked-storage case can never poison later tests in this binary.
struct PermissionGuard
{
    QString path;
    QFileDevice::Permissions permissions;
    bool active = true;

    ~PermissionGuard() { restore(); }

    void restore()
    {
        if (active) {
            QFile::setPermissions(path, permissions);
            active = false;
        }
    }
};
}

void SettingsSecureStoreIntegrationTest::initTestCase()
{
    QVERIFY(m_temporary.isValid());
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorph"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("omegamorph.local"));
    QCoreApplication::setApplicationName(QStringLiteral("OmegaMorph"));

    // The environment must be redirected before any QSettings path or format
    // configuration: QSettings resolves and caches its storage locations on the
    // first path-table mutation, so configuring paths first would pin the suite
    // to the developer's real configuration directory (and clear() it).
    m_hadHome = qEnvironmentVariableIsSet("HOME");
    m_previousHome = qgetenv("HOME");
    m_hadDataHome = qEnvironmentVariableIsSet("XDG_DATA_HOME");
    m_previousDataHome = qgetenv("XDG_DATA_HOME");
    m_hadConfigHome = qEnvironmentVariableIsSet("XDG_CONFIG_HOME");
    m_previousConfigHome = qgetenv("XDG_CONFIG_HOME");
    m_hadApiUrl = qEnvironmentVariableIsSet("OMEGAMORPH_API_URL");
    m_previousApiUrl = qgetenv("OMEGAMORPH_API_URL");

    qputenv("HOME", QFile::encodeName(m_temporary.filePath(QStringLiteral("home"))));
    qputenv("XDG_DATA_HOME", QFile::encodeName(m_temporary.filePath(QStringLiteral("data"))));
    qputenv("XDG_CONFIG_HOME", QFile::encodeName(m_temporary.filePath(QStringLiteral("config"))));
    qunsetenv("OMEGAMORPH_API_URL");
    QVERIFY(QDir().mkpath(m_temporary.filePath(QStringLiteral("home"))));

    m_previousSettingsFormat = static_cast<int>(QSettings::defaultFormat());
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope,
                       m_temporary.filePath(QStringLiteral("settings")));
}

void SettingsSecureStoreIntegrationTest::init()
{
#if defined(OMEGAMORPH_SECURESTORE_NATIVE_TEST_DOUBLE)
    secureStoreTestNativeReset();
#endif
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    disableFallbacks(settings);
    settings.clear();
    settings.sync();
    QCOMPARE(settings.status(), QSettings::NoError);
    for (const QString &key : integrationKeys())
        SecureStore::remove(key);
}

void SettingsSecureStoreIntegrationTest::apiUrlNormalization_data()
{
    QTest::addColumn<QString>("input");
    QTest::addColumn<QString>("expected");
    QTest::newRow("trim-and-default-port") << QStringLiteral(" HTTPS://Example.COM:443/ ")
                                           << QStringLiteral("https://" "example.com");
    QTest::newRow("loopback-http") << QStringLiteral("http://LOCALHOST:8080/")
                                   << QStringLiteral("http://localhost:8080");
    QTest::newRow("ipv6-loopback") << QStringLiteral("http://" "[::1]:80")
                                   << QStringLiteral("http://" "[::1]");
    QTest::newRow("international-host") << QStringLiteral("https://" "bücher.example")
                                        << QStringLiteral("https://" "xn--bcher-kva.example");
    QTest::newRow("non-default-port") << QStringLiteral("https://" "example.com:8443/")
                                      << QStringLiteral("https://" "example.com:8443");
}

void SettingsSecureStoreIntegrationTest::apiUrlNormalization()
{
    QFETCH(QString, input);
    QFETCH(QString, expected);
    QCOMPARE(Settings::normalizeApiBaseUrl(input), expected);
    QCOMPARE(Settings::isValidApiBaseUrl(input), !expected.isEmpty());
}

void SettingsSecureStoreIntegrationTest::apiUrlRejection_data()
{
    QTest::addColumn<QString>("input");
    QTest::newRow("empty") << QString();
    QTest::newRow("relative") << QStringLiteral("api.example.com");
    QTest::newRow("remote-plaintext") << QStringLiteral("http://" "example.com");
    QTest::newRow("plaintext-lookalike-host") << QStringLiteral("http://" "127.0.0.1.example.com");
    QTest::newRow("unsupported-scheme") << QStringLiteral("file:///tmp/api");
    QTest::newRow("credentials") << QStringLiteral("https://" "user:password@example.com");
    QTest::newRow("path") << QStringLiteral("https://" "example.com/api");
    QTest::newRow("encoded-path") << QStringLiteral("https://" "example.com/%2e%2e");
    QTest::newRow("query") << QStringLiteral("https://" "example.com/?token=value");
    QTest::newRow("fragment") << QStringLiteral("https://" "example.com/#fragment");
    QTest::newRow("backslash") << QStringLiteral("https://" "example.com\\@attacker.example");
    QTest::newRow("embedded-control") << QStringLiteral("https://" "example.com\n@attacker.example");
    QTest::newRow("zero-port") << QStringLiteral("https://" "example.com:0");
    QTest::newRow("large-port") << QStringLiteral("https://" "example.com:65536");
    QTest::newRow("trailing-dot") << QStringLiteral("https://" "example.com.");
    QTest::newRow("empty-label") << QStringLiteral("https://" "example..com");
    QTest::newRow("invalid-label") << QStringLiteral("https://" "-example.com");
    QTest::newRow("oversized") << QStringLiteral("https://" "") + QString(2049, QLatin1Char('a'));
}

void SettingsSecureStoreIntegrationTest::apiUrlRejection()
{
    QFETCH(QString, input);
    QVERIFY(Settings::normalizeApiBaseUrl(input).isEmpty());
    QVERIFY(!Settings::isValidApiBaseUrl(input));
}

void SettingsSecureStoreIntegrationTest::productIdValidation()
{
    QCOMPARE(Settings::normalizeProductId(QStringLiteral(" Secondary ")), QStringLiteral("secondary"));
    QCOMPARE(Settings::normalizeProductId(QStringLiteral("My_Product-2")), QStringLiteral("my_product-2"));
    QVERIFY(Settings::isValidProductId(QString(63, QLatin1Char('a'))));
    for (const QString &invalid : {QString(), QStringLiteral("livemorph"), QStringLiteral("LM"),
                                  QStringLiteral("morph"), QStringLiteral("live-morph"),
                                  QStringLiteral("bad.id"), QStringLiteral("bad/id"),
                                  QStringLiteral("two words"), QStringLiteral("éclair"),
                                  QString(65, QLatin1Char('a'))}) {
        QVERIFY(!Settings::isValidProductId(invalid));
    }
    QVERIFY(Settings::isValidProductId(Settings::buildProductId()));
    QVERIFY(!Settings::buildApiBaseUrl().isEmpty());
}

void SettingsSecureStoreIntegrationTest::productIdentityMatchesApiClientContract()
{
    // Settings must apply exactly the product-tenancy rules owned by ApiClient
    // (the helper the main bootstrap validates through): primary aliases are
    // rejected, valid custom secondary ids are never blocked, and the two
    // validators can never disagree about a normalized id.
    const QStringList ids = {
        QStringLiteral("secondary"), QStringLiteral(" Secondary "), QStringLiteral("SEC"),
        QStringLiteral("custom-slot"), QStringLiteral("renamed-secondary"), QStringLiteral("p2"),
        QStringLiteral("livemorph"), QStringLiteral("lm"), QStringLiteral("morph"),
        QStringLiteral("live-morph"), QStringLiteral("livemorph2"), QStringLiteral("2nd-product"),
        QStringLiteral("bad.id"), QStringLiteral("bad/id"), QStringLiteral("two words"),
        QStringLiteral(""), QStringLiteral("secondary_7"), QStringLiteral("a"),
    };
    for (const QString &id : ids) {
        const QString normalized = Settings::normalizeProductId(id);
        const bool settingsValid = Settings::isValidProductId(id);
        const bool apiValid = ApiClient::isValidProductId(id);
        QVERIFY2(settingsValid == apiValid,
                 qPrintable(QStringLiteral("product id '%1' disagrees with ApiClient (%2 vs %3)")
                                .arg(id).arg(settingsValid).arg(apiValid)));
        QVERIFY(settingsValid == !normalized.isEmpty());
    }
    // A primary alias must stay invalid through Settings, not just ApiClient.
    for (const QString &alias : {QStringLiteral("livemorph"), QStringLiteral("LM"),
                                QStringLiteral("morph"), QStringLiteral("live-morph")}) {
        QVERIFY(Settings::normalizeProductId(alias).isEmpty());
        QVERIFY(!Settings::isValidProductId(alias));
        QVERIFY(!ApiClient::isValidProductId(alias));
    }
    // Valid custom ids normalize unchanged (trimmed, lowercased).
    QCOMPARE(Settings::normalizeProductId(QStringLiteral("Custom-Slot")), QStringLiteral("custom-slot"));
    QCOMPARE(Settings::normalizeProductId(QStringLiteral(" renamed-secondary ")),
             QStringLiteral("renamed-secondary"));
}

void SettingsSecureStoreIntegrationTest::environmentPrecedenceAndInvalidConfiguration()
{
    EnvironmentGuard environment(QByteArrayLiteral("OMEGAMORPH_API_URL"));
    environment.unset();

    Settings settings;
    QVERIFY(settings.configurationValid());
    QVERIFY(settings.trySetApiBaseUrl(QStringLiteral("https://" "saved.example.com/")));
    QCOMPARE(settings.apiBaseUrl(), QStringLiteral("https://" "saved.example.com"));

    environment.set(QByteArrayLiteral("http://127.0.0.1:3874/"));
    QCOMPARE(settings.apiBaseUrl(), QStringLiteral("http://127.0.0.1:3874"));
    QVERIFY(settings.apiUrlReadOnly());
    QVERIFY(Settings::envApiUrlOverrideActive());
    QVERIFY(!settings.trySetApiBaseUrl(QStringLiteral("https://" "attacker.example")));
    QVERIFY(!settings.resetApiBaseUrl());

    environment.set(QByteArrayLiteral("http://" "remote.example.com"));
    QVERIFY(settings.apiBaseUrl().isEmpty());
    QVERIFY(!settings.configurationValid());
    QVERIFY(settings.apiUrlReadOnly());
    QVERIFY(!Settings::envApiUrlOverrideActive());
    QVERIFY(settings.configurationError().contains(QStringLiteral("OMEGAMORPH_API_URL")));

    environment.unset();
    QCOMPARE(settings.apiBaseUrl(), QStringLiteral("https://" "saved.example.com"));
    QVERIFY(settings.configurationValid());
    QVERIFY(settings.resetApiBaseUrl());
    QCOMPARE(settings.apiBaseUrl(), Settings::buildApiBaseUrl());
}

void SettingsSecureStoreIntegrationTest::settingsRoundTripAndBootstrap()
{
    Settings settings;
    settings.setServerDefaultModel(QStringLiteral("lucy-2.6"));
    QCOMPARE(settings.defaultModel(), QStringLiteral("lucy-2.6"));
    settings.setDefaultModel(QStringLiteral(" lucy-2.5 "));
    settings.setLanguage(QStringLiteral("en-GB"));
    settings.setStartWithCamera(false);
    settings.setMirrorCamera(false);
    settings.setAutoRecord(true);
    settings.setStreamPort(12345);
    settings.setProductNotifications(false);
    settings.setDesktopNotifications(false);
    settings.setOnboardingDone(true);
    settings.setRecordingExtension(QStringLiteral("WEBM"));
    settings.setRecordingQuality(QStringLiteral("HIGH"));

    Settings reloaded;
    QCOMPARE(reloaded.defaultModel(), QStringLiteral("lucy-2.5"));
    QCOMPARE(reloaded.language(), QStringLiteral("en-GB"));
    QVERIFY(!reloaded.startWithCamera());
    QVERIFY(!reloaded.mirrorCamera());
    QVERIFY(reloaded.autoRecord());
    QCOMPARE(reloaded.streamPort(), 12345);
    QVERIFY(!reloaded.productNotifications());
    QVERIFY(!reloaded.desktopNotifications());
    QVERIFY(reloaded.onboardingDone());
    QCOMPARE(reloaded.recordingExtension(), QStringLiteral("webm"));
    QCOMPARE(reloaded.recordingQuality(), QStringLiteral("high"));

    reloaded.applyBootstrapFeatures({
        {QStringLiteral("catalog"), true},
        {QStringLiteral("custom_flag"), true},
    });
    QVERIFY(reloaded.hasFeature(QStringLiteral("catalog")));
    QVERIFY(reloaded.hasFeature(QStringLiteral("custom_flag")));
    QVERIFY(reloaded.hasFeature(QStringLiteral("password_auth")));
    const QVariantMap accepted = reloaded.features();
    reloaded.applyBootstrapFeatures({
        {QStringLiteral("catalog"), false},
        {QStringLiteral("Invalid Name"), true},
    });
    QCOMPARE(reloaded.features(), accepted);
    reloaded.applyBootstrapFeatures({{QStringLiteral("catalog"), QStringLiteral("yes")}});
    QCOMPARE(reloaded.features(), accepted);

    QVariantMap tooMany;
    for (int index = 0; index < 65; ++index)
        tooMany.insert(QStringLiteral("feature_%1").arg(index), true);
    reloaded.applyBootstrapFeatures(tooMany);
    QCOMPARE(reloaded.features(), accepted);
}

void SettingsSecureStoreIntegrationTest::capabilityProfilesMatchNativeForwarding()
{
    const QStringList sharedKeys = {
        QStringLiteral("desktop"), QStringLiteral("mobile"),
        QStringLiteral("system_browser"), QStringLiteral("deep_links"),
        QStringLiteral("clipboard"), QStringLiteral("reveal_files"),
        QStringLiteral("native_file_pickers"), QStringLiteral("safe_area"),
        QStringLiteral("background_suspension"),
    };
    const auto compareProfiles = [&sharedKeys](const QVariantMap &settings,
                                               const QVariantMap &platform,
                                               const char *profileName) {
        for (const QString &key : sharedKeys) {
            QVERIFY2(settings.contains(key) && platform.contains(key),
                     qPrintable(QStringLiteral("%1 missing shared key %2")
                                    .arg(QLatin1String(profileName), key)));
            QCOMPARE(settings.value(key), platform.value(key));
        }
        for (auto iterator = platform.constBegin(); iterator != platform.constEnd(); ++iterator) {
            QVERIFY2(settings.contains(iterator.key()),
                     qPrintable(QStringLiteral("%1 platform key %2 is not in Settings")
                                    .arg(QLatin1String(profileName), iterator.key())));
            QCOMPARE(settings.value(iterator.key()), platform.value(iterator.key()));
        }
        for (auto iterator = settings.constBegin(); iterator != settings.constEnd(); ++iterator) {
            QVERIFY2(platform.contains(iterator.key()) || iterator.key() == QStringLiteral("rtc")
                         || iterator.key() == QStringLiteral("obs_mjpeg")
                         || iterator.key() == QStringLiteral("recording")
                         || iterator.key() == QStringLiteral("native_window")
                         || iterator.key() == QStringLiteral("global_shortcuts")
                         || iterator.key() == QStringLiteral("rich_camera_controls"),
                     qPrintable(QStringLiteral("%1 Settings key %2 has no producer contract")
                                    .arg(QLatin1String(profileName), iterator.key())));
        }
    };

    // Compare the live maps on the actual host. Constructing PlatformServices
    // with QCoreApplication is safe: native GUI event forwarding simply stays
    // inactive, while its compile-time capability map remains available.
    Settings settings;
    PlatformServices platform;
    compareProfiles(settings.capabilities(), platform.capabilities(), "live");
    QCOMPARE(settings.hasCapability(QStringLiteral("native_file_pickers")),
             settings.capabilities().value(QStringLiteral("native_file_pickers")).toBool());
    QCOMPARE(settings.hasCapability(QStringLiteral("deep_links")),
             settings.capabilities().value(QStringLiteral("deep_links")).toBool());

    struct Profile {
        const char *name;
        bool desktop;
        bool mobile;
        bool browser;
        bool clipboard;
        bool reveal;
    };
    const QList<Profile> profiles = {
        {"desktop", true, false, true, true, true},
        {"android-compile-shape", false, true, true, true, false},
        {"ios-compile-shape", false, true, true, true, false},
        {"desktop-without-native-services", true, false, false, false, false},
    };
    for (const Profile &profile : profiles) {
        const QVariantMap settingsProfile = Settings::capabilityProfile(
            profile.desktop, profile.mobile, profile.browser, profile.clipboard, profile.reveal);
        const QVariantMap platformProfile = PlatformServices::capabilityProfile(
            profile.desktop, profile.mobile, profile.browser, profile.clipboard, profile.reveal);
        compareProfiles(settingsProfile, platformProfile, profile.name);
        QCOMPARE(settingsProfile.value(QStringLiteral("native_file_pickers")).toBool(),
                 profile.desktop);
        QCOMPARE(settingsProfile.value(QStringLiteral("deep_links")).toBool(), profile.desktop);
        QCOMPARE(settingsProfile.value(QStringLiteral("system_browser")).toBool(), profile.browser);
        QCOMPARE(settingsProfile.value(QStringLiteral("clipboard")).toBool(), profile.clipboard);
        QCOMPARE(settingsProfile.value(QStringLiteral("reveal_files")).toBool(), profile.reveal);
        if (profile.mobile) {
            QVERIFY(!settingsProfile.value(QStringLiteral("native_file_pickers")).toBool());
            QVERIFY(!settingsProfile.value(QStringLiteral("deep_links")).toBool());
            QVERIFY(!settingsProfile.value(QStringLiteral("reveal_files")).toBool());
        }
    }

#if defined(Q_OS_ANDROID) || defined(Q_OS_IOS)
    QVERIFY(Settings::isMobilePlatform());
    QVERIFY(!Settings::isDesktopPlatform());
    QVERIFY(!settings.hasCapability(QStringLiteral("native_file_pickers")));
    QVERIFY(!settings.hasCapability(QStringLiteral("deep_links")));
#else
    // This is the only live branch exercised by the Linux host test run. The
    // Android/iOS shapes above are deterministic source-level profiles, not
    // claims of mobile device or simulator execution.
    QVERIFY(Settings::isDesktopPlatform());
    QVERIFY(!Settings::isMobilePlatform());
    QCOMPARE(settings.hasCapability(QStringLiteral("native_file_pickers")),
             PlatformServices::isDesktop());
    QCOMPARE(settings.hasCapability(QStringLiteral("deep_links")),
             PlatformServices::isDesktop());
#endif
}

void SettingsSecureStoreIntegrationTest::invalidPersistedSettingsFallBack()
{
    QSettings stored(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    disableFallbacks(stored);
    stored.setValue(QStringLiteral("camera/startWithCamera"), QStringLiteral("not-a-boolean"));
    stored.setValue(QStringLiteral("stream/port"), 80);
    stored.setValue(QStringLiteral("ui/language"), QStringLiteral("../../en"));
    stored.setValue(QStringLiteral("recording/extension"), QStringLiteral("../mp4"));
    stored.setValue(QStringLiteral("recording/quality"), QStringLiteral("ultra"));
    stored.setValue(QStringLiteral("models/default"), QStringLiteral("bad model"));
    stored.setValue(QStringLiteral("api/baseUrl"), QStringLiteral("http://" "remote.example.com"));
    stored.setValue(QStringLiteral("api/baseUrlUserSet"), true);
    stored.sync();
    QCOMPARE(stored.status(), QSettings::NoError);

    Settings settings;
    settings.setServerDefaultModel(QStringLiteral("lucy-2.6"));
    QVERIFY(settings.startWithCamera());
    QCOMPARE(settings.streamPort(), 4789);
    QCOMPARE(settings.language(), QStringLiteral("en"));
    QCOMPARE(settings.recordingExtension(), QStringLiteral("mp4"));
    QCOMPARE(settings.recordingQuality(), QStringLiteral("balanced"));
    QCOMPARE(settings.defaultModel(), QStringLiteral("lucy-2.6"));
    QCOMPARE(settings.apiBaseUrl(), Settings::buildApiBaseUrl());

    settings.setStreamPort(5000);
    settings.setStreamPort(22);
    QCOMPARE(settings.streamPort(), 5000);
    settings.setRecordingExtension(QStringLiteral("mp4"));
    settings.setRecordingExtension(QStringLiteral("bad/ext"));
    QCOMPARE(settings.recordingExtension(), QStringLiteral("mp4"));
    settings.setRecordingQuality(QStringLiteral("high"));
    settings.setRecordingQuality(QStringLiteral("lossless"));
    QCOMPARE(settings.recordingQuality(), QStringLiteral("high"));
    QVERIFY(!settings.trySetApiBaseUrl(QStringLiteral("https://" "user@example.com")));
    QCOMPARE(settings.apiBaseUrl(), Settings::buildApiBaseUrl());
}

void SettingsSecureStoreIntegrationTest::genericSettingsRejectSecretsAndOversizedValues()
{
    Settings settings;
    QVERIFY(settings.setValue(QStringLiteral("session/deepfakeDisclosureAcknowledged"), true));
    QCOMPARE(settings.value(QStringLiteral("session/deepfakeDisclosureAcknowledged")).toBool(), true);

    const QVariantMap nested = {
        {QStringLiteral("name"), QStringLiteral("safe")},
        {QStringLiteral("items"), QVariantList{1, true, QStringLiteral("value")}},
    };
    QVERIFY(settings.setValue(QStringLiteral("workspace/layout"), nested));
    QCOMPARE(settings.value(QStringLiteral("workspace/layout")).toMap(), nested);

    const QString oversized(kMaximumGenericBytes + 1, QLatin1Char('x'));
    QVERIFY(!settings.setValue(QStringLiteral("ui/large"), oversized));
    QCOMPARE(settings.value(QStringLiteral("ui/large"), QStringLiteral("fallback")).toString(),
             QStringLiteral("fallback"));
    QVERIFY(!settings.setValue(QStringLiteral("ui/url"), QUrl(QStringLiteral("https://" "example.com"))));
    QVERIFY(!settings.setValue(QStringLiteral("ui/invalidUnicode"), QString(1, QChar(0xd800))));
    QVERIFY(!settings.setValue(QStringLiteral("ui/tooManyItems"), QVariantList(257, true)));
    QVariant tooDeep = QStringLiteral("leaf");
    for (int depth = 0; depth < 10; ++depth)
        tooDeep = QVariantMap{{QStringLiteral("child"), tooDeep}};
    QVERIFY(!settings.setValue(QStringLiteral("ui/tooDeep"), tooDeep));

    const QString fakeToken = QStringLiteral("integration-token-must-not-reach-qsettings");
    for (const QString &key : {QStringLiteral("session/refreshToken"), QStringLiteral("session/password"),
                               QStringLiteral("auth/refresh"), QStringLiteral("api/baseUrl"),
                               QStringLiteral("identity/deviceId"), QStringLiteral("../escape")}) {
        QVERIFY(!settings.setValue(key, fakeToken));
        QCOMPARE(settings.value(key, QStringLiteral("fallback")).toString(), QStringLiteral("fallback"));
    }

    QSettings raw(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    disableFallbacks(raw);
    raw.setValue(QStringLiteral("ui/large"), oversized);
    raw.sync();
    QCOMPARE(settings.value(QStringLiteral("ui/large"), QStringLiteral("fallback")).toString(),
             QStringLiteral("fallback"));
    QVERIFY(!QFile::exists(raw.fileName()) || !fileContains(raw.fileName(), fakeToken.toUtf8()));
}

void SettingsSecureStoreIntegrationTest::secureStoreBackendContract()
{
    const QString backend = SecureStore::backendName();
    QVERIFY(backend == QLatin1String("windows-dpapi") || backend == QLatin1String("keychain")
            || backend == QLatin1String("libsecret") || backend == QLatin1String("aes-256-gcm-vault")
            || backend == QLatin1String("unavailable"));
    QCOMPARE(SecureStore::isAvailable(), backend != QLatin1String("unavailable"));
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS) || defined(Q_OS_IOS)
    QVERIFY(SecureStore::isOsBacked());
#elif defined(Q_OS_ANDROID)
    // No Android Keystore JNI forwarding is compiled. An OpenSSL vault is a
    // real encrypted backend, but it must not be reported as OS-backed.
    QVERIFY(!SecureStore::isOsBacked());
    QVERIFY(backend == QLatin1String("aes-256-gcm-vault")
            || backend == QLatin1String("unavailable"));
#else
    QCOMPARE(SecureStore::isOsBacked(), backend == QLatin1String("libsecret"));
#endif
}

void SettingsSecureStoreIntegrationTest::secureTokenRoundTripRotationAndRemoval()
{
    const QString key = QStringLiteral("integration.roundtrip");
    const QString first = QStringLiteral("test-refresh-token-first-ü-長い");
    if (!SecureStore::isAvailable() && !SecureStore::write(key, first))
        QSKIP("No secure storage backend is available in this build");
    QVERIFY(SecureStore::write(key, first));

    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    const QString stored = SecureStore::read(key, &status);
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(stored == first);
    QVERIFY(SecureStore::contains(key));

    const QString rotated = QStringLiteral("test-refresh-token-rotated-🔐");
    QVERIFY(SecureStore::write(key, rotated));
    const QString afterRotation = SecureStore::read(key, &status);
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(afterRotation == rotated);

    QVERIFY(SecureStore::remove(key));
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::NotFound);
    QVERIFY(!SecureStore::contains(key));
    QVERIFY(SecureStore::remove(key));

    QVERIFY(SecureStore::write(key, first));
    QVERIFY(SecureStore::write(key, QString()));
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::NotFound);
}

void SettingsSecureStoreIntegrationTest::invalidKeysAndOversizedValues()
{
    const QString key = QStringLiteral("integration.limits");
    const QString original = QStringLiteral("token-before-rejected-write");
    if (!SecureStore::isAvailable() && !SecureStore::write(key, original))
        QSKIP("No secure storage backend is available in this build");
    QVERIFY(SecureStore::write(key, original));

    const QString oversized(kMaximumSecretBytes + 1, QLatin1Char('x'));
    QVERIFY(!SecureStore::write(key, oversized));
    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    const QString retained = SecureStore::read(key, &status);
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(retained == original);
    QVERIFY(!SecureStore::write(key, QString(1, QChar(0xd800))));

    const QStringList invalidKeys = {
        QString(), QStringLiteral(" leading"), QStringLiteral("trailing "),
        QStringLiteral("control\nkey"), QString(1, QChar()), QString(257, QLatin1Char('k')),
        QString(1, QChar(0xd800)),
    };
    for (const QString &invalid : invalidKeys) {
        QVERIFY(!SecureStore::write(invalid, original));
        QVERIFY(SecureStore::read(invalid, &status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::InvalidKey);
        QVERIFY(!SecureStore::remove(invalid));
        QVERIFY(!SecureStore::contains(invalid));
    }

    if (isFileBackend()) {
        const QString maximum(kMaximumSecretBytes, QLatin1Char('m'));
        QVERIFY(SecureStore::write(key, maximum));
        const QString roundTripped = SecureStore::read(key, &status);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
        QVERIFY(roundTripped == maximum);
    }
    QVERIFY(SecureStore::remove(key));
}

void SettingsSecureStoreIntegrationTest::corruptedVaultIsRejectedAndRecoverable()
{
    if (!isFileBackend())
        QSKIP("This case targets the DPAPI/OpenSSL file vault");

    const QString key = QStringLiteral("integration.corruption");
    const QString original = QStringLiteral("corruption-test-token-original");
    const QString recovered = QStringLiteral("corruption-test-token-recovered");
    QVERIFY(SecureStore::write(key, original));
    const QString path = secureFilePath(key);
    QVERIFY(QFileInfo::exists(path));

    QFile file(path);
    QVERIFY(file.open(QIODevice::ReadWrite));
    QVERIFY(file.size() > 4);
    QVERIFY(file.seek(file.size() - 1));
    char byte = 0;
    QCOMPARE(file.read(&byte, 1), qint64(1));
    byte = static_cast<char>(byte ^ 0x01);
    QVERIFY(file.seek(file.size() - 1));
    QCOMPARE(file.write(&byte, 1), qint64(1));
    QVERIFY(file.flush());
    file.close();

    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::Corrupt);
    QVERIFY(!SecureStore::contains(key));

    QVERIFY(SecureStore::write(key, recovered));
    const QString afterRecovery = SecureStore::read(key, &status);
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(afterRecovery == recovered);

    QVERIFY(QFile::resize(path, 3));
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::Corrupt);

    QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::Truncate));
    QCOMPARE(file.write(QByteArray(kMaximumSecretBytes + 4097, 'x')),
             qint64(kMaximumSecretBytes + 4097));
    file.close();
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::Corrupt);
    QVERIFY(SecureStore::remove(key));
}

void SettingsSecureStoreIntegrationTest::vaultPermissionsAndNoPlaintextSecrets()
{
    if (!isFileBackend())
        QSKIP("This case targets the DPAPI/OpenSSL file vault");

    const QString key = QStringLiteral("integration.permissions");
    const QString first = QStringLiteral("permission-token-first-not-for-disk");
    const QString rotated = QStringLiteral("permission-token-rotated-not-for-disk");
    QVERIFY(SecureStore::write(key, first));
    QVERIFY(!vaultContains(first.toUtf8()));
    QVERIFY(SecureStore::write(key, rotated));
    QVERIFY(!vaultContains(first.toUtf8()));
    QVERIFY(!vaultContains(rotated.toUtf8()));

    const QString path = secureFilePath(key);
    const QFileInfo vaultFile(path);
    QVERIFY(vaultFile.exists());
    QVERIFY(vaultFile.isFile());
    QVERIFY(!vaultFile.isSymLink());
    QCOMPARE(int(groupAndOtherPermissions(vaultFile)), 0);
    QVERIFY(vaultFile.permissions() & QFileDevice::ReadOwner);
    QVERIFY(vaultFile.permissions() & QFileDevice::WriteOwner);

    const QFileInfo directory(secureDirectory());
    QVERIFY(directory.isDir());
    QVERIFY(!directory.isSymLink());
    QCOMPARE(int(groupAndOtherPermissions(directory)), 0);

    const QString masterPath = QDir(secureDirectory()).filePath(QStringLiteral("install.key"));
    if (QFileInfo::exists(masterPath))
        QCOMPARE(int(groupAndOtherPermissions(QFileInfo(masterPath))), 0);

#if defined(Q_OS_UNIX)
    if (QFileInfo::exists(masterPath)) {
        // The key is already cached by the writes above. A cached read must
        // still validate the real file and repair unsafe permissions.
        QVERIFY(QFile::setPermissions(masterPath, QFileDevice::ReadOwner | QFileDevice::WriteOwner
                                                 | QFileDevice::ReadGroup | QFileDevice::ReadOther));
        QVERIFY(SecureStore::contains(key));
        QCOMPARE(int(groupAndOtherPermissions(QFileInfo(masterPath))), 0);
    }

    QVERIFY(QFile::setPermissions(path, QFileDevice::ReadOwner | QFileDevice::WriteOwner
                                      | QFileDevice::ReadGroup | QFileDevice::ReadOther));
    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    const QString stored = SecureStore::read(key, &status);
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(stored == rotated);
    QCOMPARE(int(groupAndOtherPermissions(QFileInfo(path))), 0);

    QVERIFY(QFile::setPermissions(secureDirectory(), QFileDevice::ReadOwner | QFileDevice::WriteOwner
                                                 | QFileDevice::ExeOwner | QFileDevice::ReadGroup
                                                 | QFileDevice::WriteGroup | QFileDevice::ExeGroup
                                                 | QFileDevice::ReadOther | QFileDevice::WriteOther
                                                 | QFileDevice::ExeOther));
    QVERIFY(SecureStore::contains(key));
    QCOMPARE(int(groupAndOtherPermissions(QFileInfo(secureDirectory()))), 0);
#endif

    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    disableFallbacks(settings);
    settings.setValue(QStringLiteral("ui/nonsecret"), QStringLiteral("safe"));
    settings.sync();
    QCOMPARE(settings.status(), QSettings::NoError);
    QVERIFY(!QFile::exists(settings.fileName()) || !fileContains(settings.fileName(), first.toUtf8()));
    QVERIFY(!QFile::exists(settings.fileName()) || !fileContains(settings.fileName(), rotated.toUtf8()));
    QVERIFY(SecureStore::remove(key));
}

void SettingsSecureStoreIntegrationTest::repeatedDeviceIdentityIsStable()
{
    const QString first = DeviceIdentity::deviceId();
    QVERIFY(!first.isEmpty());
    QVERIFY(first == DeviceIdentity::deviceId());
    QVERIFY(first == DeviceIdentity::deviceId());
    static const QRegularExpression identityExpression(
        QStringLiteral("^(?:[0-9a-f]{64}|[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12})$"));
    QVERIFY(identityExpression.match(first).hasMatch());
    QVERIFY(first.toLatin1() == first);

    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    disableFallbacks(settings);
    const QString mirrored = settings.value(QStringLiteral("identity/deviceId")).toString();
    if (!mirrored.isEmpty() && first.size() == 36)
        QVERIFY(mirrored == first);

    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    const QString secure = SecureStore::read(QStringLiteral("device_id"), &status);
    if (status == SecureStore::ReadStatus::Ok)
        QVERIFY(secure == first);

    const QByteArray machineId = QSysInfo::machineUniqueId();
    if (machineId.size() >= 8) {
        QVERIFY(first != QString::fromUtf8(machineId));
        QVERIFY(!DeviceIdentity::userAgent().contains(QString::fromUtf8(machineId)));
    }
    QVERIFY(DeviceIdentity::userAgent().startsWith(QStringLiteral("OmegaMorph/")));
    QVERIFY(!DeviceIdentity::userAgent().contains(QLatin1Char('\n')));
}

void SettingsSecureStoreIntegrationTest::settingsStayInApplicationScope()
{
#if !defined(Q_OS_WIN)
    // Storage confinement: the suite must resolve storage inside the sandbox,
    // never the developer's real configuration directory. This regresses the
    // setup ordering (environment redirect before any QSettings path or
    // format configuration, which pins the resolved location).
    QSettings resolved(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    disableFallbacks(resolved);
    bool insideSandbox = false;
    for (const QByteArray &root : {qgetenv("XDG_CONFIG_HOME"), qgetenv("HOME")}) {
        if (root.isEmpty())
            continue;
        if (resolved.fileName().startsWith(QString::fromUtf8(root))) {
            insideSandbox = true;
            break;
        }
    }
    QVERIFY2(insideSandbox, qPrintable(resolved.fileName()));

    // Fallbacks: the production classes keep every application-scope store
    // confined to the application scope, so an organization-scope value written
    // by another OmegaMorph build can never satisfy an application-scope read.
    // This regression locks that contract in by making an organization-scope
    // value observable whenever fallbacks are on.
    Settings settings;
    QVERIFY(settings.setValue(QStringLiteral("ui/applicationScopeOnly"), QStringLiteral("app")));

    QSettings organization(QSettings::UserScope, QStringLiteral("OmegaMorph"), QString());
    disableFallbacks(organization);
    organization.setValue(QStringLiteral("ui/organizationScopeOnly"), QStringLiteral("organization"));
    organization.sync();
    QCOMPARE(organization.status(), QSettings::NoError);

    QCOMPARE(settings.value(QStringLiteral("ui/organizationScopeOnly"), QStringLiteral("fallback")).toString(),
             QStringLiteral("fallback"));
    Settings reloaded;
    QCOMPARE(reloaded.value(QStringLiteral("ui/organizationScopeOnly"), QStringLiteral("fallback")).toString(),
             QStringLiteral("fallback"));
    QCOMPARE(reloaded.value(QStringLiteral("ui/applicationScopeOnly")).toString(), QStringLiteral("app"));
#else
    QSKIP("Storage confinement and fallback semantics are asserted on file-based stores");
#endif
}

void SettingsSecureStoreIntegrationTest::settingsRecoverAfterBlockedStorage()
{
#if !defined(Q_OS_WIN)
    Settings settings;
    QVERIFY(settings.setValue(QStringLiteral("ui/persisted"), 7));

    const QString file = QSettings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph")).fileName();
    QVERIFY(!file.isEmpty());
    QVERIFY(QFile::setPermissions(file, QFileDevice::ReadOwner));

    // A blocked write must report failure, roll the cached value back, and not
    // poison the in-memory state.
    QVERIFY(!settings.setValue(QStringLiteral("ui/blocked"), 8));
    QVERIFY(!settings.value(QStringLiteral("ui/blocked")).isValid());
    QVERIFY(!settings.trySetApiBaseUrl(QStringLiteral("http://127.0.0.1:3999/")));

    QVERIFY(QFile::setPermissions(file, QFileDevice::ReadOwner | QFileDevice::WriteOwner));

    // Once storage is writable again, later writes through the same instance
    // must persist and round-trip after a restart.
    QVERIFY(settings.setValue(QStringLiteral("ui/blocked"), 8));
    QCOMPARE(settings.value(QStringLiteral("ui/blocked")).toInt(), 8);
    Settings reloaded;
    QCOMPARE(reloaded.value(QStringLiteral("ui/blocked")).toInt(), 8);
    QCOMPARE(reloaded.value(QStringLiteral("ui/persisted")).toInt(), 7);
#else
    QSKIP("Blocked-file recovery semantics are asserted on Unix INI builds");
#endif
}

void SettingsSecureStoreIntegrationTest::secureStoreVaultOutageAndRecovery()
{
    if (!isFileBackend())
        QSKIP("This case targets the DPAPI/OpenSSL file vault");

    const QString key = QStringLiteral("integration.outage");
    SecureStore::remove(key);
    QVERIFY(SecureStore::write(key, QStringLiteral("durable-secret")));

    // Simulate an outage: the vault directory path is occupied by a regular
    // file, so no vault can be opened or created.
    QTemporaryDir outageRoot;
    QVERIFY(outageRoot.isValid());
    QVERIFY(QDir(outageRoot.path()).mkpath(QStringLiteral("OmegaMorph/") + QStringLiteral("OmegaMorph")));
    const QString blockedVault = QDir(outageRoot.path()).filePath(
        QStringLiteral("OmegaMorph/OmegaMorph/secure"));
    {
        QFile blocker(blockedVault);
        QVERIFY(blocker.open(QIODevice::WriteOnly | QIODevice::Truncate));
        blocker.write("not-a-directory");
        blocker.close();
    }
    QVERIFY(QFileInfo(blockedVault).isFile());

    EnvironmentGuard dataHome(QByteArrayLiteral("XDG_DATA_HOME"));
    dataHome.set(QFile::encodeName(outageRoot.path()));

    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    QVERIFY(!SecureStore::write(key, QStringLiteral("during-outage")));
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::Unavailable);
    QVERIFY(!SecureStore::contains(key));

    // Recover the real data root: the previously stored value must survive,
    // and writes must be accepted again (a fresh master-key cache because the
    // vault path changed).
    dataHome.restoreOriginal();
    QVERIFY(SecureStore::read(key, &status) == QStringLiteral("durable-secret"));
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(SecureStore::write(key, QStringLiteral("after-outage")));
    QVERIFY(SecureStore::read(key, &status) == QStringLiteral("after-outage"));
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(SecureStore::remove(key));
}

void SettingsSecureStoreIntegrationTest::secureStoreColdVaultRejectsUnusableKey()
{
    if (!isFileBackend())
        QSKIP("This case targets the DPAPI/OpenSSL file vault");

    const QString key = QStringLiteral("integration.coldvault");
    SecureStore::remove(key);

    // A well-formed blob under a valid key, to reuse across cold vaults.
    QVERIFY(SecureStore::write(key, QStringLiteral("seed-value")));
    const QString seedPath = secureFilePath(key);
    QVERIFY(QFileInfo::exists(seedPath));
    QFile seed(seedPath);
    QVERIFY(seed.open(QIODevice::ReadOnly));
    const QByteArray blob = seed.readAll();
    seed.close();
    QVERIFY(blob.size() > 32);
    QVERIFY(SecureStore::remove(key));

    EnvironmentGuard dataHome(QByteArrayLiteral("XDG_DATA_HOME"));

    struct ColdCase { const char *name; int keyBytes; };
    const QList<ColdCase> coldCases = {
        {"truncated-install-key", 10},
        {"empty-install-key", 0},
    };
    for (const ColdCase &cold : coldCases) {
        QTemporaryDir coldRoot;
        QVERIFY(coldRoot.isValid());
        QVERIFY(QDir(coldRoot.path()).mkpath(QStringLiteral("OmegaMorph/OmegaMorph/secure")));
        const QString secureDir = QDir(coldRoot.path()).filePath(
            QStringLiteral("OmegaMorph/OmegaMorph/secure"));
        {
            QFile master(QDir(secureDir).filePath(QStringLiteral("install.key")));
            QVERIFY(master.open(QIODevice::WriteOnly | QIODevice::Truncate));
            QVERIFY(master.write(QByteArray(cold.keyBytes, 'x')) == cold.keyBytes);
            master.close();
        }
        {
            QFile target(QDir(secureDir).filePath(QFileInfo(seedPath).fileName()));
            QVERIFY(target.open(QIODevice::WriteOnly | QIODevice::Truncate));
            QVERIFY(target.write(blob) == blob.size());
            target.close();
        }
        dataHome.set(QFile::encodeName(coldRoot.path()));

        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QVERIFY(SecureStore::read(key, &status).isEmpty());
        // An unusable master key is a storage outage, not corrupt data.
        QCOMPARE(status, SecureStore::ReadStatus::Unavailable);
        QVERIFY(!SecureStore::write(key, QStringLiteral("x")));
        QVERIFY(!SecureStore::write(QStringLiteral("integration.coldvault.other"), QStringLiteral("x")));
    }

    // A blob stored under a different key context must authenticate as Corrupt.
    QTemporaryDir contextRoot;
    QVERIFY(contextRoot.isValid());
    dataHome.set(QFile::encodeName(contextRoot.path()));
    const QString otherKey = QStringLiteral("integration.coldvault.other");
    QVERIFY(SecureStore::write(key, QStringLiteral("context-value")));
    QVERIFY(SecureStore::write(otherKey, QStringLiteral("other-value")));
    const QString keyPath = secureFilePath(key);
    const QString otherPath = secureFilePath(otherKey);
    QByteArray keyBlob;
    QByteArray otherBlob;
    { QFile f(keyPath); QVERIFY(f.open(QIODevice::ReadOnly)); keyBlob = f.readAll(); f.close(); }
    { QFile f(otherPath); QVERIFY(f.open(QIODevice::ReadOnly)); otherBlob = f.readAll(); f.close(); }
    QVERIFY(keyBlob != otherBlob);
    { QFile f(keyPath); QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate)); QVERIFY(f.write(otherBlob) == otherBlob.size()); f.close(); }
    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::Corrupt);
    // Recovery: a fresh write must repair the mismatched blob.
    QVERIFY(SecureStore::write(key, QStringLiteral("context-fixed")));
    QVERIFY(SecureStore::read(key, &status) == QStringLiteral("context-fixed"));
    QCOMPARE(status, SecureStore::ReadStatus::Ok);

    // A vault without a master key yet is simply created fresh.
    QTemporaryDir freshRoot;
    QVERIFY(freshRoot.isValid());
    dataHome.set(QFile::encodeName(freshRoot.path()));
    QVERIFY(SecureStore::write(key, QStringLiteral("fresh-value")));
    QVERIFY(SecureStore::read(key, &status) == QStringLiteral("fresh-value"));
    QCOMPARE(status, SecureStore::ReadStatus::Ok);

    dataHome.restoreOriginal();
    QVERIFY(SecureStore::remove(key));
    QVERIFY(SecureStore::remove(otherKey));
}

void SettingsSecureStoreIntegrationTest::secureStoreOutageRecoveryCycles()
{
    if (!isFileBackend())
        QSKIP("This case targets the DPAPI/OpenSSL file vault");

    const QString key = QStringLiteral("integration.outage.cycles");
    SecureStore::remove(key);

    for (int cycle = 0; cycle < 5; ++cycle) {
        const QString value = QStringLiteral("outage-cycle-%1-✓").arg(cycle);
        QVERIFY(SecureStore::write(key, value));
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QCOMPARE(SecureStore::read(key, &status), value);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);

        // Outage: the vault directory path is occupied by a regular file.
        QTemporaryDir outageRoot;
        QVERIFY(outageRoot.isValid());
        QVERIFY(QDir(outageRoot.path()).mkpath(QStringLiteral("OmegaMorph/OmegaMorph")));
        const QString blockedVault = QDir(outageRoot.path()).filePath(
            QStringLiteral("OmegaMorph/OmegaMorph/secure"));
        {
            QFile blocker(blockedVault);
            QVERIFY(blocker.open(QIODevice::WriteOnly | QIODevice::Truncate));
            QCOMPARE(blocker.write("not-a-directory"), qint64(15));
            blocker.close();
        }
        QVERIFY(QFileInfo(blockedVault).isFile());
        EnvironmentGuard dataHome(QByteArrayLiteral("XDG_DATA_HOME"));
        dataHome.set(QFile::encodeName(outageRoot.path()));

        QVERIFY(!SecureStore::write(key, QStringLiteral("during-outage")));
        QVERIFY(SecureStore::read(key, &status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::Unavailable);
        QVERIFY(!SecureStore::contains(key));
        QVERIFY(!SecureStore::remove(key));
        QVERIFY(QFileInfo(blockedVault).isFile());

        // Recovery: the pre-outage value survives and rotations are accepted.
        dataHome.restoreOriginal();
        QCOMPARE(SecureStore::read(key, &status), value);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
        const QString rotated = value + QStringLiteral("-rotated");
        QVERIFY(SecureStore::write(key, rotated));
        QCOMPARE(SecureStore::read(key, &status), rotated);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
    }
    QVERIFY(SecureStore::remove(key));
}

void SettingsSecureStoreIntegrationTest::secureStoreCorruptionOutageInterleave()
{
    if (!isFileBackend())
        QSKIP("This case targets the DPAPI/OpenSSL file vault");

    const QString key = QStringLiteral("integration.corrupt.outage");
    SecureStore::remove(key);

    QVERIFY(SecureStore::write(key, QStringLiteral("before-corruption")));
    const QString path = secureFilePath(key);
    QVERIFY(QFileInfo::exists(path));
    {
        QFile file(path);
        QVERIFY(file.open(QIODevice::ReadWrite));
        QVERIFY(file.size() > 4);
        QVERIFY(file.seek(file.size() - 1));
        char byte = 0;
        QCOMPARE(file.read(&byte, 1), qint64(1));
        byte = static_cast<char>(byte ^ 0x01);
        QVERIFY(file.seek(file.size() - 1));
        QCOMPARE(file.write(&byte, 1), qint64(1));
        QVERIFY(file.flush());
    }

    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::Corrupt);
    QVERIFY(!SecureStore::contains(key));

    // An outage on top of the corruption reports Unavailable, not Corrupt.
    {
        QTemporaryDir outageRoot;
        QVERIFY(outageRoot.isValid());
        QVERIFY(QDir(outageRoot.path()).mkpath(QStringLiteral("OmegaMorph/OmegaMorph")));
        const QString blockedVault = QDir(outageRoot.path()).filePath(
            QStringLiteral("OmegaMorph/OmegaMorph/secure"));
        {
            QFile blocker(blockedVault);
            QVERIFY(blocker.open(QIODevice::WriteOnly | QIODevice::Truncate));
            QCOMPARE(blocker.write("not-a-directory"), qint64(15));
            blocker.close();
        }
        EnvironmentGuard dataHome(QByteArrayLiteral("XDG_DATA_HOME"));
        dataHome.set(QFile::encodeName(outageRoot.path()));
        QVERIFY(SecureStore::read(key, &status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::Unavailable);
        QVERIFY(!SecureStore::write(key, QStringLiteral("during-outage")));
        dataHome.restoreOriginal();
    }

    // After recovery the corruption is still reported (not silently healed);
    // a fresh write repairs the vault entry.
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::Corrupt);
    QVERIFY(SecureStore::write(key, QStringLiteral("repaired")));
    QCOMPARE(SecureStore::read(key, &status), QStringLiteral("repaired"));
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(SecureStore::remove(key));
    QCOMPARE(SecureStore::read(key, &status), QString());
    QCOMPARE(status, SecureStore::ReadStatus::NotFound);
}

void SettingsSecureStoreIntegrationTest::applicationScopeFallbacksSurviveRestartChurn()
{
#if !defined(Q_OS_WIN)
    for (int iteration = 0; iteration < 5; ++iteration) {
        const QString key = QStringLiteral("ui/scopeChurn");
        const QString appValue = QStringLiteral("app-%1").arg(iteration);
        const QString orgValue = QStringLiteral("org-%1").arg(iteration);

        Settings settings;
        QVERIFY(settings.setValue(key, appValue));

        QSettings organization(QSettings::UserScope, QStringLiteral("OmegaMorph"), QString());
        disableFallbacks(organization);
        organization.setValue(key, orgValue);
        organization.sync();
        QCOMPARE(organization.status(), QSettings::NoError);

        // Fallbacks enabled: the application value wins while present, and the
        // organization value surfaces only once the application key is gone.
        QSettings probe(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        QCOMPARE(probe.value(key).toString(), appValue);
        probe.remove(key);
        probe.sync();
        QCOMPARE(probe.value(key).toString(), orgValue);
        probe.setValue(key, appValue);
        probe.sync();

        // Production reads never fall back, across restarts.
        Settings reloaded;
        QCOMPARE(reloaded.value(key).toString(), appValue);
        Settings another;
        QCOMPARE(another.value(key).toString(), appValue);

        QSettings appScope(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        disableFallbacks(appScope);
        appScope.remove(key);
        appScope.sync();
        QCOMPARE(appScope.status(), QSettings::NoError);
        Settings noFallback;
        QCOMPARE(noFallback.value(key, QStringLiteral("fallback")).toString(),
                 QStringLiteral("fallback"));
        Settings stillNoFallback;
        QCOMPARE(stillNoFallback.value(key, QStringLiteral("fallback")).toString(),
                 QStringLiteral("fallback"));

        organization.remove(key);
        organization.sync();
        QCOMPARE(organization.status(), QSettings::NoError);
    }

    // PresetModel's persisted UI state (selection, filters) must stay in the
    // application scope as well: organization-scope values must not leak in.
    {
        QSettings organization(QSettings::UserScope, QStringLiteral("OmegaMorph"), QString());
        disableFallbacks(organization);
        organization.beginGroup(QStringLiteral("presetLibrary"));
        organization.setValue(QStringLiteral("schemaVersion"), 1);
        organization.setValue(QStringLiteral("selectedPresetId"), QStringLiteral("org-injected"));
        organization.setValue(QStringLiteral("activeTab"), QStringLiteral("mine"));
        organization.endGroup();
        organization.sync();
        QCOMPARE(organization.status(), QSettings::NoError);

        // A fallback-enabled probe observes the injected values, proving the
        // organization-scope file really carries them.
        QSettings probe(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        QCOMPARE(probe.value(QStringLiteral("presetLibrary/selectedPresetId")).toString(),
                 QStringLiteral("org-injected"));
        QCOMPARE(probe.value(QStringLiteral("presetLibrary/activeTab")).toString(),
                 QStringLiteral("mine"));

        PresetModel fresh;
        QVERIFY(fresh.loaded());
        QCOMPARE(fresh.selectedPresetId(), QString());
        QCOMPARE(fresh.activeTab(), QStringLiteral("all"));

        // A real selection lands in the application scope and wins after a
        // restart even while the organization scope still claims otherwise.
        const QString id = fresh.createPreset({
            {QStringLiteral("name"), QStringLiteral("Scoped")},
            {QStringLiteral("prompt"), QStringLiteral("Scoped prompt")}
        });
        QVERIFY(!id.isEmpty());
        QVERIFY(fresh.selectPreset(id));
        QVERIFY(fresh.persist());
        PresetModel reloaded;
        QVERIFY(reloaded.load());
        QCOMPARE(reloaded.selectedPresetId(), id);
        QCOMPARE(reloaded.activeTab(), QStringLiteral("all"));

        organization.remove(QStringLiteral("presetLibrary"));
        organization.sync();
        QCOMPARE(organization.status(), QSettings::NoError);
    }
#else
    QSKIP("Application-scope fallback semantics are asserted on file-based stores");
#endif
}

void SettingsSecureStoreIntegrationTest::qsettingsRecoveryChurnAfterRepeatedBlocking()
{
#if !defined(Q_OS_WIN)
    const QString file = QSettings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph")).fileName();
    QVERIFY(!file.isEmpty());
    PermissionGuard permissions { file, QFile::permissions(file) };
    for (int iteration = 0; iteration < 5; ++iteration) {
        // A fresh key per iteration: a rolled-back write of a previously stored
        // key would restore the old value instead of clearing it.
        const QString blockedKey = QStringLiteral("ui/blocked%1").arg(iteration);
        Settings settings;
        QVERIFY(settings.setValue(QStringLiteral("ui/churnCounter"), iteration));

        QVERIFY(QFile::setPermissions(file, QFileDevice::ReadOwner));
        QVERIFY(!settings.setValue(blockedKey, iteration));
        QVERIFY(!settings.value(blockedKey).isValid());
        QCOMPARE(settings.value(QStringLiteral("ui/churnCounter")).toInt(), iteration);
        if (!Settings::envApiUrlOverrideActive())
            QVERIFY(!settings.trySetApiBaseUrl(QStringLiteral("http://127.0.0.1:3999/")));
        // A fresh instance must not observe the rolled-back write either.
        Settings duringBlock;
        QCOMPARE(duringBlock.value(blockedKey, QStringLiteral("fallback")).toString(),
                 QStringLiteral("fallback"));
        QCOMPARE(duringBlock.value(QStringLiteral("ui/churnCounter")).toInt(), iteration);

        QVERIFY(QFile::setPermissions(file, QFileDevice::ReadOwner | QFileDevice::WriteOwner));
        QVERIFY(settings.setValue(blockedKey, iteration));
        QCOMPARE(settings.value(blockedKey).toInt(), iteration);
        Settings reloaded;
        QCOMPARE(reloaded.value(blockedKey).toInt(), iteration);
        QCOMPARE(reloaded.value(QStringLiteral("ui/churnCounter")).toInt(), iteration);
        if (!Settings::envApiUrlOverrideActive()) {
            const QString url = QStringLiteral("http://127.0.0.1:%1").arg(3900 + iteration);
            QVERIFY(reloaded.trySetApiBaseUrl(url + QStringLiteral("/")));
            Settings refreshed;
            QCOMPARE(refreshed.apiBaseUrl(), url);
            QVERIFY(refreshed.resetApiBaseUrl());
            QCOMPARE(refreshed.apiBaseUrl(), Settings::buildApiBaseUrl());
        }
    }
    permissions.restore();
#else
    QSKIP("Blocked-file recovery semantics are asserted on Unix INI builds");
#endif
}

void SettingsSecureStoreIntegrationTest::localeChoicePersistenceChurn()
{
    const QStringList locales = {
        QStringLiteral("en"), QStringLiteral("de"), QStringLiteral("es-419"),
        QStringLiteral("zh-Hans"), QStringLiteral("pt_BR"), QStringLiteral("fr"),
    };
    for (int round = 0; round < 2; ++round) {
        for (const QString &locale : locales) {
            Settings settings;
            settings.setLanguage(locale);
            QCOMPARE(settings.language(), locale);
            Settings reloaded;
            QCOMPARE(reloaded.language(), locale);
            Settings again;
            QCOMPARE(again.language(), locale);
        }
    }

    Settings settings;
    settings.setLanguage(QStringLiteral("de"));
    // Inputs are trimmed before validation, so "en\n" would normalize to the
    // valid "en" and is deliberately not in this list.
    const QStringList invalid = {
        QString(), QStringLiteral("   "), QStringLiteral("../../en"),
        QStringLiteral("en;drop"), QStringLiteral("en-"), QStringLiteral("toolonglanguage"),
        QStringLiteral("x"), QString(20, QLatin1Char('a')),
    };
    for (const QString &candidate : invalid) {
        settings.setLanguage(candidate);
        QCOMPARE(settings.language(), QStringLiteral("de"));
    }
    Settings reloaded;
    QCOMPARE(reloaded.language(), QStringLiteral("de"));

    // A corrupted persisted locale falls back to the default after a restart,
    // and an organization-scope locale must not leak into the choice.
    QSettings raw(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    disableFallbacks(raw);
    raw.setValue(QStringLiteral("ui/language"), QStringLiteral("../evil"));
    raw.sync();
    QCOMPARE(raw.status(), QSettings::NoError);
    Settings corrupted;
    QCOMPARE(corrupted.language(), QStringLiteral("en"));

    QSettings organization(QSettings::UserScope, QStringLiteral("OmegaMorph"), QString());
    disableFallbacks(organization);
    organization.setValue(QStringLiteral("ui/language"), QStringLiteral("fr"));
    organization.sync();
    QCOMPARE(organization.status(), QSettings::NoError);
    raw.remove(QStringLiteral("ui/language"));
    raw.sync();
    QCOMPARE(raw.status(), QSettings::NoError);
    QSettings probe(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    QCOMPARE(probe.value(QStringLiteral("ui/language")).toString(), QStringLiteral("fr"));
    Settings noLeak;
    QCOMPARE(noLeak.language(), QStringLiteral("en"));
    Settings noLeakRestart;
    QCOMPARE(noLeakRestart.language(), QStringLiteral("en"));
    organization.remove(QStringLiteral("ui/language"));
    organization.sync();
    QCOMPARE(organization.status(), QSettings::NoError);

    raw.setValue(QStringLiteral("ui/language"), QStringLiteral("ja"));
    raw.sync();
    QCOMPARE(raw.status(), QSettings::NoError);
    Settings restored;
    QCOMPARE(restored.language(), QStringLiteral("ja"));
}

#if defined(OMEGAMORPH_SECURESTORE_NATIVE_TEST_DOUBLE)
void SettingsSecureStoreIntegrationTest::nativeBackendWithoutVaultIgnoresBlockedFileStorage()
{
#if defined(OMEGAMORPH_HAVE_OPENSSL)
    QSKIP("This variant has an authenticated file vault; the native-only build runs this case");
#else
    const QString key = QStringLiteral("integration.nativeonly");
    QTemporaryDir outageRoot;
    QVERIFY(outageRoot.isValid());
    QVERIFY(QDir(outageRoot.path()).mkpath(QStringLiteral("OmegaMorph/OmegaMorph")));
    const QString blockedVault = QDir(outageRoot.path()).filePath(
        QStringLiteral("OmegaMorph/OmegaMorph/secure"));
    {
        QFile blocker(blockedVault);
        QVERIFY(blocker.open(QIODevice::WriteOnly | QIODevice::Truncate));
        QCOMPARE(blocker.write("not-a-directory"), qint64(15));
    }

    EnvironmentGuard dataHome(QByteArrayLiteral("XDG_DATA_HOME"));
    dataHome.set(QFile::encodeName(outageRoot.path()));

    // Native-only Keychain/libsecret builds must not touch or depend on the
    // fallback directory, even when its path is unusable.
    QVERIFY(SecureStore::write(key, QStringLiteral("native-only-secret")));
    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    QCOMPARE(SecureStore::read(key, &status), QStringLiteral("native-only-secret"));
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(SecureStore::remove(key));
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::NotFound);
    QVERIFY(SecureStore::remove(key));
    QVERIFY(QFileInfo(blockedVault).isFile());
#endif
}

void SettingsSecureStoreIntegrationTest::nativeOutageFallbackRecoveryAndIsolation()
{
    const QString key = QStringLiteral("integration.nativeoutage");
    const QString first = QStringLiteral("native-value-before-outage");
    const QString rotated = QStringLiteral("fallback-value-during-outage");
    secureStoreTestNativeReset();
    QVERIFY(SecureStore::write(key, first));
    QCOMPARE(secureStoreTestNativeValue(key), first);

    secureStoreTestNativeSetOutage(true);
    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
#if defined(OMEGAMORPH_HAVE_OPENSSL)
    // With the authenticated vault, rotation remains durable during a native
    // outage. A stale native item cannot mask the newer fallback value.
    QVERIFY(SecureStore::write(key, rotated));
    QCOMPARE(SecureStore::read(key, &status), rotated);
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QCOMPARE(secureStoreTestNativeValue(key), first);
    QVERIFY(QFileInfo::exists(secureFilePath(key)));

    secureStoreTestNativeSetOutage(false);
    QCOMPARE(SecureStore::read(key, &status), rotated);
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QCOMPARE(secureStoreTestNativeValue(key), rotated);
    QVERIFY(!QFileInfo::exists(secureFilePath(key)));
#else
    // Without OpenSSL there is deliberately no weaker fallback. The failed
    // rotation does not replace the native item, and an outage is explicit.
    QVERIFY(!SecureStore::write(key, rotated));
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::Unavailable);
    QCOMPARE(secureStoreTestNativeValue(key), first);

    secureStoreTestNativeSetOutage(false);
    QCOMPARE(SecureStore::read(key, &status), first);
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
#endif

    QVERIFY(SecureStore::remove(key));
    QVERIFY(!secureStoreTestNativeContains(key));
    QVERIFY(SecureStore::read(key, &status).isEmpty());
    QCOMPARE(status, SecureStore::ReadStatus::NotFound);
    secureStoreTestNativeReset();
}

void SettingsSecureStoreIntegrationTest::nativeOnlyStoreChurnWithBlockedFileStorage()
{
#if defined(OMEGAMORPH_HAVE_OPENSSL)
    QSKIP("This variant has an authenticated file vault; the native-only build runs this case");
#else
    const QString key = QStringLiteral("integration.nativechurn");
    QTemporaryDir outageRoot;
    QVERIFY(outageRoot.isValid());
    QVERIFY(QDir(outageRoot.path()).mkpath(QStringLiteral("OmegaMorph/OmegaMorph")));
    const QString blockedVault = QDir(outageRoot.path()).filePath(
        QStringLiteral("OmegaMorph/OmegaMorph/secure"));
    {
        QFile blocker(blockedVault);
        QVERIFY(blocker.open(QIODevice::WriteOnly | QIODevice::Truncate));
        QCOMPARE(blocker.write("not-a-directory"), qint64(15));
        blocker.close();
    }

    EnvironmentGuard dataHome(QByteArrayLiteral("XDG_DATA_HOME"));
    dataHome.set(QFile::encodeName(outageRoot.path()));
    secureStoreTestNativeReset();

    // Native-only builds must fully serve write/read/remove churn while the
    // fallback directory path is unusable, and must never touch that path.
    for (int iteration = 0; iteration < 10; ++iteration) {
        const QString value = QStringLiteral("native-churn-%1").arg(iteration);
        QVERIFY(SecureStore::write(key, value));
        QCOMPARE(secureStoreTestNativeValue(key), value);
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QCOMPARE(SecureStore::read(key, &status), value);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
        QVERIFY(SecureStore::contains(key));
        if (iteration % 3 == 2) {
            QVERIFY(SecureStore::remove(key));
            QVERIFY(!secureStoreTestNativeContains(key));
            QCOMPARE(SecureStore::read(key, &status), QString());
            QCOMPARE(status, SecureStore::ReadStatus::NotFound);
        }
    }
    QVERIFY(SecureStore::remove(key));
    QVERIFY(!secureStoreTestNativeContains(key));
    QVERIFY(QFileInfo(blockedVault).isFile());
    secureStoreTestNativeReset();
#endif
}

void SettingsSecureStoreIntegrationTest::nativeOutageRepeatedCycles()
{
    const QString key = QStringLiteral("integration.nativecycles");
    secureStoreTestNativeReset();
    QString current = QStringLiteral("cycle-0");
    QVERIFY(SecureStore::write(key, current));
    QCOMPARE(secureStoreTestNativeValue(key), current);

    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    for (int cycle = 1; cycle <= 4; ++cycle) {
        const QString rotated = QStringLiteral("rotated-%1").arg(cycle);
        secureStoreTestNativeSetOutage(true);
#if defined(OMEGAMORPH_HAVE_OPENSSL)
        // The authenticated vault absorbs the outage: the rotation is durable,
        // the stale native item cannot mask it, and recovery migrates the
        // fallback value back into the native store.
        QVERIFY(SecureStore::write(key, rotated));
        QCOMPARE(SecureStore::read(key, &status), rotated);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
        QCOMPARE(secureStoreTestNativeValue(key), current);
        QVERIFY(QFileInfo::exists(secureFilePath(key)));

        secureStoreTestNativeSetOutage(false);
        QCOMPARE(SecureStore::read(key, &status), rotated);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
        QCOMPARE(secureStoreTestNativeValue(key), rotated);
        QVERIFY(!QFileInfo::exists(secureFilePath(key)));
        current = rotated;
#else
        // Without the vault there is deliberately no weaker fallback: the
        // failed rotation does not replace the native item, and the outage
        // stays explicit until the native backend recovers.
        QVERIFY(!SecureStore::write(key, rotated));
        QCOMPARE(SecureStore::read(key, &status), QString());
        QCOMPARE(status, SecureStore::ReadStatus::Unavailable);
        QCOMPARE(secureStoreTestNativeValue(key), current);

        secureStoreTestNativeSetOutage(false);
        QCOMPARE(SecureStore::read(key, &status), current);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
#endif
    }

    QVERIFY(SecureStore::remove(key));
    QVERIFY(!secureStoreTestNativeContains(key));
    QCOMPARE(SecureStore::read(key, &status), QString());
    QCOMPARE(status, SecureStore::ReadStatus::NotFound);
    secureStoreTestNativeReset();
}

void SettingsSecureStoreIntegrationTest::nativeRemoveFailureDeletesFallbackAndRequiresRetry()
{
#if !defined(OMEGAMORPH_HAVE_OPENSSL)
    QSKIP("The authenticated vault is required to verify fallback deletion during native removal failure");
#else
    const QString key = QStringLiteral("integration.nativeoutage");
    secureStoreTestNativeReset();
    QVERIFY(SecureStore::write(key, QStringLiteral("older-native-value")));
    QCOMPARE(secureStoreTestNativeValue(key), QStringLiteral("older-native-value"));

    secureStoreTestNativeSetOutage(true);
    QVERIFY(SecureStore::write(key, QStringLiteral("newest-fallback-value")));
    QVERIFY(QFileInfo::exists(secureFilePath(key)));

    QVERIFY(!SecureStore::remove(key));
    QVERIFY(!QFileInfo::exists(secureFilePath(key)));
    QCOMPARE(secureStoreTestNativeValue(key), QStringLiteral("older-native-value"));

    secureStoreTestNativeSetOutage(false);
    SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
    QCOMPARE(SecureStore::read(key, &status), QStringLiteral("older-native-value"));
    QCOMPARE(status, SecureStore::ReadStatus::Ok);
    QVERIFY(SecureStore::remove(key));
    QCOMPARE(SecureStore::read(key, &status), QString());
    QCOMPARE(status, SecureStore::ReadStatus::NotFound);
    secureStoreTestNativeReset();
#endif
}
#endif

void SettingsSecureStoreIntegrationTest::cleanupTestCase()
{
    for (const QString &key : integrationKeys())
        SecureStore::remove(key);
    SecureStore::remove(QStringLiteral("device_id"));
#if defined(OMEGAMORPH_SECURESTORE_NATIVE_TEST_DOUBLE)
    secureStoreTestNativeReset();
#endif
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    disableFallbacks(settings);
    settings.clear();
    settings.sync();

    QSettings::setDefaultFormat(static_cast<QSettings::Format>(m_previousSettingsFormat));
    restoreEnvironment(QByteArrayLiteral("HOME"), m_hadHome, m_previousHome);
    restoreEnvironment(QByteArrayLiteral("XDG_DATA_HOME"), m_hadDataHome, m_previousDataHome);
    restoreEnvironment(QByteArrayLiteral("XDG_CONFIG_HOME"), m_hadConfigHome, m_previousConfigHome);
    restoreEnvironment(QByteArrayLiteral("OMEGAMORPH_API_URL"), m_hadApiUrl, m_previousApiUrl);
}

int runSettingsSecureStoreIntegrationTests(int &argc, char **argv)
{
    SettingsSecureStoreIntegrationTest suite;
    return QTest::qExec(&suite, argc, argv);
}
