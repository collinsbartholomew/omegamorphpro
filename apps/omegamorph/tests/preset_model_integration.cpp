#include "preset_model_integration.h"

#include "models/PresetModel.h"

#include <QtTest/QtTest>

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSet>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QTemporaryFile>

namespace {

const QString fixedTime = QStringLiteral("2026-01-02T03:04:05.000Z");

QJsonObject versionJson(int number, const QString &name, const QString &prompt)
{
    return {
        { QStringLiteral("version"), number },
        { QStringLiteral("createdAt"), fixedTime },
        { QStringLiteral("values"), QJsonObject {
            { QStringLiteral("name"), name },
            { QStringLiteral("prompt"), prompt },
            { QStringLiteral("modelFamily"), QStringLiteral("lucy") },
            { QStringLiteral("imageUrl"), QString() }
        } }
    };
}

QJsonObject presetJson(const QString &id, const QString &name, const QString &prompt)
{
    return {
        { QStringLiteral("id"), id },
        { QStringLiteral("name"), name },
        { QStringLiteral("prompt"), prompt },
        { QStringLiteral("modelFamily"), QStringLiteral("lucy") },
        { QStringLiteral("kind"), QStringLiteral("user") },
        { QStringLiteral("createdAt"), fixedTime },
        { QStringLiteral("updatedAt"), fixedTime },
        { QStringLiteral("currentVersion"), 1 },
        { QStringLiteral("versions"), QJsonArray { versionJson(1, name, prompt) } }
    };
}

QJsonObject rootJson(const QJsonArray &presets = {}, const QJsonArray &folders = {})
{
    return {
        { QStringLiteral("schema"), QStringLiteral("omegamorph.preset-library") },
        { QStringLiteral("schemaVersion"), 1 },
        { QStringLiteral("updatedAt"), fixedTime },
        { QStringLiteral("folders"), folders },
        { QStringLiteral("presets"), presets }
    };
}

QByteArray jsonBytes(const QJsonObject &object)
{
    return QJsonDocument(object).toJson(QJsonDocument::Compact);
}

QJsonObject folderJson(const QString &id, const QString &name)
{
    return {
        { QStringLiteral("id"), id },
        { QStringLiteral("name"), name },
        { QStringLiteral("createdAt"), fixedTime },
        { QStringLiteral("updatedAt"), fixedTime }
    };
}

QVariantMap character(const QString &id, const QString &name, const QString &prompt,
                      const QString &image = QStringLiteral("https://example.com/remote.png"))
{
    return {
        { QStringLiteral("id"), id },
        { QStringLiteral("name"), name },
        { QStringLiteral("prompt"), prompt },
        { QStringLiteral("image_url"), image },
        { QStringLiteral("is_favorite"), false },
        { QStringLiteral("created_at"), fixedTime },
        { QStringLiteral("updated_at"), fixedTime }
    };
}

QString createPreset(PresetModel &model, const QString &name, const QString &prompt,
                     const QVariantMap &extra = {})
{
    QVariantMap fields = extra;
    fields.insert(QStringLiteral("name"), name);
    fields.insert(QStringLiteral("prompt"), prompt);
    const QString id = model.createPreset(fields);
    if (id.isEmpty())
        QTest::qFail(qPrintable(model.lastError()), __FILE__, __LINE__);
    return id;
}

QByteArray visibleLibrary(PresetModel &model)
{
    QJsonArray rows;
    for (int row = 0; row < model.rowCount(); ++row)
        rows.append(QJsonObject::fromVariantMap(model.get(row)));
    return QJsonDocument(rows).toJson(QJsonDocument::Compact);
}

struct PermissionGuard
{
    QString path;
    QFileDevice::Permissions permissions;
    bool active = true;

    ~PermissionGuard()
    {
        restore();
    }

    void restore()
    {
        if (active) {
            QFile::setPermissions(path, permissions);
            active = false;
        }
    }
};

}

void PresetModelIntegration::init()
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
    QCoreApplication::setApplicationName(QStringLiteral("OmegaMorphPresetIntegration"));
}

void PresetModelIntegration::cleanup()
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

QString PresetModelIntegration::storePath() const
{
    QString base = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    if (base.isEmpty())
        base = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
               + QStringLiteral("/OmegaMorph");
    return base.isEmpty() ? QString() : base + QStringLiteral("/presets/library.json");
}

QByteArray PresetModelIntegration::readStore() const
{
    QFile file(storePath());
    if (!file.open(QIODevice::ReadOnly))
        return {};
    return file.readAll();
}

void PresetModelIntegration::writeStore(const QByteArray &bytes) const
{
    const QString path = storePath();
    QVERIFY(!path.isEmpty());
    QVERIFY(QDir().mkpath(QFileInfo(path).absolutePath()));
    QFile file(path);
    QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::Truncate));
    QCOMPARE(file.write(bytes), static_cast<qint64>(bytes.size()));
    QVERIFY(file.flush());
}

