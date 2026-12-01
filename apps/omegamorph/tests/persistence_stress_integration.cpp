#include "core/SecureStore.h"
#include "core/Settings.h"
#include "models/PresetModel.h"

#include <QtTest/QtTest>

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>

#include <memory>

namespace {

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

// Path of the application data directory relative to XDG_DATA_HOME, so an
// outage root can occupy the vault path of the sandboxed data home.
QString appDataRelative()
{
    const QString base = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    const QString dataHome = QString::fromUtf8(qgetenv("XDG_DATA_HOME"));
    if (dataHome.isEmpty() || !base.startsWith(dataHome))
        return {};
    QString relative = base.mid(dataHome.size());
    if (relative.startsWith(QLatin1Char('/')))
        relative.remove(0, 1);
    return relative;
}

// Occupies <root>/<app-data-relative>/secure with a regular file so no vault
// can be opened or created below the switched data home.
QString blockVaultInRoot(const QString &root)
{
    const QString relative = appDataRelative();
    if (relative.isEmpty())
        return {};
    const QString blocked = QDir(root).filePath(relative + QStringLiteral("/secure"));
    if (!QDir(root).mkpath(relative))
        return {};
    QFile blocker(blocked);
    if (!blocker.open(QIODevice::WriteOnly | QIODevice::Truncate))
        return {};
    blocker.write("not-a-directory");
    blocker.close();
    return QFileInfo(blocked).isFile() ? blocked : QString();
}

class DataHomeGuard final
{
public:
    DataHomeGuard()
        : m_wasSet(qEnvironmentVariableIsSet("XDG_DATA_HOME"))
        , m_value(qgetenv("XDG_DATA_HOME"))
    {
    }

    ~DataHomeGuard() { restore(); }

    void set(const QString &path) { qputenv("XDG_DATA_HOME", QFile::encodeName(path)); }

    void restore()
    {
        if (m_wasSet)
            qputenv("XDG_DATA_HOME", m_value);
        else
            qunsetenv("XDG_DATA_HOME");
    }

private:
    bool m_wasSet;
    QByteArray m_value;
};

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

class PersistenceStressIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void init();
    void cleanup();
    void presetRepeatedAtomicRoundTrips();
    void malformedStoreRecoveryChurn();
    void settingsRoundTripsAndBounds();
    void secureStoreWriteReadRemoveChurn();
    void secureStoreOutageRecoveryCycles();
    void secureStoreCorruptionOutageInterleave();
    void applicationScopeFallbackChurn();
    void qsettingsBlockedStorageRecoveryChurn();
    void localeChoicePersistenceChurn();
    void selectionDebounceChurn();
    void foldersVersionsPublishRestartChurn();

private:
    std::unique_ptr<QTemporaryDir> m_temporary;
    QByteArray m_previousDataHome;
    QByteArray m_previousConfigHome;
    bool m_hadDataHome = false;
    bool m_hadConfigHome = false;
};

void PersistenceStressIntegrationTest::init()
{
    m_temporary = std::make_unique<QTemporaryDir>();
    QVERIFY(m_temporary->isValid());
    m_hadDataHome = qEnvironmentVariableIsSet("XDG_DATA_HOME");
    m_hadConfigHome = qEnvironmentVariableIsSet("XDG_CONFIG_HOME");
    m_previousDataHome = qgetenv("XDG_DATA_HOME");
    m_previousConfigHome = qgetenv("XDG_CONFIG_HOME");
    QVERIFY(qputenv("XDG_DATA_HOME", m_temporary->filePath(QStringLiteral("data")).toUtf8()));
    QVERIFY(qputenv("XDG_CONFIG_HOME", m_temporary->filePath(QStringLiteral("config")).toUtf8()));
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorph"));
    QCoreApplication::setApplicationName(QStringLiteral("PersistenceStress"));
}

void PersistenceStressIntegrationTest::cleanup()
{
    if (m_hadDataHome)
        qputenv("XDG_DATA_HOME", m_previousDataHome);
    else
        qunsetenv("XDG_DATA_HOME");
    if (m_hadConfigHome)
        qputenv("XDG_CONFIG_HOME", m_previousConfigHome);
    else
        qunsetenv("XDG_CONFIG_HOME");
    m_temporary.reset();
}