void PresetModelIntegration::builtinsAreExactAndImmutable()
{
    PresetModel model;
    QVERIFY(model.loaded());
    QCOMPARE(model.storageSchemaVersion(), 1);
    QCOMPARE(model.builtInCount(), 51);
    QCOMPARE(model.userCount(), 0);
    QCOMPARE(model.totalCount(), 51);
    QCOMPARE(model.rowCount(), 51);
    QVERIFY(model.lastError().isEmpty());

    QSet<QString> ids;
    QHash<QString, int> kinds;
    for (int row = 0; row < model.rowCount(); ++row) {
        const QVariantMap preset = model.get(row);
        const QString id = preset.value(QStringLiteral("id")).toString();
        QVERIFY(!id.isEmpty());
        QVERIFY(!ids.contains(id));
        ids.insert(id);
        QVERIFY(preset.value(QStringLiteral("isBuiltIn")).toBool());
        QVERIFY(!preset.value(QStringLiteral("prompt")).toString().trimmed().isEmpty());
        QCOMPARE(model.data(model.index(row, 0), PresetModel::IdRole).toString(), id);
        kinds[preset.value(QStringLiteral("kind")).toString()]++;
    }
    QCOMPARE(ids.size(), 51);
    QCOMPARE(kinds.value(QStringLiteral("restyle")), 21);
    QCOMPARE(kinds.value(QStringLiteral("short")), 11);
    QCOMPARE(kinds.value(QStringLiteral("character")), 15);
    QCOMPARE(kinds.value(QStringLiteral("garment")), 4);
}

void PresetModelIntegration::createEditFoldersFavoritesAndReload()
{
    PresetModel model;
    const QString folder = model.createFolder(QStringLiteral("  Work  "));
    QVERIFY2(!folder.isEmpty(), qPrintable(model.lastError()));
    QVERIFY(model.createFolder(QStringLiteral("work")).isEmpty());
    QVERIFY(!model.lastError().isEmpty());

    const QString id = createPreset(model, QStringLiteral("Alpha"), QStringLiteral("First prompt"), {
        { QStringLiteral("folderId"), folder },
        { QStringLiteral("note"), QStringLiteral("local note") },
        { QStringLiteral("select"), true }
    });
    QVERIFY(model.updatePreset(id, {
        { QStringLiteral("name"), QStringLiteral("Alpha edited") },
        { QStringLiteral("prompt"), QStringLiteral("Edited prompt") },
        { QStringLiteral("description"), QStringLiteral("Edited summary") }
    }));
    QVERIFY(model.setFavorite(id, true));

    const QVariantMap source = model.presetById(id);
    const QString copy = createPreset(model, source.value(QStringLiteral("name")).toString()
                                                   + QStringLiteral(" copy"),
                                      source.value(QStringLiteral("prompt")).toString(), {
        { QStringLiteral("modelFamily"), source.value(QStringLiteral("modelFamily")) },
        { QStringLiteral("folderId"), source.value(QStringLiteral("folderId")) },
        { QStringLiteral("note"), source.value(QStringLiteral("note")) }
    });
    QVERIFY(copy != id);
    QCOMPARE(model.userCount(), 2);
    QCOMPARE(model.presetById(copy).value(QStringLiteral("syncState")).toString(),
             QStringLiteral("local"));
    QVERIFY(model.renameFolder(folder, QStringLiteral("Renamed")));

    PresetModel reloaded;
    QVERIFY(reloaded.load());
    QCOMPARE(reloaded.builtInCount(), 51);
    QCOMPARE(reloaded.userCount(), 2);
    QCOMPARE(reloaded.selectedPresetId(), id);
    const QVariantMap saved = reloaded.presetById(id);
    QCOMPARE(saved.value(QStringLiteral("name")).toString(), QStringLiteral("Alpha edited"));
    QCOMPARE(saved.value(QStringLiteral("prompt")).toString(), QStringLiteral("Edited prompt"));
    QCOMPARE(saved.value(QStringLiteral("shortPrompt")).toString(), QStringLiteral("Edited summary"));
    QCOMPARE(saved.value(QStringLiteral("folderId")).toString(), folder);
    QVERIFY(saved.value(QStringLiteral("isFavorite")).toBool());
    QVERIFY(!reloaded.presetById(copy).value(QStringLiteral("isFavorite")).toBool());
    QCOMPARE(reloaded.folders().size(), 1);
    QCOMPARE(reloaded.folders().first().toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("Renamed"));

    reloaded.setFolderFilter(folder);
    QVERIFY(reloaded.deleteFolder(folder));
    QCOMPARE(reloaded.folderFilter(), QStringLiteral("all"));
    QVERIFY(reloaded.presetById(id).value(QStringLiteral("folderId")).toString().isEmpty());
    QVERIFY(reloaded.removePreset(copy));
    PresetModel finalLoad;
    QCOMPARE(finalLoad.userCount(), 1);
    QVERIFY(finalLoad.folders().isEmpty());
}

void PresetModelIntegration::searchAndFilters()
{
    PresetModel model;
    const QString folder = model.createFolder(QStringLiteral("Grouped"));
    createPreset(model, QStringLiteral("Alpha needle"), QStringLiteral("ordinary"), {
        { QStringLiteral("folderId"), folder }, { QStringLiteral("modelFamily"), QStringLiteral("lucy") }
    });
    createPreset(model, QStringLiteral("Beta"), QStringLiteral("other"), {
        { QStringLiteral("description"), QStringLiteral("Needle summary") },
        { QStringLiteral("modelFamily"), QStringLiteral("lucy-restyle") }
    });
    createPreset(model, QStringLiteral("Gamma"), QStringLiteral("garment"), {
        { QStringLiteral("folderId"), folder }, { QStringLiteral("modelFamily"), QStringLiteral("lucy-vton") }
    });

    model.setActiveTab(QStringLiteral("mine"));
    QCOMPARE(model.rowCount(), 3);
    model.setSearchText(QStringLiteral("NeEdLe"));
    QCOMPARE(model.rowCount(), 2);
    model.setModelFilter(QStringLiteral("lucy-latest"));
    QCOMPARE(model.rowCount(), 1);
    model.setSearchText(QString());
    model.setModelFilter(QStringLiteral("all"));
    model.setFolderFilter(folder);
    QCOMPARE(model.rowCount(), 2);
    model.setFolderFilter(QStringLiteral("none"));
    QCOMPARE(model.rowCount(), 1);
    model.setFolderFilter(QStringLiteral("all"));
    model.setActiveTab(QStringLiteral("all"));
    model.setModelFilter(QStringLiteral("restyle"));
    QCOMPARE(model.rowCount(), 22);
    model.setModelFilter(QStringLiteral("all"));
    model.setActiveTab(QStringLiteral("builtins"));
    model.setSearchText(QStringLiteral("Pirates"));
    QCOMPARE(model.rowCount(), 1);
    QCOMPARE(model.get(0).value(QStringLiteral("id")).toString(),
             QStringLiteral("lucy-restyle-pirates"));
}

void PresetModelIntegration::versionsRollbackAndRetention()
{
    PresetModel model;
    const QString id = createPreset(model, QStringLiteral("Versioned"), QStringLiteral("one"));
    QVERIFY(model.updatePreset(id, {{ QStringLiteral("prompt"), QStringLiteral("two") }}));
    QCOMPARE(model.presetById(id).value(QStringLiteral("currentVersion")).toInt(), 2);
    QCOMPARE(model.createVersion(id), 3);
    QVERIFY(model.rollback(id, 1));
    QCOMPARE(model.presetById(id).value(QStringLiteral("prompt")).toString(), QStringLiteral("one"));
    QVERIFY(!model.rollback(id, 0));
    QVERIFY(!model.lastError().isEmpty());
    QVERIFY(!model.rollback(id, 999));
    QCOMPARE(model.createVersion(id), 4);
    QVERIFY(model.rollback(id, 2));
    QCOMPARE(model.presetById(id).value(QStringLiteral("prompt")).toString(), QStringLiteral("two"));
    QVERIFY(model.rollback(id, 1));

    for (int expected = 5; expected <= 55; ++expected)
        QCOMPARE(model.createVersion(id), expected);
    QVariantList versions = model.versionsForPreset(id);
    QCOMPARE(versions.size(), 50);
    QCOMPARE(versions.first().toMap().value(QStringLiteral("version")).toInt(), 6);
    QCOMPARE(versions.last().toMap().value(QStringLiteral("version")).toInt(), 55);
    QVERIFY(!model.rollback(id, 5));
    QVERIFY(!model.rollback(id, 2));
    QVERIFY(model.rollback(id, 6));
    QCOMPARE(model.presetById(id).value(QStringLiteral("prompt")).toString(), QStringLiteral("one"));

    PresetModel reloaded;
    QVERIFY(reloaded.load());
    versions = reloaded.versionsForPreset(id);
    QCOMPARE(versions.size(), 50);
    QCOMPARE(reloaded.presetById(id).value(QStringLiteral("currentVersion")).toInt(), 6);
}

void PresetModelIntegration::malformedStoresRecover_data()
{
    QTest::addColumn<QByteArray>("bytes");
    QTest::newRow("invalid-json") << QByteArray("{not-json");
    QTest::newRow("empty-file") << QByteArray();
    QTest::newRow("wrong-root") << QByteArray("[]");
    QTest::newRow("future-schema") << jsonBytes({
        { QStringLiteral("schema"), QStringLiteral("omegamorph.preset-library") },
        { QStringLiteral("schemaVersion"), 2 },
        { QStringLiteral("folders"), QJsonArray {} },
        { QStringLiteral("presets"), QJsonArray {} }
    });
    QJsonObject wrongArrays = rootJson();
    wrongArrays.insert(QStringLiteral("presets"), QJsonObject {});
    QTest::newRow("wrong-collections") << jsonBytes(wrongArrays);
}

void PresetModelIntegration::malformedStoresRecover()
{
    QFETCH(QByteArray, bytes);
    writeStore(bytes);
    PresetModel model;
    QVERIFY(model.loaded());
    QCOMPARE(model.builtInCount(), 51);
    QCOMPARE(model.userCount(), 0);
    QVERIFY(!model.lastError().isEmpty());
    QVERIFY(!model.load());
    QCOMPARE(readStore(), bytes);
    QVERIFY(model.persist());
    const QJsonDocument repaired = QJsonDocument::fromJson(readStore());
    QVERIFY(repaired.isObject());
    QCOMPARE(repaired.object().value(QStringLiteral("schemaVersion")).toInt(), 1);
    QVERIFY(repaired.object().value(QStringLiteral("presets")).isArray());
    PresetModel reloaded;
    QVERIFY(reloaded.load());
    QCOMPARE(reloaded.totalCount(), 51);
    QVERIFY(reloaded.lastError().isEmpty());
}