void PersistenceStressIntegrationTest::presetRepeatedAtomicRoundTrips()
{
    PresetModel model;
    QStringList ids;
    for (int index = 0; index < 8; ++index) {
        const QString id = model.createPreset({
            {QStringLiteral("name"), QStringLiteral("Stress preset %1").arg(index)},
            {QStringLiteral("prompt"), QStringLiteral("Initial prompt %1").arg(index)}
        });
        QVERIFY(!id.isEmpty());
        ids.append(id);
    }
    QCOMPARE(model.userCount(), 8);

    for (int cycle = 0; cycle < 5; ++cycle) {
        for (const QString &id : ids) {
            QVERIFY(model.updatePreset(id, {{QStringLiteral("prompt"), QStringLiteral("Cycle %1").arg(cycle)}}));
            QVERIFY(model.createVersion(id) > 0);
            QVERIFY(model.setFavorite(id, cycle % 2 == 0));
        }
        QVERIFY(model.persist());
        PresetModel reloaded;
        QVERIFY(reloaded.load());
        QCOMPARE(reloaded.userCount(), 8);
        for (const QString &id : ids) {
            const QVariantMap preset = reloaded.presetById(id);
            QVERIFY(!preset.isEmpty());
            QCOMPARE(preset.value(QStringLiteral("prompt")).toString(), QStringLiteral("Cycle %1").arg(cycle));
            QCOMPARE(preset.value(QStringLiteral("isFavorite")).toBool(), cycle % 2 == 0);
            QVERIFY(preset.value(QStringLiteral("currentVersion")).toInt() >= cycle + 1);
        }
    }
}

void PersistenceStressIntegrationTest::malformedStoreRecoveryChurn()
{
    const QList<QByteArray> malformed = {
        QByteArrayLiteral("{broken"),
        QByteArrayLiteral("[]"),
        QByteArrayLiteral("{\"schemaVersion\":1,\"presets\":\"bad\"}"),
        QByteArrayLiteral("{\"schema\":\"omegamorph.preset-library\",\"schemaVersion\":1,\"presets\":[]}")
    };
    for (const QByteArray &contents : malformed) {
        PresetModel model;
        const QString path = model.storagePath();
        QVERIFY(!path.isEmpty());
        QVERIFY(QDir().mkpath(QFileInfo(path).absolutePath()));
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::Truncate));
        QCOMPARE(file.write(contents), contents.size());
        file.close();
        model.load();
        QVERIFY(model.builtInCount() > 0);
        const QString id = model.createPreset({
            {QStringLiteral("name"), QStringLiteral("Recovered preset")},
            {QStringLiteral("prompt"), QStringLiteral("Recovered prompt")}
        });
        QVERIFY(!id.isEmpty());
        QVERIFY(model.persist());

        PresetModel reloaded;
        QVERIFY(reloaded.load());
        QVERIFY(reloaded.containsPreset(id));
        QCOMPARE(reloaded.presetById(id).value(QStringLiteral("prompt")).toString(), QStringLiteral("Recovered prompt"));
    }
}

void PersistenceStressIntegrationTest::settingsRoundTripsAndBounds()
{
    for (int iteration = 0; iteration < 20; ++iteration) {
        Settings settings;
        settings.setMirrorCamera(iteration % 2 == 0);
        settings.setStreamPort(4000 + iteration);
        QVERIFY(settings.setValue(QStringLiteral("ui/counter"), iteration));

        Settings reloaded;
        QCOMPARE(reloaded.mirrorCamera(), iteration % 2 == 0);
        QCOMPARE(reloaded.streamPort(), 4000 + iteration);
        QCOMPARE(reloaded.value(QStringLiteral("ui/counter")).toInt(), iteration);
        if (!Settings::envApiUrlOverrideActive()) {
            const QString url = QStringLiteral("http://127.0.0.1:%1").arg(4100 + iteration);
            QVERIFY(reloaded.trySetApiBaseUrl(url));
            Settings refreshed;
            QCOMPARE(refreshed.apiBaseUrl(), url);
            QVERIFY(refreshed.resetApiBaseUrl());
        }
    }
}

void PersistenceStressIntegrationTest::secureStoreWriteReadRemoveChurn()
{
    if (!SecureStore::isAvailable())
        QSKIP("No secure storage backend is available");
    const QString key = QStringLiteral("stress.persistence.token");
    SecureStore::remove(key);
    const auto cleanup = qScopeGuard([key] { SecureStore::remove(key); });
    for (int iteration = 0; iteration < 30; ++iteration) {
        const QString value = QStringLiteral("synthetic-value-%1-✓").arg(iteration);
        QVERIFY(SecureStore::write(key, value));
        bool ok = false;
        QCOMPARE(SecureStore::read(key, &ok), value);
        QVERIFY(ok);
        QVERIFY(SecureStore::contains(key));
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QCOMPARE(SecureStore::read(key, &status), value);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
        QVERIFY(SecureStore::remove(key));
        QVERIFY(!SecureStore::contains(key));
        QCOMPARE(SecureStore::read(key, &status), QString());
        QCOMPARE(status, SecureStore::ReadStatus::NotFound);
    }
}