void PresetModelIntegration::duplicateIdsAndVersionsAreRecovered()
{
    QJsonObject first = presetJson(QStringLiteral("duplicate"), QStringLiteral("First"),
                                   QStringLiteral("First prompt"));
    first.insert(QStringLiteral("folderId"), QStringLiteral("folder"));
    first.insert(QStringLiteral("serverId"), QStringLiteral("server-shared"));
    first.insert(QStringLiteral("serverName"), QStringLiteral("Server first"));
    first.insert(QStringLiteral("serverPrompt"), QStringLiteral("Server prompt"));
    first.insert(QStringLiteral("syncState"), QStringLiteral("cached"));
    first.insert(QStringLiteral("versions"), QJsonArray {
        versionJson(1, QStringLiteral("First"), QStringLiteral("First prompt")),
        versionJson(1, QStringLiteral("Duplicate version"), QStringLiteral("Duplicate")),
        versionJson(2, QStringLiteral("Second version"), QStringLiteral("Second prompt")),
        versionJson(0, QStringLiteral("Invalid"), QStringLiteral("Invalid"))
    });
    first.insert(QStringLiteral("currentVersion"), 99);
    QJsonObject duplicate = presetJson(QStringLiteral("duplicate"), QStringLiteral("Second"),
                                       QStringLiteral("Second prompt"));
    QJsonObject builtInCollision = presetJson(QStringLiteral("lucy-restyle-pirates"),
                                              QStringLiteral("Spoof"), QStringLiteral("Spoof"));
    QJsonObject duplicateServer = presetJson(QStringLiteral("other"), QStringLiteral("Other"),
                                             QStringLiteral("Other prompt"));
    duplicateServer.insert(QStringLiteral("serverId"), QStringLiteral("server-shared"));
    QJsonObject survivor = presetJson(QStringLiteral("survivor"), QStringLiteral("Survivor"),
                                      QStringLiteral("Survivor prompt"));
    QJsonObject invalid = presetJson(QStringLiteral("invalid"), QStringLiteral("Invalid"), QString());
    const QJsonArray folders {
        folderJson(QStringLiteral("folder"), QStringLiteral("First folder")),
        folderJson(QStringLiteral("folder"), QStringLiteral("Duplicate folder"))
    };
    writeStore(jsonBytes(rootJson({ first, duplicate, builtInCollision, duplicateServer, survivor, invalid },
                                  folders)));

    PresetModel model;
    QVERIFY(!model.load());
    QVERIFY(model.lastError().contains(QStringLiteral("recovered")));
    QCOMPARE(model.builtInCount(), 51);
    QCOMPARE(model.userCount(), 2);
    QCOMPARE(model.folders().size(), 1);
    QCOMPARE(model.folders().first().toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("First folder"));
    const QVariantMap kept = model.presetById(QStringLiteral("duplicate"));
    QCOMPARE(kept.value(QStringLiteral("name")).toString(), QStringLiteral("First"));
    QCOMPARE(kept.value(QStringLiteral("serverName")).toString(), QString());
    QCOMPARE(kept.value(QStringLiteral("server")).toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("Server first"));
    QCOMPARE(kept.value(QStringLiteral("currentVersion")).toInt(), 2);
    QCOMPARE(kept.value(QStringLiteral("versionCount")).toInt(), 2);
    QVERIFY(model.containsPreset(QStringLiteral("survivor")));
    QVERIFY(!model.containsPreset(QStringLiteral("other")));
    QCOMPARE(model.presetById(QStringLiteral("lucy-restyle-pirates")).value(QStringLiteral("name")).toString(),
             QStringLiteral("Pirates"));

    QVERIFY(model.persist());
    const QByteArray persisted = readStore();
    PresetModel reloaded;
    QVERIFY(reloaded.load());
    QCOMPARE(reloaded.userCount(), 2);
    QCOMPARE(reloaded.versionsForPreset(QStringLiteral("duplicate")).size(), 2);
    QVERIFY(reloaded.persist());
    QCOMPARE(readStore(), persisted);
}