void PersistenceStressIntegrationTest::secureStoreOutageRecoveryCycles()
{
    if (!isFileBackend())
        QSKIP("This case targets the DPAPI/OpenSSL file vault");

    const QString key = QStringLiteral("stress.outage.cycles");
    SecureStore::remove(key);
    const auto cleanup = qScopeGuard([key] { SecureStore::remove(key); });

    DataHomeGuard dataHome;
    for (int cycle = 0; cycle < 5; ++cycle) {
        const QString value = QStringLiteral("outage-cycle-%1-✓").arg(cycle);
        QVERIFY(SecureStore::write(key, value));
        SecureStore::ReadStatus status = SecureStore::ReadStatus::Unavailable;
        QCOMPARE(SecureStore::read(key, &status), value);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);

        // Outage: the vault directory path is occupied by a regular file.
        QTemporaryDir outageRoot;
        QVERIFY(outageRoot.isValid());
        const QString blocked = blockVaultInRoot(outageRoot.path());
        QVERIFY(!blocked.isEmpty());
        dataHome.set(outageRoot.path());

        QVERIFY(!SecureStore::write(key, QStringLiteral("during-outage")));
        QVERIFY(SecureStore::read(key, &status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::Unavailable);
        QVERIFY(!SecureStore::contains(key));
        QVERIFY(!SecureStore::remove(key));
        QVERIFY(QFileInfo(blocked).isFile());

        // Recovery: the pre-outage value survives and writes are accepted again.
        dataHome.restore();
        QCOMPARE(SecureStore::read(key, &status), value);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
        const QString rotated = value + QStringLiteral("-rotated");
        QVERIFY(SecureStore::write(key, rotated));
        QCOMPARE(SecureStore::read(key, &status), rotated);
        QCOMPARE(status, SecureStore::ReadStatus::Ok);
    }
}