void PresetModelIntegration::builtinImmutabilityAndErrors()
{
    PresetModel model;
    const QString id = QStringLiteral("lucy-restyle-pirates");
    const QVariantMap before = model.presetById(id);
    QVERIFY(!model.updatePreset(id, {{ QStringLiteral("name"), QStringLiteral("Changed") }}));
    QVERIFY(!model.lastError().isEmpty());
    QVERIFY(!model.renamePreset(id, QStringLiteral("Changed")));
    QVERIFY(!model.setFavorite(id, true));
    QVERIFY(!model.setFolder(id, QStringLiteral("missing")));
    QCOMPARE(model.createVersion(id), 0);
    QVERIFY(!model.rollback(id, 1));
    QVERIFY(!model.removePreset(id));
    QVERIFY(!model.linkServerCharacter(id, character(QStringLiteral("server-new"),
                                                     QStringLiteral("Server"), QStringLiteral("Prompt"))));
    QVERIFY(!model.requestServerSync(id));
    QVERIFY(!model.requestServerDelete(id));
    model.move(0, 1);
    QCOMPARE(model.get(0).value(QStringLiteral("id")).toString(), id);
    QCOMPARE(model.presetById(id).value(QStringLiteral("name")).toString(),
             before.value(QStringLiteral("name")));
    QCOMPARE(model.presetById(id).value(QStringLiteral("prompt")).toString(),
             before.value(QStringLiteral("prompt")));
    QVERIFY(!model.presetById(id).value(QStringLiteral("isFavorite")).toBool());
    QCOMPARE(model.totalCount(), 51);

    const QString copy = createPreset(model, before.value(QStringLiteral("name")).toString()
                                                   + QStringLiteral(" copy"),
                                      before.value(QStringLiteral("prompt")).toString(), {
        { QStringLiteral("modelFamily"), before.value(QStringLiteral("modelFamily")) },
        { QStringLiteral("imageUrl"), before.value(QStringLiteral("imageUrl")) }
    });
    QVERIFY(!model.presetById(copy).value(QStringLiteral("isBuiltIn")).toBool());
    QCOMPARE(model.presetById(id).value(QStringLiteral("name")).toString(),
             before.value(QStringLiteral("name")));
    QVERIFY(model.createPreset({{ QStringLiteral("name"), QString() },
                                { QStringLiteral("prompt"), QString() }}).isEmpty());
    QVERIFY(!model.lastError().isEmpty());
}

void PresetModelIntegration::serverReconciliationKeepsLocalAndServerSeparate()
{
    PresetModel model;
    const QString id = createPreset(model, QStringLiteral("Local"), QStringLiteral("Local prompt"), {
        { QStringLiteral("imageUrl"), QStringLiteral("https://example.com/local.png") }
    });
    QSignalSpy createSpy(&model, &PresetModel::characterCreateRequested);
    QSignalSpy updateSpy(&model, &PresetModel::characterUpdateRequested);
    QSignalSpy deleteSpy(&model, &PresetModel::characterDeleteRequested);
    QVERIFY(model.requestServerSync(id));
    QCOMPARE(createSpy.count(), 1);
    QCOMPARE(createSpy.first().at(1).toMap().value(QStringLiteral("prompt")).toString(),
             QStringLiteral("Local prompt"));
    QVariantMap local = model.presetById(id);
    QVERIFY(local.value(QStringLiteral("serverId")).toString().isEmpty());
    QCOMPARE(local.value(QStringLiteral("syncState")).toString(), QStringLiteral("local"));

    QVariantMap remote = character(QStringLiteral("server-1"), QStringLiteral("Remote"),
                                   QStringLiteral("Remote prompt"));
    QVERIFY(model.linkServerCharacter(id, remote));
    local = model.presetById(id);
    QCOMPARE(local.value(QStringLiteral("name")).toString(), QStringLiteral("Local"));
    QCOMPARE(local.value(QStringLiteral("prompt")).toString(), QStringLiteral("Local prompt"));
    QCOMPARE(local.value(QStringLiteral("syncState")).toString(), QStringLiteral("conflict"));
    QVERIFY(local.value(QStringLiteral("localChanges")).toBool());
    QVERIFY(!local.value(QStringLiteral("isFavorite")).toBool());
    const QVariantMap server = local.value(QStringLiteral("server")).toMap();
    QCOMPARE(server.value(QStringLiteral("name")).toString(), QStringLiteral("Remote"));
    QCOMPARE(server.value(QStringLiteral("prompt")).toString(), QStringLiteral("Remote prompt"));
    QVERIFY(!server.value(QStringLiteral("is_favorite")).toBool());

    QVERIFY(model.setFavorite(id, true));
    QVERIFY(model.requestServerSync(id));
    QCOMPARE(updateSpy.count(), 1);
    const QVariantMap update = updateSpy.first().at(2).toMap();
    QCOMPARE(update.value(QStringLiteral("name")).toString(), QStringLiteral("Local"));
    QCOMPARE(update.value(QStringLiteral("prompt")).toString(), QStringLiteral("Local prompt"));
    QVERIFY(update.value(QStringLiteral("is_favorite")).toBool());
    remote.insert(QStringLiteral("is_favorite"), true);
    remote.insert(QStringLiteral("name"), QStringLiteral("Local"));
    remote.insert(QStringLiteral("prompt"), QStringLiteral("Local prompt"));
    remote.insert(QStringLiteral("image_url"), QStringLiteral("https://example.com/local.png"));
    const QVariantMap summary = model.reconcileServerResponse({{ QStringLiteral("character"), remote }});
    QVERIFY(summary.value(QStringLiteral("persisted")).toBool());
    local = model.presetById(id);
    QCOMPARE(local.value(QStringLiteral("syncState")).toString(), QStringLiteral("synced"));
    QVERIFY(!local.value(QStringLiteral("localChanges")).toBool());
    QVERIFY(local.value(QStringLiteral("serverPresent")).toBool());

    PresetModel reloaded;
    local = reloaded.presetById(id);
    QVERIFY(!local.value(QStringLiteral("serverPresent")).toBool());
    QCOMPARE(local.value(QStringLiteral("syncState")).toString(), QStringLiteral("cached"));
    QCOMPARE(local.value(QStringLiteral("server")).toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("Local"));
    const QVariantMap missing = reloaded.reconcileServerCharacters({});
    QCOMPARE(missing.value(QStringLiteral("missing")).toInt(), 1);
    QCOMPARE(reloaded.presetById(id).value(QStringLiteral("syncState")).toString(),
             QStringLiteral("missing"));
    const QByteArray missingBytes = readStore();
    reloaded.reconcileServerCharacters({});
    QCOMPARE(readStore(), missingBytes);
    QSignalSpy reloadDeleteSpy(&reloaded, &PresetModel::characterDeleteRequested);
    QVERIFY(reloaded.requestServerDelete(id));
    QCOMPARE(reloadDeleteSpy.count(), 1);
    QVERIFY(!reloaded.presetById(id).value(QStringLiteral("serverId")).toString().isEmpty());
    QVERIFY(reloaded.confirmServerCharacterDeleted(QStringLiteral("server-1")));
    QCOMPARE(reloaded.presetById(id).value(QStringLiteral("syncState")).toString(),
             QStringLiteral("local"));
    QVERIFY(reloaded.presetById(id).value(QStringLiteral("serverId")).toString().isEmpty());
    QCOMPARE(reloaded.presetById(id).value(QStringLiteral("prompt")).toString(),
             QStringLiteral("Local prompt"));

    const QString other = createPreset(reloaded, QStringLiteral("Other"), QStringLiteral("Other prompt"));
    QVERIFY(reloaded.linkServerCharacter(other, remote));
    const QString third = createPreset(reloaded, QStringLiteral("Third"), QStringLiteral("Third prompt"));
    QVERIFY(!reloaded.linkServerCharacter(third, remote));
    QCOMPARE(reloaded.upsertServerCharacter(remote), other);
    QVERIFY(!reloaded.linkServerCharacter(third, remote));
    QCOMPARE(reloaded.userCount(), 3);
    QCOMPARE(deleteSpy.count(), 0);
}

void PresetModelIntegration::persistenceIsAtomicAndIdempotent()
{
    PresetModel model;
    const QString folder = model.createFolder(QStringLiteral("Folder"));
    const QString id = createPreset(model, QStringLiteral("Persistent"), QStringLiteral("Prompt"), {
        { QStringLiteral("folderId"), folder }
    });
    QVERIFY(model.persist());
    const QByteArray original = readStore();
    const QDateTime modified = QFileInfo(storePath()).lastModified();
    QVERIFY(model.persist());
    QCOMPARE(readStore(), original);
    QCOMPARE(QFileInfo(storePath()).lastModified(), modified);
    const QByteArray visible = visibleLibrary(model);
    QVERIFY(model.load());
    QCOMPARE(visibleLibrary(model), visible);
    QVERIFY(model.load());
    QCOMPARE(visibleLibrary(model), visible);
    QCOMPARE(readStore(), original);

    const QString directory = QFileInfo(storePath()).absolutePath();
    PermissionGuard permissions { directory, QFile::permissions(directory) };
    QVERIFY(QFile::setPermissions(directory, QFileDevice::ReadOwner | QFileDevice::ExeOwner));
    QTemporaryFile probe(QDir(directory).filePath(QStringLiteral(".probe-XXXXXX")));
    if (probe.open()) {
        probe.close();
        permissions.restore();
        QSKIP("The current user can bypass directory write permissions");
    }
    probe.close();
    QSignalSpy errorSpy(&model, &PresetModel::lastErrorChanged);
    QVERIFY(!model.renamePreset(id, QStringLiteral("Not durable")));
    QVERIFY(!model.lastError().isEmpty());
    QVERIFY(errorSpy.count() > 0);
    QCOMPARE(model.presetById(id).value(QStringLiteral("name")).toString(),
             QStringLiteral("Persistent"));
    QVERIFY(model.createPreset({{ QStringLiteral("name"), QStringLiteral("Also not durable") },
                                { QStringLiteral("prompt"), QStringLiteral("Prompt") }}).isEmpty());
    QCOMPARE(model.userCount(), 1);
    QCOMPARE(readStore(), original);
    permissions.restore();
    QVERIFY(model.renamePreset(id, QStringLiteral("Durable")));
    QVERIFY(model.lastError().isEmpty());
    QVERIFY(readStore() != original);
    const QStringList leftovers = QDir(directory).entryList(QDir::Files | QDir::NoDotAndDotDot);
    QCOMPARE(leftovers, QStringList { QStringLiteral("library.json") });
}

void PresetModelIntegration::failedReloadKeepsCurrentLibrary()
{
    PresetModel model;
    const QString folder = model.createFolder(QStringLiteral("Keep"));
    const QString id = createPreset(model, QStringLiteral("Keep me"), QStringLiteral("Safe prompt"), {
        { QStringLiteral("folderId"), folder }
    });
    const QByteArray malformed("{broken");
    writeStore(malformed);
    QVERIFY(!model.load());
    QVERIFY(!model.lastError().isEmpty());
    QCOMPARE(model.userCount(), 1);
    QCOMPARE(model.folders().size(), 1);
    QCOMPARE(model.presetById(id).value(QStringLiteral("name")).toString(), QStringLiteral("Keep me"));
    QCOMPARE(readStore(), malformed);
    QVERIFY(model.persist());
    PresetModel recovered;
    QVERIFY(recovered.load());
    QCOMPARE(recovered.userCount(), 1);
    QCOMPARE(recovered.presetById(id).value(QStringLiteral("prompt")).toString(),
             QStringLiteral("Safe prompt"));
}