void PersistenceStressIntegrationTest::secureStoreCorruptionOutageInterleave()
{
    if (!isFileBackend())
        QSKIP("This case targets the DPAPI/OpenSSL file vault");

    const QString key = QStringLiteral("stress.corrupt.outage");
    SecureStore::remove(key);
    const auto cleanup = qScopeGuard([key] { SecureStore::remove(key); });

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
    DataHomeGuard dataHome;
    {
        QTemporaryDir outageRoot;
        QVERIFY(outageRoot.isValid());
        QVERIFY(!blockVaultInRoot(outageRoot.path()).isEmpty());
        dataHome.set(outageRoot.path());
        QVERIFY(SecureStore::read(key, &status).isEmpty());
        QCOMPARE(status, SecureStore::ReadStatus::Unavailable);
        QVERIFY(!SecureStore::write(key, QStringLiteral("during-outage")));
        dataHome.restore();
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

void PersistenceStressIntegrationTest::applicationScopeFallbackChurn()
{
#if !defined(Q_OS_WIN)
    for (int iteration = 0; iteration < 5; ++iteration) {
        const QString key = QStringLiteral("ui/scopeChurn");
        const QString appValue = QStringLiteral("app-%1").arg(iteration);
        const QString orgValue = QStringLiteral("org-%1").arg(iteration);

        Settings settings;
        QVERIFY(settings.setValue(key, appValue));

        // A separate build (organization scope) writes a conflicting value.
        QSettings organization(QSettings::UserScope, QStringLiteral("OmegaMorph"), QString());
        organization.setFallbacksEnabled(false);
        organization.setValue(key, orgValue);
        organization.sync();
        QCOMPARE(organization.status(), QSettings::NoError);

        // With fallbacks enabled the application value wins while present...
        QSettings probe(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        QCOMPARE(probe.value(key).toString(), appValue);
        // ...and the organization value becomes visible only once the
        // application-scope key is absent, proving the two scopes are distinct.
        probe.remove(key);
        probe.sync();
        QCOMPARE(probe.value(key).toString(), orgValue);
        probe.setValue(key, appValue);
        probe.sync();
        QCOMPARE(probe.value(key).toString(), appValue);

        // Production reads never fall back: across restarts the application
        // scope keeps winning.
        Settings reloaded;
        QCOMPARE(reloaded.value(key).toString(), appValue);
        Settings another;
        QCOMPARE(another.value(key).toString(), appValue);

        // With the application key deleted, the organization value must still
        // not leak into Settings.
        QSettings appScope(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        appScope.setFallbacksEnabled(false);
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
#else
    QSKIP("Application-scope fallback semantics are asserted on file-based stores");
#endif
}

void PersistenceStressIntegrationTest::qsettingsBlockedStorageRecoveryChurn()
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

        // Block the backing file: writes fail, roll back, and stay invisible
        // even to a fresh instance while storage is blocked.
        QVERIFY(QFile::setPermissions(file, QFileDevice::ReadOwner));
        QVERIFY(!settings.setValue(blockedKey, iteration));
        QVERIFY(!settings.value(blockedKey).isValid());
        QCOMPARE(settings.value(QStringLiteral("ui/churnCounter")).toInt(), iteration);
        if (!Settings::envApiUrlOverrideActive())
            QVERIFY(!settings.trySetApiBaseUrl(QStringLiteral("http://127.0.0.1:3999/")));
        Settings duringBlock;
        QCOMPARE(duringBlock.value(blockedKey, QStringLiteral("fallback")).toString(),
                 QStringLiteral("fallback"));
        QCOMPARE(duringBlock.value(QStringLiteral("ui/churnCounter")).toInt(), iteration);

        // Once storage is writable again, the same instance recovers (the
        // sticky error handle is rebuilt) and the write round-trips through a
        // restart.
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

void PersistenceStressIntegrationTest::localeChoicePersistenceChurn()
{
    const QStringList locales = {
        QStringLiteral("en"), QStringLiteral("de"), QStringLiteral("es-419"),
        QStringLiteral("zh-Hans"), QStringLiteral("pt_BR"), QStringLiteral("fr"),
    };
    // Every choice must survive repeated restarts (fresh Settings instances).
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

    // Invalid selections are rejected and never displace the persisted choice.
    // (Inputs are trimmed before validation, so "en\n" would normalize to the
    // valid "en" and is deliberately not in this list.)
    Settings settings;
    settings.setLanguage(QStringLiteral("de"));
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

    // A corrupted persisted locale falls back to the default after a restart...
    QSettings raw(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    raw.setFallbacksEnabled(false);
    raw.setValue(QStringLiteral("ui/language"), QStringLiteral("../evil"));
    raw.sync();
    QCOMPARE(raw.status(), QSettings::NoError);
    Settings corrupted;
    QCOMPARE(corrupted.language(), QStringLiteral("en"));
    Settings corruptedAgain;
    QCOMPARE(corruptedAgain.language(), QStringLiteral("en"));

    // ...and an organization-scope locale must never leak into the choice.
    QSettings organization(QSettings::UserScope, QStringLiteral("OmegaMorph"), QString());
    organization.setFallbacksEnabled(false);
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

    // A valid raw value still wins over the default after a restart.
    raw.setValue(QStringLiteral("ui/language"), QStringLiteral("ja"));
    raw.sync();
    QCOMPARE(raw.status(), QSettings::NoError);
    Settings restored;
    QCOMPARE(restored.language(), QStringLiteral("ja"));
}

void PersistenceStressIntegrationTest::selectionDebounceChurn()
{
    PresetModel model;
    QStringList ids;
    for (int index = 0; index < 6; ++index) {
        const QString id = model.createPreset({
            {QStringLiteral("name"), QStringLiteral("Debounce %1").arg(index)},
            {QStringLiteral("prompt"), QStringLiteral("Prompt %1").arg(index)}
        });
        QVERIFY(!id.isEmpty());
        ids.append(id);
    }
    QVERIFY(model.persist());

    const auto persistedSelection = [] {
        QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        settings.setFallbacksEnabled(false);
        return settings.value(QStringLiteral("presetLibrary/selectedPresetId")).toString();
    };

    for (int cycle = 0; cycle < 4; ++cycle) {
        const QString target = ids.at((cycle + 1) % ids.size());
        // A burst of selections coalesces into one bounded trailing flush: with
        // no event processing the persisted selection is still the old one.
        const QString before = persistedSelection();
        for (const QString &id : ids)
            model.setSelectedPresetId(id);
        model.setSelectedPresetId(target);
        QCOMPARE(model.selectedPresetId(), target);
        QCOMPARE(persistedSelection(), before);

        QTRY_VERIFY_WITH_TIMEOUT(persistedSelection() == target, 3000);
        PresetModel reloaded;
        QVERIFY(reloaded.load());
        QCOMPARE(reloaded.selectedPresetId(), target);
    }

    // A model destroyed mid-debounce still flushes its final selection.
    const QString last = ids.last();
    {
        PresetModel transient;
        QVERIFY(transient.load());
        transient.setSelectedPresetId(last);
        QCOMPARE(transient.selectedPresetId(), last);
    }
    QCOMPARE(persistedSelection(), last);
    PresetModel afterDestroy;
    QVERIFY(afterDestroy.load());
    QCOMPARE(afterDestroy.selectedPresetId(), last);

    // Clearing the selection persists an empty id after the debounce window.
    model.clearSelection();
    QTRY_VERIFY_WITH_TIMEOUT(persistedSelection().isEmpty(), 3000);
    PresetModel cleared;
    QVERIFY(cleared.load());
    QCOMPARE(cleared.selectedPresetId(), QString());
}

void PersistenceStressIntegrationTest::foldersVersionsPublishRestartChurn()
{
    PresetModel model;
    const QString folderA = model.createFolder(QStringLiteral("Churn A"));
    const QString folderB = model.createFolder(QStringLiteral("Churn B"));
    QVERIFY(!folderA.isEmpty());
    QVERIFY(!folderB.isEmpty());
    QStringList ids;
    for (int index = 0; index < 3; ++index) {
        const QString id = model.createPreset({
            {QStringLiteral("name"), QStringLiteral("Churn preset %1").arg(index)},
            {QStringLiteral("prompt"), QStringLiteral("Initial %1").arg(index)},
            {QStringLiteral("folderId"), folderA}
        });
        QVERIFY(!id.isEmpty());
        ids.append(id);
    }
    QVERIFY(model.persist());

    for (int cycle = 0; cycle < 5; ++cycle) {
        const QString folderName = QStringLiteral("Churn A cycle %1").arg(cycle);
        QVERIFY(model.renameFolder(folderA, folderName));
        const bool flag = cycle % 2 == 0;
        for (int index = 0; index < ids.size(); ++index) {
            const QString &id = ids.at(index);
            QVERIFY(model.updatePreset(id, {
                {QStringLiteral("prompt"), QStringLiteral("Cycle %1").arg(cycle)}
            }));
            QVERIFY(model.createVersion(id) > 0);
            QVERIFY(model.setFavorite(id, flag));
            QVERIFY(model.updatePreset(id, {{QStringLiteral("published"), flag}}));
            QVERIFY(model.setFolder(id, index == cycle % ids.size() ? folderB : folderA));
        }
        model.setSelectedPresetId(ids.at(cycle % ids.size()));
        QVERIFY(model.persist());

        PresetModel reloaded;
        QVERIFY(reloaded.load());
        QCOMPARE(reloaded.folders().size(), 2);
        QCOMPARE(reloaded.userCount(), 3);
        QCOMPARE(reloaded.selectedPresetId(), ids.at(cycle % ids.size()));
        QString foundName;
        for (const QVariant &folder : reloaded.folders()) {
            const QVariantMap map = folder.toMap();
            if (map.value(QStringLiteral("id")).toString() == folderA)
                foundName = map.value(QStringLiteral("name")).toString();
        }
        QCOMPARE(foundName, folderName);
        for (int index = 0; index < ids.size(); ++index) {
            const QString &id = ids.at(index);
            const QVariantMap preset = reloaded.presetById(id);
            QVERIFY(!preset.isEmpty());
            QCOMPARE(preset.value(QStringLiteral("prompt")).toString(),
                     QStringLiteral("Cycle %1").arg(cycle));
            QCOMPARE(preset.value(QStringLiteral("isFavorite")).toBool(), flag);
            QCOMPARE(preset.value(QStringLiteral("published")).toBool(), flag);
            QCOMPARE(preset.value(QStringLiteral("folderId")).toString(),
                     index == cycle % ids.size() ? folderB : folderA);
            const int currentVersion = preset.value(QStringLiteral("currentVersion")).toInt();
            QVERIFY(currentVersion >= cycle + 3);
            QCOMPARE(reloaded.versionsForPreset(id).size(), currentVersion);
        }
    }
}

QTEST_MAIN(PersistenceStressIntegrationTest)
#include "persistence_stress_integration.moc"