void PresetModelIntegration::selectionDebounceCoalescesAndSurvivesRestart()
{
    PresetModel model;
    QStringList ids;
    for (int index = 0; index < 6; ++index)
        ids.append(createPreset(model, QStringLiteral("Debounce %1").arg(index),
                                QStringLiteral("Prompt %1").arg(index)));
    QVERIFY(model.persist());

    const auto persistedSelection = [] {
        QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        settings.setFallbacksEnabled(false);
        return settings.value(QStringLiteral("presetLibrary/selectedPresetId")).toString();
    };

    for (int cycle = 0; cycle < 4; ++cycle) {
        const QString target = ids.at((cycle + 1) % ids.size());
        // A burst of selections coalesces into one bounded trailing flush: with
        // no event processing the persisted selection is still the previous one.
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

    // A model destroyed while the debounce is still pending flushes its final
    // selection from the destructor, so the choice survives an abrupt exit.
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

void PresetModelIntegration::folderStateSurvivesRestartChurn()
{
    PresetModel model;
    QStringList folderIds;
    for (int index = 0; index < 4; ++index) {
        const QString id = model.createFolder(QStringLiteral("Folder %1").arg(index));
        QVERIFY2(!id.isEmpty(), qPrintable(model.lastError()));
        folderIds.append(id);
    }
    QStringList presetIds;
    for (int index = 0; index < 4; ++index) {
        presetIds.append(createPreset(model, QStringLiteral("P%1").arg(index),
                                      QStringLiteral("prompt %1").arg(index), {
            { QStringLiteral("folderId"), folderIds.at(index) }
        }));
    }
    QVERIFY(model.persist());

    // Renames and moves accumulate on the live model, so track the expected
    // state per id instead of assuming each cycle starts from the initial one.
    QHash<QString, QString> expectedFolderName;
    QHash<QString, QString> expectedPresetFolder;
    for (int index = 0; index < folderIds.size(); ++index) {
        expectedFolderName.insert(folderIds.at(index), QStringLiteral("Folder %1").arg(index));
        expectedPresetFolder.insert(presetIds.at(index), folderIds.at(index));
    }

    for (int cycle = 0; cycle < 3; ++cycle) {
        const int renamedIndex = cycle % folderIds.size();
        const QString renamed = QStringLiteral("Renamed %1").arg(cycle);
        QVERIFY(model.renameFolder(folderIds.at(renamedIndex), renamed));
        expectedFolderName.insert(folderIds.at(renamedIndex), renamed);
        const int movedIndex = cycle % presetIds.size();
        const QString targetFolder = folderIds.at((cycle + 1) % folderIds.size());
        QVERIFY(model.setFolder(presetIds.at(movedIndex), targetFolder));
        expectedPresetFolder.insert(presetIds.at(movedIndex), targetFolder);
        QVERIFY(model.persist());

        PresetModel reloaded;
        QVERIFY(reloaded.load());
        QCOMPARE(reloaded.folders().size(), folderIds.size());
        QCOMPARE(reloaded.userCount(), presetIds.size());
        for (int index = 0; index < folderIds.size(); ++index) {
            bool found = false;
            for (const QVariant &folder : reloaded.folders()) {
                const QVariantMap map = folder.toMap();
                if (map.value(QStringLiteral("id")).toString() != folderIds.at(index))
                    continue;
                found = true;
                QCOMPARE(map.value(QStringLiteral("name")).toString(),
                         expectedFolderName.value(folderIds.at(index)));
            }
            QVERIFY(found);
        }
        for (int index = 0; index < presetIds.size(); ++index) {
            const QVariantMap preset = reloaded.presetById(presetIds.at(index));
            QVERIFY(!preset.isEmpty());
            QCOMPARE(preset.value(QStringLiteral("folderId")).toString(),
                     expectedPresetFolder.value(presetIds.at(index)));
        }
    }

    // Deleting a folder clears its presets' folderId and survives a restart.
    // presetIds.first() was moved during the churn, so delete the folder it
    // currently belongs to.
    const QString deletedFolder = expectedPresetFolder.value(presetIds.first());
    QVERIFY(model.deleteFolder(deletedFolder));
    PresetModel reloaded;
    QVERIFY(reloaded.load());
    QCOMPARE(reloaded.folders().size(), folderIds.size() - 1);
    QCOMPARE(reloaded.presetById(presetIds.first()).value(QStringLiteral("folderId")).toString(),
             QString());
    for (int index = 1; index < presetIds.size(); ++index) {
        const QString expected = expectedPresetFolder.value(presetIds.at(index));
        QCOMPARE(reloaded.presetById(presetIds.at(index)).value(QStringLiteral("folderId")).toString(),
                 expected == deletedFolder ? QString() : expected);
    }
}

void PresetModelIntegration::restartChurnSurvivesInterleavedCorruption()
{
    PresetModel model;
    const QString folder = model.createFolder(QStringLiteral("Survivor folder"));
    QVERIFY(!folder.isEmpty());
    const QString id = createPreset(model, QStringLiteral("Survivor"), QStringLiteral("v0"), {
        { QStringLiteral("folderId"), folder }
    });
    QVERIFY(model.updatePreset(id, {{ QStringLiteral("published"), true }}));
    QVERIFY(model.createVersion(id) > 0);
    QVERIFY(model.persist());

    const QByteArray malformed("{broken");
    for (int cycle = 0; cycle < 4; ++cycle) {
        // A fresh "process" observes the corrupted store: load fails, the file
        // is not silently rewritten, and only builtins are visible.
        writeStore(malformed);
        PresetModel victim;
        QVERIFY(!victim.load());
        QVERIFY(!victim.lastError().isEmpty());
        QCOMPARE(victim.userCount(), 0);
        QCOMPARE(victim.folders().size(), 0);
        QCOMPARE(readStore(), malformed);

        // The surviving instance re-persists, repairing the store, and the
        // folders/versions/publish state round-trips through the next restart.
        const QString prompt = QStringLiteral("v%1").arg(cycle + 1);
        QVERIFY(model.updatePreset(id, {{ QStringLiteral("prompt"), prompt }}));
        QVERIFY(model.persist());
        PresetModel reloaded;
        QVERIFY(reloaded.load());
        QVERIFY(reloaded.lastError().isEmpty());
        QCOMPARE(reloaded.userCount(), 1);
        QCOMPARE(reloaded.folders().size(), 1);
        const QVariantMap preset = reloaded.presetById(id);
        QVERIFY(!preset.isEmpty());
        QCOMPARE(preset.value(QStringLiteral("prompt")).toString(), prompt);
        QCOMPARE(preset.value(QStringLiteral("published")).toBool(), true);
        QCOMPARE(preset.value(QStringLiteral("folderId")).toString(), folder);
        const int currentVersion = preset.value(QStringLiteral("currentVersion")).toInt();
        QVERIFY(currentVersion >= cycle + 4);
        QCOMPARE(reloaded.versionsForPreset(id).size(), currentVersion);
    }
}

void PresetModelIntegration::applicationScopeSelectionDoesNotLeak()
{
#if !defined(Q_OS_WIN)
    // QSettings pins its storage path process-wide after first use, so earlier
    // tests in this binary may have left application-scope presetLibrary state;
    // clear it to make this case deterministic.
    {
        QSettings appScope(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        appScope.setFallbacksEnabled(false);
        appScope.remove(QStringLiteral("presetLibrary"));
        appScope.sync();
        QCOMPARE(appScope.status(), QSettings::NoError);
    }

    // Inject organization-scope preset UI state before any application-scope
    // presetLibrary keys exist.
    QSettings organization(QSettings::UserScope, QStringLiteral("OmegaMorph"), QString());
    organization.setFallbacksEnabled(false);
    organization.beginGroup(QStringLiteral("presetLibrary"));
    organization.setValue(QStringLiteral("schemaVersion"), 1);
    organization.setValue(QStringLiteral("selectedPresetId"), QStringLiteral("org-injected"));
    organization.setValue(QStringLiteral("activeTab"), QStringLiteral("mine"));
    organization.endGroup();
    organization.sync();
    QCOMPARE(organization.status(), QSettings::NoError);

    // A fallback-enabled probe observes the injected values, proving the
    // organization-scope file carries them and the scopes are distinct.
    QSettings probe(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    QCOMPARE(probe.value(QStringLiteral("presetLibrary/selectedPresetId")).toString(),
             QStringLiteral("org-injected"));
    QCOMPARE(probe.value(QStringLiteral("presetLibrary/activeTab")).toString(),
             QStringLiteral("mine"));

    // A fresh model must ignore the organization scope entirely.
    PresetModel fresh;
    QVERIFY(fresh.loaded());
    QCOMPARE(fresh.selectedPresetId(), QString());
    QCOMPARE(fresh.activeTab(), QStringLiteral("all"));

    // A real selection is stored in the application scope and wins after a
    // restart even while the organization scope still claims otherwise.
    const QString id = createPreset(fresh, QStringLiteral("Scoped"), QStringLiteral("Scoped prompt"));
    QVERIFY(fresh.selectPreset(id));
    QVERIFY(fresh.persist());
    organization.setValue(QStringLiteral("presetLibrary/selectedPresetId"), QStringLiteral("org-bogus"));
    organization.sync();
    QCOMPARE(organization.status(), QSettings::NoError);

    PresetModel reloaded;
    QVERIFY(reloaded.load());
    QCOMPARE(reloaded.selectedPresetId(), id);
    QCOMPARE(reloaded.activeTab(), QStringLiteral("all"));
    QSettings probeAfter(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    QCOMPARE(probeAfter.value(QStringLiteral("presetLibrary/selectedPresetId")).toString(), id);

    organization.remove(QStringLiteral("presetLibrary"));
    organization.sync();
    QCOMPARE(organization.status(), QSettings::NoError);
#else
    QSKIP("Application-scope fallback semantics are asserted on file-based stores");
#endif
}

QTEST_MAIN(PresetModelIntegration)
#include "preset_model_integration.moc"
