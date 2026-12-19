#include "PresetModel.h"

#include "BuiltinPresets.h"

#include <algorithm>
#include <limits>

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>
#include <QSet>
#include <QSettings>
#include <QStandardPaths>
#include <QUrl>
#include <QUuid>

namespace {

constexpr qint64 maxStoreBytes = 8 * 1024 * 1024;
constexpr int maxUserPresets = 200;
constexpr int maxFolders = 100;
constexpr int maxVersions = 50;
constexpr int maxServerBatch = 200;
constexpr int settingsPersistDelayMs = 75;
const QString fallbackTimestamp = QStringLiteral("1970-01-01T00:00:00.000Z");

QString timestamp()
{
    return QDateTime::currentDateTimeUtc().toString(Qt::ISODateWithMs);
}

QString normalizedTab(QString tab)
{
    tab = tab.trimmed().toLower();
    if (tab == QStringLiteral("builtin") || tab == QStringLiteral("built-in")
        || tab == QStringLiteral("builtins") || tab == QStringLiteral("built-ins"))
        return QStringLiteral("builtin");
    if (tab == QStringLiteral("mine") || tab == QStringLiteral("user")
        || tab == QStringLiteral("users") || tab == QStringLiteral("custom"))
        return QStringLiteral("mine");
    return QStringLiteral("all");
}

QString normalizedFamily(QString family)
{
    family = family.trimmed().toLower();
    if (family.isEmpty() || family == QStringLiteral("*"))
        return QStringLiteral("all");
    if (family == QStringLiteral("restyle") || family == QStringLiteral("lucy-restyle-2")
        || family == QStringLiteral("lucy-restyle-latest")
        || family == QStringLiteral("lucy-restyle-v2v"))
        return QStringLiteral("lucy-restyle");
    if (family == QStringLiteral("vton") || family == QStringLiteral("tryon")
        || family == QStringLiteral("try-on") || family == QStringLiteral("lucy-vton-3.5")
        || family == QStringLiteral("lucy-vton-3.6")
        || family == QStringLiteral("lucy-vton-latest"))
        return QStringLiteral("lucy-vton");
    if (family == QStringLiteral("lucy-2.1") || family == QStringLiteral("lucy-2.5")
        || family == QStringLiteral("lucy-2.6") || family == QStringLiteral("lucy-latest")
        || family == QStringLiteral("edit"))
        return QStringLiteral("lucy");
    return family;
}

QString defaultMode(const QString &family, const QString &image)
{
    if (family == QStringLiteral("lucy-vton"))
        return QStringLiteral("garment");
    if (family == QStringLiteral("lucy") && !image.isEmpty())
        return QStringLiteral("character");
    return QStringLiteral("prompt");
}

bool validRemoteImage(const QString &value)
{
    if (value.size() > 2000 || value.isEmpty())
        return false;
    const QUrl url(value);
    if (!url.isValid() || !url.userName().isEmpty() || !url.password().isEmpty())
        return false;
    const QString scheme = url.scheme().toLower();
    if (scheme == QStringLiteral("https"))
        return !url.host().isEmpty();
    if (scheme == QStringLiteral("http")) {
        const QString host = url.host().toLower();
        return host == QStringLiteral("127.0.0.1") || host == QStringLiteral("::1")
               || host == QStringLiteral("localhost");
    }
    return false;
}

QString remoteImage(const QString &value)
{
    const QString trimmed = value.trimmed();
    return validRemoteImage(trimmed) ? trimmed : QString();
}

QString localOrRemoteImage(QString value)
{
    value = value.trimmed();
    if (value.isEmpty() || value.size() > 4096 || value.contains(QChar::Null))
        return {};
    if (validRemoteImage(value))
        return value;
    const QUrl url(value);
    if (url.scheme().compare(QStringLiteral("file"), Qt::CaseInsensitive) == 0)
        value = url.toLocalFile();
    if (value.startsWith(QStringLiteral("qrc:/")))
        return value;
    const QFileInfo info(value);
    return info.isAbsolute() ? QDir::cleanPath(info.absoluteFilePath()) : QString();
}

QVariant aliasedValue(const QVariantMap &map, std::initializer_list<const char *> keys)
{
    for (const char *key : keys) {
        const QString name = QString::fromLatin1(key);
        if (map.contains(name))
            return map.value(name);
    }
    return {};
}

QString normalizedVisibility(const QVariant &value)
{
    const QString visibility = value.toString().trimmed().toLower();
    return visibility == QStringLiteral("shared") ? QStringLiteral("shared")
                                                  : QStringLiteral("private");
}

QString serverIdentifier(const QVariantMap &map)
{
    return aliasedValue(map, { "id", "_id" }).toString().trimmed().left(256);
}

bool validLocalEntry(const PresetEntry &entry)
{
    return !entry.id.isEmpty() && entry.id.size() <= 256 && !entry.name.isEmpty()
           && entry.modelFamily != QStringLiteral("all") && !entry.modelFamily.isEmpty()
           && (!entry.prompt.trimmed().isEmpty() || !entry.imageUrl.isEmpty());
}

QVariantMap snapshotValues(const PresetEntry &entry)
{
    return {
        { QStringLiteral("name"), entry.name },
        { QStringLiteral("shortPrompt"), entry.shortPrompt },
        { QStringLiteral("description"), entry.shortPrompt },
        { QStringLiteral("prompt"), entry.prompt },
        { QStringLiteral("imageUrl"), entry.imageUrl },
        { QStringLiteral("thumbnailUrl"), entry.thumbnailUrl },
        { QStringLiteral("generatedThumbnailUrl"), entry.generatedThumbnailUrl },
        { QStringLiteral("modelFamily"), entry.modelFamily },
        { QStringLiteral("mode"), entry.mode },
        { QStringLiteral("kind"), entry.kind },
        { QStringLiteral("note"), entry.note },
        { QStringLiteral("visibility"), entry.visibility },
        { QStringLiteral("enhance"), entry.enhance },
        { QStringLiteral("published"), entry.published }
    };
}

bool applySnapshotValues(PresetEntry &entry, const QVariantMap &values)
{
    PresetEntry candidate = entry;
    QVariant value = values.value(QStringLiteral("name"));
    if (value.isValid())
        candidate.name = value.toString().trimmed().left(200);
    value = values.value(QStringLiteral("shortPrompt"));
    if (!value.isValid())
        value = values.value(QStringLiteral("description"));
    if (value.isValid())
        candidate.shortPrompt = value.toString().left(1000);
    value = values.value(QStringLiteral("prompt"));
    if (value.isValid())
        candidate.prompt = value.toString().trimmed().left(5000);
    value = values.value(QStringLiteral("imageUrl"));
    if (value.isValid())
        candidate.imageUrl = localOrRemoteImage(value.toString());
    value = values.value(QStringLiteral("thumbnailUrl"));
    if (value.isValid())
        candidate.thumbnailUrl = localOrRemoteImage(value.toString());
    value = values.value(QStringLiteral("generatedThumbnailUrl"));
    if (value.isValid())
        candidate.generatedThumbnailUrl = localOrRemoteImage(value.toString());
    value = values.value(QStringLiteral("modelFamily"));
    if (value.isValid())
        candidate.modelFamily = normalizedFamily(value.toString());
    value = values.value(QStringLiteral("mode"));
    if (value.isValid())
        candidate.mode = value.toString().left(64);
    value = values.value(QStringLiteral("kind"));
    if (value.isValid())
        candidate.kind = value.toString().left(64);
    value = values.value(QStringLiteral("note"));
    if (value.isValid())
        candidate.note = value.toString().left(1000);
    value = values.value(QStringLiteral("visibility"));
    if (value.isValid())
        candidate.visibility = normalizedVisibility(value);
    value = values.value(QStringLiteral("enhance"));
    if (value.isValid())
        candidate.enhance = value.toBool();
    value = values.value(QStringLiteral("published"));
    if (value.isValid())
        candidate.published = value.toBool();
    if (candidate.modelFamily.isEmpty() || candidate.modelFamily == QStringLiteral("all"))
        candidate.modelFamily = QStringLiteral("lucy");
    if (candidate.mode.isEmpty())
        candidate.mode = defaultMode(candidate.modelFamily, candidate.imageUrl);
    if (!validLocalEntry(candidate))
        return false;
    entry = std::move(candidate);
    return true;
}

QVariantMap versionMap(const PresetVersion &version)
{
    QVariantMap map = version.values;
    map.insert(QStringLiteral("version"), version.version);
    map.insert(QStringLiteral("createdAt"), version.createdAt);
    return map;
}

QVariantList versionList(const PresetEntry &entry)
{
    QVariantList result;
    result.reserve(entry.versions.size());
    for (const PresetVersion &version : entry.versions)
        result.append(versionMap(version));
    return result;
}

QJsonObject versionJson(const PresetVersion &version)
{
    return {
        { QStringLiteral("version"), version.version },
        { QStringLiteral("createdAt"), version.createdAt },
        { QStringLiteral("values"), QJsonObject::fromVariantMap(version.values) }
    };
}

QJsonObject entryJson(const PresetEntry &entry)
{
    QJsonArray versions;
    for (const PresetVersion &version : entry.versions)
        versions.append(versionJson(version));
    return {
        { QStringLiteral("id"), entry.id },
        { QStringLiteral("name"), entry.name },
        { QStringLiteral("shortPrompt"), entry.shortPrompt },
        { QStringLiteral("prompt"), entry.prompt },
        { QStringLiteral("imageUrl"), entry.imageUrl },
        { QStringLiteral("thumbnailUrl"), entry.thumbnailUrl },
        { QStringLiteral("generatedThumbnailUrl"), entry.generatedThumbnailUrl },
        { QStringLiteral("modelFamily"), entry.modelFamily },
        { QStringLiteral("mode"), entry.mode },
        { QStringLiteral("kind"), entry.kind },
        { QStringLiteral("folderId"), entry.folderId },
        { QStringLiteral("note"), entry.note },
        { QStringLiteral("visibility"), entry.visibility },
        { QStringLiteral("createdAt"), entry.createdAt },
        { QStringLiteral("updatedAt"), entry.updatedAt },
        { QStringLiteral("syncState"), entry.syncState },
        { QStringLiteral("serverId"), entry.serverId },
        { QStringLiteral("serverName"), entry.serverName },
        { QStringLiteral("serverPrompt"), entry.serverPrompt },
        { QStringLiteral("serverImageUrl"), entry.serverImageUrl },
        { QStringLiteral("serverCreatedAt"), entry.serverCreatedAt },
        { QStringLiteral("serverUpdatedAt"), entry.serverUpdatedAt },
        { QStringLiteral("enhance"), entry.enhance },
        { QStringLiteral("published"), entry.published },
        { QStringLiteral("isFavorite"), entry.isFavorite },
        { QStringLiteral("serverFavorite"), entry.serverFavorite },
        { QStringLiteral("localChanges"), entry.localChanges },
        { QStringLiteral("currentVersion"), entry.currentVersion },
        { QStringLiteral("versions"), versions }
    };
}

bool entryFromJson(const QJsonObject &object, PresetEntry &entry, bool *repaired = nullptr)
{
    bool recovered = false;
    entry.id = object.value(QStringLiteral("id")).toString().trimmed();
    entry.name = object.value(QStringLiteral("name")).toString().trimmed().left(200);
    entry.shortPrompt = object.value(QStringLiteral("shortPrompt")).toString().left(1000);
    entry.prompt = object.value(QStringLiteral("prompt")).toString().left(5000);
    entry.imageUrl = localOrRemoteImage(object.value(QStringLiteral("imageUrl")).toString());
    entry.thumbnailUrl = localOrRemoteImage(object.value(QStringLiteral("thumbnailUrl")).toString());
    entry.generatedThumbnailUrl = localOrRemoteImage(object.value(QStringLiteral("generatedThumbnailUrl")).toString());
    entry.modelFamily = normalizedFamily(object.value(QStringLiteral("modelFamily")).toString());
    entry.mode = object.value(QStringLiteral("mode")).toString().left(64);
    entry.kind = object.value(QStringLiteral("kind")).toString().left(64);
    if (entry.kind.isEmpty())
        entry.kind = QStringLiteral("user");
    entry.folderId = object.value(QStringLiteral("folderId")).toString().trimmed().left(256);
    entry.note = object.value(QStringLiteral("note")).toString().left(1000);
    entry.visibility = normalizedVisibility(object.value(QStringLiteral("visibility")));
    entry.createdAt = object.value(QStringLiteral("createdAt")).toString().left(64);
    entry.updatedAt = object.value(QStringLiteral("updatedAt")).toString().left(64);
    entry.serverId = object.value(QStringLiteral("serverId")).toString().trimmed().left(256);
    entry.serverName = object.value(QStringLiteral("serverName")).toString().left(200);
    entry.serverPrompt = object.value(QStringLiteral("serverPrompt")).toString().left(5000);
    entry.serverImageUrl = remoteImage(object.value(QStringLiteral("serverImageUrl")).toString());
    entry.serverCreatedAt = object.value(QStringLiteral("serverCreatedAt")).toString().left(64);
    entry.serverUpdatedAt = object.value(QStringLiteral("serverUpdatedAt")).toString().left(64);
    entry.enhance = object.value(QStringLiteral("enhance")).toBool(true);
    entry.published = object.value(QStringLiteral("published")).toBool(false);
    entry.isFavorite = object.value(QStringLiteral("isFavorite")).toBool(false);
    entry.serverFavorite = object.value(QStringLiteral("serverFavorite")).toBool(false);
    entry.localChanges = object.value(QStringLiteral("localChanges")).toBool(false);
    entry.source = QStringLiteral("user");
    entry.serverPresent = false;
    if (entry.modelFamily == QStringLiteral("all"))
        return false;
    if (entry.modelFamily.isEmpty())
        entry.modelFamily = QStringLiteral("lucy");
    if (entry.mode.isEmpty())
        entry.mode = defaultMode(entry.modelFamily, entry.imageUrl);
    if (!validLocalEntry(entry))
        return false;
    if (entry.createdAt.isEmpty()) {
        entry.createdAt = entry.updatedAt.isEmpty() ? fallbackTimestamp : entry.updatedAt;
        recovered = true;
    }
    if (entry.updatedAt.isEmpty()) {
        entry.updatedAt = entry.createdAt;
        recovered = true;
    }

    const QJsonValue versionsValue = object.value(QStringLiteral("versions"));
    if (!versionsValue.isUndefined() && !versionsValue.isArray())
        recovered = true;
    QVector<PresetVersion> parsedVersions;
    QSet<int> versionNumbers;
    const QJsonArray versions = versionsValue.toArray();
    for (const QJsonValue &value : versions) {
        if (!value.isObject()) {
            recovered = true;
            continue;
        }
        const QJsonObject item = value.toObject();
        const double rawNumber = item.value(QStringLiteral("version")).toDouble(0);
        const int number = item.value(QStringLiteral("version")).toInt(0);
        if (number <= 0 || static_cast<double>(number) != rawNumber
            || versionNumbers.contains(number)) {
            recovered = true;
            continue;
        }
        PresetVersion version;
        version.version = number;
        version.createdAt = item.value(QStringLiteral("createdAt")).toString().left(64);
        const QJsonValue values = item.value(QStringLiteral("values"));
        if (!values.isObject()) {
            recovered = true;
            continue;
        }
        PresetEntry snapshot = entry;
        if (!applySnapshotValues(snapshot, values.toObject().toVariantMap())) {
            recovered = true;
            continue;
        }
        version.values = snapshotValues(snapshot);
        versionNumbers.insert(number);
        if (version.createdAt.isEmpty())
            version.createdAt = entry.updatedAt;
        parsedVersions.append(std::move(version));
    }
    std::sort(parsedVersions.begin(), parsedVersions.end(),
              [](const PresetVersion &left, const PresetVersion &right) {
                  return left.version < right.version;
              });
    if (parsedVersions.size() > maxVersions) {
        parsedVersions.remove(0, parsedVersions.size() - maxVersions);
        recovered = true;
    }
    entry.versions = std::move(parsedVersions);
    if (entry.versions.isEmpty()) {
        PresetVersion version;
        version.version = 1;
        version.createdAt = entry.updatedAt;
        version.values = snapshotValues(entry);
        entry.versions.append(version);
        entry.currentVersion = 1;
        recovered = true;
    } else {
        const int latest = entry.versions.constLast().version;
        const double rawCurrent = object.value(QStringLiteral("currentVersion")).toDouble(0);
        const int requestedCurrent = object.value(QStringLiteral("currentVersion")).toInt(0);
        entry.currentVersion = latest;
        if (requestedCurrent > 0 && static_cast<double>(requestedCurrent) == rawCurrent) {
            for (const PresetVersion &version : entry.versions) {
                if (version.version == requestedCurrent) {
                    entry.currentVersion = requestedCurrent;
                    break;
                }
            }
        }
        if (entry.currentVersion != requestedCurrent)
            recovered = true;
    }

    const QString storedSyncState = object.value(QStringLiteral("syncState")).toString();
    if (entry.serverId.isEmpty()) {
        entry.serverName.clear();
        entry.serverPrompt.clear();
        entry.serverImageUrl.clear();
        entry.serverCreatedAt.clear();
        entry.serverUpdatedAt.clear();
        entry.serverFavorite = false;
        entry.localChanges = false;
        entry.syncState = QStringLiteral("local");
    } else if (entry.localChanges) {
        entry.syncState = storedSyncState == QStringLiteral("conflict")
                              ? QStringLiteral("conflict")
                              : QStringLiteral("local_changes");
    } else {
        entry.syncState = storedSyncState == QStringLiteral("missing")
                              ? QStringLiteral("missing")
                              : QStringLiteral("cached");
    }
    if (repaired)
        *repaired = recovered;
    return true;
}

QJsonObject folderJson(const PresetFolder &folder)
{
    return {
        { QStringLiteral("id"), folder.id },
        { QStringLiteral("name"), folder.name },
        { QStringLiteral("createdAt"), folder.createdAt },
        { QStringLiteral("updatedAt"), folder.updatedAt }
    };
}

bool sameServerContent(const PresetEntry &entry, const QString &name, const QString &prompt,
                       const QString &image, bool favorite)
{
    return entry.name == name && entry.prompt == prompt && entry.imageUrl == image
           && entry.isFavorite == favorite;
}

}

PresetModel::PresetModel(QObject *parent)
    : QAbstractListModel(parent)
{
    m_settingsPersistTimer.setSingleShot(true);
    m_settingsPersistTimer.setInterval(settingsPersistDelayMs);
    m_settingsPersistTimer.setTimerType(Qt::PreciseTimer);
    connect(&m_settingsPersistTimer, &QTimer::timeout, this, [this] { flushSettings(); });
    load();
}

PresetModel::~PresetModel()
{
    m_settingsPersistTimer.stop();
    if (m_settingsDirty)
        flushSettings();
}

int PresetModel::rowCount(const QModelIndex &parent) const
{
    return parent.isValid() ? 0 : static_cast<int>(m_filtered.size());
}

int PresetModel::totalCount() const
{
    return static_cast<int>(m_entries.size());
}

int PresetModel::builtInCount() const
{
    int count = 0;
    for (const PresetEntry &entry : m_entries)
        count += entry.source == QStringLiteral("builtin") ? 1 : 0;
    return count;
}

int PresetModel::userCount() const
{
    return totalCount() - builtInCount();
}

int PresetModel::entryIndex(const QString &id) const
{
    for (int index = 0; index < m_entries.size(); ++index) {
        if (m_entries.at(index).id == id)
            return index;
    }
    return -1;
}

int PresetModel::serverEntryIndex(const QString &serverId) const
{
    if (serverId.isEmpty())
        return -1;
    for (int index = 0; index < m_entries.size(); ++index) {
        if (m_entries.at(index).serverId == serverId)
            return index;
    }
    return -1;
}

QVariantMap PresetModel::selectedPreset() const
{
    return presetById(m_selectedPresetId);
}

QStringList PresetModel::availableModels() const
{
    return { QStringLiteral("lucy"), QStringLiteral("lucy-restyle"), QStringLiteral("lucy-vton") };
}

QVariantList PresetModel::folders() const
{
    QVariantList result;
    result.reserve(m_folders.size());
    for (const PresetFolder &folder : m_folders) {
        result.append(QVariantMap {
            { QStringLiteral("id"), folder.id },
            { QStringLiteral("name"), folder.name },
            { QStringLiteral("createdAt"), folder.createdAt },
            { QStringLiteral("updatedAt"), folder.updatedAt }
        });
    }
    return result;
}

QString PresetModel::storagePath() const
{
    QString base = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    if (base.isEmpty())
        base = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
               + QStringLiteral("/OmegaMorph");
    return base.isEmpty() ? QString() : base + QStringLiteral("/presets/library.json");
}

void PresetModel::setError(const QString &error)
{
    if (m_lastError == error)
        return;
    m_lastError = error;
    emit lastErrorChanged();
}

bool PresetModel::saveSettings()
{
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    // Keys must stay in the application scope (matching Settings); without this,
    // QSettings may fall back to organization-level storage shared with other
    // OmegaMorph builds.
    settings.setFallbacksEnabled(false);
    settings.beginGroup(QStringLiteral("presetLibrary"));
    settings.setValue(QStringLiteral("schemaVersion"), storageSchemaVersion());
    settings.setValue(QStringLiteral("activeTab"), m_activeTab);
    settings.setValue(QStringLiteral("modelFilter"), m_modelFilter);
    settings.setValue(QStringLiteral("folderFilter"), m_folderFilter);
    settings.setValue(QStringLiteral("selectedPresetId"), m_selectedPresetId);
    settings.endGroup();
    settings.sync();
    if (settings.status() == QSettings::NoError) {
        m_settingsDirty = false;
        return true;
    }
    m_settingsDirty = true;
    setError(QStringLiteral("UNABLE TO SAVE PRESET SETTINGS"));
    return false;
}

void PresetModel::scheduleSettingsPersist()
{
    m_settingsDirty = true;
    // Do not restart an active timer: a burst gets one bounded trailing flush.
    if (!m_settingsPersistTimer.isActive())
        m_settingsPersistTimer.start();
}

bool PresetModel::flushSettings()
{
    m_settingsPersistTimer.stop();
    return !m_settingsDirty || saveSettings();
}

PresetModel::PersistedState PresetModel::persistedState() const
{
    return { m_entries, m_folders, m_selectedPresetId, m_folderFilter,
             m_libraryDirty, m_settingsDirty };
}

bool PresetModel::persistOrRestore(const PersistedState &previous)
{
    m_libraryDirty = true;
    m_settingsDirty = true;
    if (persist())
        return true;
    const QString error = m_lastError;
    m_entries = previous.entries;
    m_folders = previous.folders;
    m_selectedPresetId = previous.selectedPresetId;
    m_folderFilter = previous.folderFilter;
    m_libraryDirty = previous.libraryDirty;
    m_settingsDirty = previous.settingsDirty;
    saveSettings();
    setError(error);
    return false;
}

bool PresetModel::folderExists(const QString &id) const
{
    for (const PresetFolder &folder : m_folders) {
        if (folder.id == id)
            return true;
    }
    return false;
}


bool PresetModel::load()
{
    if ((m_settingsDirty || m_settingsPersistTimer.isActive()) && !flushSettings())
        return false;
    m_settingsPersistTimer.stop();

    QVector<PresetEntry> users;
    QVector<PresetFolder> loadedFolders;
    QString error;
    bool recovered = false;
    bool fatal = false;
    bool storeCurrent = false;
    const QString path = storagePath();
    QFile file(path);
    if (!path.isEmpty() && file.exists()) {
        const QFileInfo info(path);
        if (!info.isFile()) {
            error = QStringLiteral("PRESET STORAGE IS NOT A READABLE FILE");
            fatal = true;
        } else if (file.size() > maxStoreBytes) {
            error = QStringLiteral("PRESET STORAGE IS TOO LARGE");
            fatal = true;
        } else if (!file.open(QIODevice::ReadOnly)) {
            error = QStringLiteral("UNABLE TO READ PRESET STORAGE");
            fatal = true;
        } else {
            QJsonParseError parseError{};
            const QJsonDocument document = QJsonDocument::fromJson(file.readAll(), &parseError);
            if (parseError.error != QJsonParseError::NoError || !document.isObject()) {
                error = QStringLiteral("PRESET STORAGE IS MALFORMED");
                fatal = true;
            } else {
                const QJsonObject root = document.object();
                const QJsonValue schemaVersion = root.value(QStringLiteral("schemaVersion"));
                if (root.value(QStringLiteral("schema")).toString()
                        != QStringLiteral("omegamorph.preset-library")
                    || !schemaVersion.isDouble()
                    || schemaVersion.toInt() != storageSchemaVersion()
                    || schemaVersion.toDouble() != storageSchemaVersion()
                    || !root.value(QStringLiteral("presets")).isArray()
                    || !root.value(QStringLiteral("folders")).isArray()) {
                    error = QStringLiteral("PRESET STORAGE HAS AN UNSUPPORTED FORMAT");
                    fatal = true;
                } else {
                    QSet<QString> folderIds;
                    const QJsonArray folderArray = root.value(QStringLiteral("folders")).toArray();
                    if (folderArray.size() > maxFolders)
                        recovered = true;
                    for (const QJsonValue &value : folderArray) {
                        if (loadedFolders.size() >= maxFolders)
                            break;
                        if (!value.isObject()) {
                            recovered = true;
                            continue;
                        }
                        const QJsonObject object = value.toObject();
                        PresetFolder folder;
                        folder.id = object.value(QStringLiteral("id")).toString().trimmed();
                        folder.name = object.value(QStringLiteral("name")).toString().trimmed().left(100);
                        folder.createdAt = object.value(QStringLiteral("createdAt")).toString().left(64);
                        folder.updatedAt = object.value(QStringLiteral("updatedAt")).toString().left(64);
                        if (folder.id.isEmpty() || folder.id.size() > 256 || folder.name.isEmpty()
                            || folderIds.contains(folder.id)) {
                            recovered = true;
                            continue;
                        }
                        if (folder.createdAt.isEmpty())
                            folder.createdAt = folder.updatedAt.isEmpty() ? fallbackTimestamp
                                                                         : folder.updatedAt;
                        if (folder.updatedAt.isEmpty())
                            folder.updatedAt = folder.createdAt;
                        folderIds.insert(folder.id);
                        loadedFolders.append(std::move(folder));
                    }

                    QSet<QString> ids;
                    QSet<QString> serverIds;
                    const QVector<PresetEntry> builtins = builtInPresets();
                    for (const PresetEntry &entry : builtins)
                        ids.insert(entry.id);
                    const QJsonArray presets = root.value(QStringLiteral("presets")).toArray();
                    if (presets.size() > maxUserPresets)
                        recovered = true;
                    for (const QJsonValue &value : presets) {
                        if (users.size() >= maxUserPresets)
                            break;
                        PresetEntry entry;
                        bool entryRepaired = false;
                        if (!value.isObject()
                            || !entryFromJson(value.toObject(), entry, &entryRepaired)
                            || ids.contains(entry.id)
                            || (!entry.serverId.isEmpty() && serverIds.contains(entry.serverId))) {
                            recovered = true;
                            continue;
                        }
                        recovered = recovered || entryRepaired;
                        ids.insert(entry.id);
                        if (!entry.serverId.isEmpty())
                            serverIds.insert(entry.serverId);
                        if (!entry.folderId.isEmpty() && !folderIds.contains(entry.folderId)) {
                            entry.folderId.clear();
                            recovered = true;
                        }
                        users.append(std::move(entry));
                    }
                    storeCurrent = !recovered;
                    if (recovered)
                        error = QStringLiteral("PRESET STORAGE WAS RECOVERED; INVALID OR DUPLICATE RECORDS WERE SKIPPED");
                }
            }
        }
    }

    if (fatal && m_loaded) {
        users.clear();
        for (const PresetEntry &entry : m_entries) {
            if (entry.source != QStringLiteral("builtin"))
                users.append(entry);
        }
        loadedFolders = m_folders;
    }

    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.setFallbacksEnabled(false);
    settings.beginGroup(QStringLiteral("presetLibrary"));
    bool settingsNeedPersist = settings.value(QStringLiteral("schemaVersion")).toInt()
                               != storageSchemaVersion();
    const QString storedTab = settings.value(QStringLiteral("activeTab"), QStringLiteral("all")).toString();
    const QString storedModel = settings.value(QStringLiteral("modelFilter"), QStringLiteral("all")).toString();
    m_activeTab = normalizedTab(storedTab);
    m_modelFilter = normalizedFamily(storedModel);
    m_folderFilter = settings.value(QStringLiteral("folderFilter"), QStringLiteral("all")).toString();
    m_selectedPresetId = settings.value(QStringLiteral("selectedPresetId")).toString();
    settingsNeedPersist = settingsNeedPersist || storedTab != m_activeTab
                          || storedModel != m_modelFilter;
    settings.endGroup();

    QVector<PresetEntry> next = builtInPresets();
    for (PresetEntry &entry : users)
        next.append(std::move(entry));
    m_entries = std::move(next);
    m_folders = std::move(loadedFolders);
    if (entryIndex(m_selectedPresetId) < 0) {
        settingsNeedPersist = settingsNeedPersist || !m_selectedPresetId.isEmpty();
        m_selectedPresetId.clear();
    }
    if (m_folderFilter != QStringLiteral("all") && m_folderFilter != QStringLiteral("none")
        && m_folderFilter != QStringLiteral("ungrouped") && !folderExists(m_folderFilter)) {
        m_folderFilter = QStringLiteral("all");
        settingsNeedPersist = true;
    }
    rebuildFiltered();

    const bool firstLoad = !m_loaded;
    m_loaded = true;
    m_libraryDirty = !storeCurrent;
    m_settingsDirty = settingsNeedPersist;
    emit libraryChanged();
    emit foldersChanged();
    emit activeTabChanged();
    emit modelFilterChanged();
    emit folderFilterChanged();
    emit selectedPresetChanged();
    emit filterChanged();
    emit storagePathChanged();
    if (firstLoad)
        emit loadedChanged();
    setError(error);
    return error.isEmpty();
}

bool PresetModel::persist()
{
    // Explicit and transactional callers retain a synchronous durability barrier.
    m_settingsPersistTimer.stop();
    const bool writeLibrary = m_libraryDirty;
    if (!writeLibrary && !m_settingsDirty) {
        setError({});
        return true;
    }

    QString error;
    if (!saveSettings())
        error = m_lastError;
    const QString path = storagePath();
    if (!error.isEmpty()) {
        // Settings and library changes are reported as one failed operation.
    } else if (!writeLibrary) {
        // A settings-only flush must not serialize or replace the library.
    } else if (path.isEmpty()) {
        error = QStringLiteral("PRESET STORAGE IS UNAVAILABLE");
    } else {
        QJsonArray presets;
        QString updatedAt = fallbackTimestamp;
        for (const PresetEntry &entry : m_entries) {
            if (entry.source == QStringLiteral("builtin"))
                continue;
            presets.append(entryJson(entry));
            if (entry.createdAt > updatedAt)
                updatedAt = entry.createdAt;
            if (entry.updatedAt > updatedAt)
                updatedAt = entry.updatedAt;
        }
        QJsonArray folderArray;
        for (const PresetFolder &folder : m_folders) {
            folderArray.append(folderJson(folder));
            if (folder.createdAt > updatedAt)
                updatedAt = folder.createdAt;
            if (folder.updatedAt > updatedAt)
                updatedAt = folder.updatedAt;
        }
        const QJsonObject root {
            { QStringLiteral("schema"), QStringLiteral("omegamorph.preset-library") },
            { QStringLiteral("schemaVersion"), storageSchemaVersion() },
            { QStringLiteral("updatedAt"), updatedAt },
            { QStringLiteral("folders"), folderArray },
            { QStringLiteral("presets"), presets }
        };
        const QByteArray bytes = QJsonDocument(root).toJson(QJsonDocument::Compact);
        if (bytes.size() > maxStoreBytes) {
            error = QStringLiteral("PRESET STORAGE EXCEEDS THE SIZE LIMIT");
        } else {
            QFile existing(path);
            bool unchanged = false;
            if (existing.exists() && existing.size() == bytes.size()
                && existing.open(QIODevice::ReadOnly)) {
                unchanged = existing.readAll() == bytes;
                existing.close();
            }
            if (!unchanged) {
                const QString directory = QFileInfo(path).absolutePath();
                if (!QDir().mkpath(directory)) {
                    error = QStringLiteral("UNABLE TO CREATE PRESET STORAGE DIRECTORY");
                } else {
                    QSaveFile file(path);
                    file.setDirectWriteFallback(false);
                    if (!file.open(QIODevice::WriteOnly)) {
                        error = QStringLiteral("UNABLE TO WRITE PRESET STORAGE");
                    } else if (file.write(bytes) != bytes.size()) {
                        file.cancelWriting();
                        error = QStringLiteral("UNABLE TO WRITE COMPLETE PRESET STORAGE");
                    } else if (!file.commit()) {
                        file.cancelWriting();
                        error = QStringLiteral("UNABLE TO COMMIT PRESET STORAGE");
                    }
                }
            }
        }
    }
    if (error.isEmpty() && writeLibrary)
        m_libraryDirty = false;
    setError(error);
    return error.isEmpty();
}

QVariantMap PresetModel::serverCharacterMap(const PresetEntry &entry) const
{
    const bool linked = !entry.serverId.isEmpty();
    QVariantMap map {
        { QStringLiteral("name"), linked ? entry.serverName : entry.name },
        { QStringLiteral("prompt"), linked ? entry.serverPrompt : entry.prompt },
        { QStringLiteral("is_favorite"), linked ? entry.serverFavorite : entry.isFavorite },
        { QStringLiteral("created_at"), entry.serverCreatedAt },
        { QStringLiteral("updated_at"), entry.serverUpdatedAt }
    };
    if (linked)
        map.insert(QStringLiteral("id"), entry.serverId);
    const QString image = linked ? entry.serverImageUrl : remoteImage(entry.imageUrl);
    if (!image.isEmpty())
        map.insert(QStringLiteral("image_url"), image);
    else
        map.insert(QStringLiteral("image_url"), QVariant());
    return map;
}

QVariantMap PresetModel::entryMap(const PresetEntry &entry) const
{
    const bool builtIn = entry.source == QStringLiteral("builtin");
    QString displayImage = entry.generatedThumbnailUrl;
    if (displayImage.isEmpty())
        displayImage = entry.thumbnailUrl;
    if (displayImage.isEmpty())
        displayImage = entry.imageUrl;
    const QVariantMap server = serverCharacterMap(entry);
    return {
        { QStringLiteral("id"), entry.id },
        { QStringLiteral("presetId"), entry.id },
        { QStringLiteral("name"), entry.name },
        { QStringLiteral("shortPrompt"), entry.shortPrompt },
        { QStringLiteral("description"), entry.shortPrompt },
        { QStringLiteral("prompt"), entry.prompt },
        { QStringLiteral("imageUrl"), entry.imageUrl },
        { QStringLiteral("image"), entry.imageUrl },
        { QStringLiteral("referenceImage"), entry.imageUrl },
        { QStringLiteral("thumbnailUrl"), entry.thumbnailUrl },
        { QStringLiteral("thumbnail"), entry.thumbnailUrl },
        { QStringLiteral("generatedThumbnailUrl"), entry.generatedThumbnailUrl },
        { QStringLiteral("displayImage"), displayImage },
        { QStringLiteral("modelFamily"), entry.modelFamily },
        { QStringLiteral("model"), entry.modelFamily },
        { QStringLiteral("family"), entry.modelFamily },
        { QStringLiteral("mode"), entry.mode },
        { QStringLiteral("kind"), entry.kind },
        { QStringLiteral("source"), entry.source },
        { QStringLiteral("isBuiltIn"), builtIn },
        { QStringLiteral("builtin"), builtIn },
        { QStringLiteral("isUser"), !builtIn },
        { QStringLiteral("requiresReference"), !entry.imageUrl.isEmpty() },
        { QStringLiteral("folderId"), entry.folderId },
        { QStringLiteral("note"), entry.note },
        { QStringLiteral("visibility"), entry.visibility },
        { QStringLiteral("enhance"), entry.enhance },
        { QStringLiteral("published"), entry.published },
        { QStringLiteral("isFavorite"), entry.isFavorite },
        { QStringLiteral("is_favorite"), entry.isFavorite },
        { QStringLiteral("currentVersion"), entry.currentVersion },
        { QStringLiteral("versionCount"), static_cast<int>(entry.versions.size()) },
        { QStringLiteral("versions"), versionList(entry) },
        { QStringLiteral("createdAt"), entry.createdAt },
        { QStringLiteral("updatedAt"), entry.updatedAt },
        { QStringLiteral("created_at"), builtIn ? QString() : entry.serverId.isEmpty()
                                                               ? entry.createdAt
                                                               : entry.serverCreatedAt },
        { QStringLiteral("updated_at"), builtIn ? QString() : entry.serverId.isEmpty()
                                                               ? entry.updatedAt
                                                               : entry.serverUpdatedAt },
        { QStringLiteral("serverId"), entry.serverId },
        { QStringLiteral("serverImageUrl"), entry.serverImageUrl },
        { QStringLiteral("image_url"), entry.serverId.isEmpty() ? remoteImage(entry.imageUrl)
                                                                  : entry.serverImageUrl },
        { QStringLiteral("serverCreatedAt"), entry.serverCreatedAt },
        { QStringLiteral("serverUpdatedAt"), entry.serverUpdatedAt },
        { QStringLiteral("serverPresent"), entry.serverPresent },
        { QStringLiteral("syncState"), entry.syncState },
        { QStringLiteral("localChanges"), entry.localChanges },
        { QStringLiteral("isSelected"), entry.id == m_selectedPresetId },
        { QStringLiteral("server"), server },
        { QStringLiteral("serverCharacter"), server }
    };
}

QVariant PresetModel::data(const QModelIndex &index, int role) const
{
    if (!index.isValid() || index.row() < 0 || index.row() >= m_filtered.size())
        return {};
    const PresetEntry &entry = m_entries.at(m_filtered.at(index.row()));
    switch (role) {
    case Qt::DisplayRole:
    case NameRole: return entry.name;
    case IdRole: return entry.id;
    case ShortPromptRole:
    case DescriptionRole: return entry.shortPrompt;
    case PromptRole: return entry.prompt;
    case ImageUrlRole:
    case ReferenceImageRole: return entry.imageUrl;
    case ThumbnailUrlRole:
    case ThumbnailRole: return entry.thumbnailUrl;
    case GeneratedThumbnailUrlRole: return entry.generatedThumbnailUrl;
    case DisplayImageRole:
        if (!entry.generatedThumbnailUrl.isEmpty())
            return entry.generatedThumbnailUrl;
        return entry.thumbnailUrl.isEmpty() ? entry.imageUrl : entry.thumbnailUrl;
    case ModelFamilyRole:
    case ModelRole: return entry.modelFamily;
    case ModeRole: return entry.mode;
    case KindRole: return entry.kind;
    case SourceRole: return entry.source;
    case IsBuiltInRole: return entry.source == QStringLiteral("builtin");
    case IsUserRole: return entry.source != QStringLiteral("builtin");
    case RequiresReferenceRole: return !entry.imageUrl.isEmpty();
    case FolderIdRole: return entry.folderId;
    case NoteRole: return entry.note;
    case VisibilityRole: return entry.visibility;
    case EnhanceRole: return entry.enhance;
    case PublishedRole: return entry.published;
    case IsFavoriteRole: return entry.isFavorite;
    case CurrentVersionRole: return entry.currentVersion;
    case VersionCountRole: return static_cast<int>(entry.versions.size());
    case VersionsRole: return versionList(entry);
    case CreatedAtRole: return entry.createdAt;
    case UpdatedAtRole: return entry.updatedAt;
    case ServerIdRole: return entry.serverId;
    case ServerImageUrlRole: return entry.serverImageUrl;
    case ServerCreatedAtRole: return entry.serverCreatedAt;
    case ServerUpdatedAtRole: return entry.serverUpdatedAt;
    case ServerPresentRole: return entry.serverPresent;
    case SyncStateRole: return entry.syncState;
    case LocalChangesRole: return entry.localChanges;
    case IsSelectedRole: return entry.id == m_selectedPresetId;
    default: return {};
    }
}

QHash<int, QByteArray> PresetModel::roleNames() const
{
    return {
        { IdRole, "presetId" },
        { NameRole, "name" },
        { ShortPromptRole, "shortPrompt" },
        { DescriptionRole, "description" },
        { PromptRole, "prompt" },
        { ImageUrlRole, "imageUrl" },
        { ReferenceImageRole, "referenceImage" },
        { ThumbnailUrlRole, "thumbnailUrl" },
        { ThumbnailRole, "thumbnail" },
        { GeneratedThumbnailUrlRole, "generatedThumbnailUrl" },
        { DisplayImageRole, "displayImage" },
        { ModelFamilyRole, "modelFamily" },
        { ModelRole, "model" },
        { ModeRole, "mode" },
        { KindRole, "kind" },
        { SourceRole, "source" },
        { IsBuiltInRole, "isBuiltIn" },
        { IsUserRole, "isUser" },
        { RequiresReferenceRole, "requiresReference" },
        { FolderIdRole, "folderId" },
        { NoteRole, "note" },
        { VisibilityRole, "visibility" },
        { EnhanceRole, "enhance" },
        { PublishedRole, "published" },
        { IsFavoriteRole, "isFavorite" },
        { CurrentVersionRole, "currentVersion" },
        { VersionCountRole, "versionCount" },
        { VersionsRole, "versions" },
        { CreatedAtRole, "createdAt" },
        { UpdatedAtRole, "updatedAt" },
        { ServerIdRole, "serverId" },
        { ServerImageUrlRole, "serverImageUrl" },
        { ServerCreatedAtRole, "serverCreatedAt" },
        { ServerUpdatedAtRole, "serverUpdatedAt" },
        { ServerPresentRole, "serverPresent" },
        { SyncStateRole, "syncState" },
        { LocalChangesRole, "localChanges" },
        { IsSelectedRole, "isSelected" }
    };
}

bool PresetModel::entryMatchesFilters(const PresetEntry &entry, const QString &query) const
{
    const bool builtIn = entry.source == QStringLiteral("builtin");
    if (m_activeTab == QStringLiteral("builtin") && !builtIn)
        return false;
    if (m_activeTab == QStringLiteral("mine") && builtIn)
        return false;
    if (m_modelFilter != QStringLiteral("all") && entry.modelFamily != m_modelFilter)
        return false;
    if (m_folderFilter == QStringLiteral("none") || m_folderFilter == QStringLiteral("ungrouped")) {
        if (!entry.folderId.isEmpty())
            return false;
    } else if (m_folderFilter != QStringLiteral("all") && !m_folderFilter.isEmpty()
               && entry.folderId != m_folderFilter) {
        return false;
    }
    return query.isEmpty() || entry.name.contains(query, Qt::CaseInsensitive)
           || entry.shortPrompt.contains(query, Qt::CaseInsensitive)
           || entry.prompt.contains(query, Qt::CaseInsensitive)
           || entry.note.contains(query, Qt::CaseInsensitive);
}

void PresetModel::rebuildFiltered()
{
    // Compute the new set first, and only reset when it actually differs.
    // A full reset tears down and recreates every QML delegate, so doing it on
    // a keystroke that does not change the result set is pure waste: it avoids
    // the rebuild entirely on no-op edits (e.g. deleting back to the same text,
    // or a filter toggle that selects the same members).
    const QString query = m_searchText.trimmed();
    QList<int> next;
    next.reserve(m_entries.size());
    for (int index = 0; index < m_entries.size(); ++index) {
        if (entryMatchesFilters(m_entries.at(index), query))
            next.append(index);
    }
    if (next == m_filtered)
        return;
    beginResetModel();
    m_filtered = std::move(next);
    endResetModel();
    emit countChanged();
}

void PresetModel::applySearchFilter()
{
    QVector<int> next;
    next.reserve(m_entries.size());
    const QString query = m_searchText.trimmed();
    for (int index = 0; index < m_entries.size(); ++index) {
        if (entryMatchesFilters(m_entries.at(index), query))
            next.append(index);
    }

    const int previousCount = rowCount();
    const QSet<int> retained(next.cbegin(), next.cend());
    for (int row = static_cast<int>(m_filtered.size()) - 1; row >= 0; --row) {
        if (retained.contains(m_filtered.at(row)))
            continue;
        beginRemoveRows(QModelIndex(), row, row);
        m_filtered.removeAt(row);
        endRemoveRows();
    }
    for (int row = 0; row < next.size(); ++row) {
        if (row < m_filtered.size() && m_filtered.at(row) == next.at(row))
            continue;
        beginInsertRows(QModelIndex(), row, row);
        m_filtered.insert(row, next.at(row));
        endInsertRows();
    }
    if (rowCount() != previousCount)
        emit countChanged();
}

void PresetModel::refresh()
{
    rebuildFiltered();
    emit libraryChanged();
}

void PresetModel::setActiveTab(const QString &tab)
{
    const QString normalized = normalizedTab(tab);
    if (m_activeTab == normalized)
        return;
    m_activeTab = normalized;
    rebuildFiltered();
    scheduleSettingsPersist();
    emit activeTabChanged();
    emit filterChanged();
}

void PresetModel::setSearchText(const QString &text)
{
    const QString next = text.left(500);
    if (m_searchText == next)
        return;
    m_searchText = next;
    applySearchFilter();
    emit searchTextChanged();
    emit filterChanged();
}

void PresetModel::setModelFilter(const QString &model)
{
    const QString normalized = normalizedFamily(model);
    if (m_modelFilter == normalized)
        return;
    m_modelFilter = normalized;
    rebuildFiltered();
    scheduleSettingsPersist();
    emit modelFilterChanged();
    emit filterChanged();
}

void PresetModel::setFolderFilter(const QString &folderId)
{
    QString normalized = folderId.trimmed();
    if (normalized.isEmpty())
        normalized = QStringLiteral("all");
    if (m_folderFilter == normalized)
        return;
    m_folderFilter = normalized;
    rebuildFiltered();
    scheduleSettingsPersist();
    emit folderFilterChanged();
    emit filterChanged();
}

QVariantMap PresetModel::get(int index) const
{
    if (index < 0 || index >= m_filtered.size())
        return {};
    return entryMap(m_entries.at(m_filtered.at(index)));
}

QVariantMap PresetModel::presetById(const QString &id) const
{
    const int index = entryIndex(id);
    return index < 0 ? QVariantMap() : entryMap(m_entries.at(index));
}

int PresetModel::indexOfId(const QString &id) const
{
    for (int row = 0; row < m_filtered.size(); ++row) {
        if (m_entries.at(m_filtered.at(row)).id == id)
            return row;
    }
    return -1;
}

bool PresetModel::containsPreset(const QString &id) const
{
    return entryIndex(id) >= 0;
}

bool PresetModel::selectPreset(const QString &id)
{
    if (id.isEmpty()) {
        clearSelection();
        return true;
    }
    if (entryIndex(id) < 0)
        return false;
    setSelectedPresetId(id);
    return true;
}

void PresetModel::setSelectedPresetId(const QString &id)
{
    if (m_selectedPresetId == id || (!id.isEmpty() && entryIndex(id) < 0))
        return;
    m_selectedPresetId = id;
    if (!m_filtered.isEmpty())
        emit dataChanged(this->index(0), this->index(static_cast<int>(m_filtered.size()) - 1),
                         { IsSelectedRole });
    scheduleSettingsPersist();
    emit selectedPresetChanged();
}

bool PresetModel::select(int index)
{
    if (index < 0 || index >= m_filtered.size())
        return false;
    return selectPreset(m_entries.at(m_filtered.at(index)).id);
}

void PresetModel::clearSelection()
{
    setSelectedPresetId(QString());
}

QString PresetModel::addCustom(const QString &name, const QString &prompt, const QString &mode)
{
    QVariantMap fields {
        { QStringLiteral("name"), name.trimmed().isEmpty()
                                      ? QStringLiteral("CUSTOM %1").arg(userCount() + 1)
                                      : name.trimmed() },
        { QStringLiteral("prompt"), prompt },
        { QStringLiteral("mode"), mode },
        { QStringLiteral("modelFamily"), mode == QStringLiteral("restyle")
                                             ? QStringLiteral("lucy-restyle")
                                             : mode == QStringLiteral("garment")
                                                   ? QStringLiteral("lucy-vton")
                                                   : QStringLiteral("lucy") }
    };
    return createPreset(fields);
}

QString PresetModel::createPreset(const QVariantMap &fields)
{
    if (userCount() >= maxUserPresets) {
        setError(QStringLiteral("PRESET LIBRARY IS FULL"));
        return {};
    }
    PresetEntry entry;
    do {
        entry.id = QStringLiteral("user-") + QUuid::createUuid().toString(QUuid::WithoutBraces);
    } while (entryIndex(entry.id) >= 0);
    entry.name = fields.value(QStringLiteral("name")).toString().trimmed().left(200);
    entry.prompt = fields.value(QStringLiteral("prompt")).toString().trimmed().left(5000);
    entry.shortPrompt = aliasedValue(fields, { "shortPrompt", "description" }).toString().left(1000);
    entry.imageUrl = localOrRemoteImage(aliasedValue(fields, { "imageUrl", "image", "referenceImage", "image_url" }).toString());
    entry.thumbnailUrl = localOrRemoteImage(fields.value(QStringLiteral("thumbnailUrl")).toString());
    entry.generatedThumbnailUrl = localOrRemoteImage(fields.value(QStringLiteral("generatedThumbnailUrl")).toString());
    entry.modelFamily = normalizedFamily(fields.value(QStringLiteral("modelFamily"), QStringLiteral("lucy")).toString());
    if (entry.modelFamily == QStringLiteral("all"))
        entry.modelFamily = QStringLiteral("lucy");
    entry.mode = fields.value(QStringLiteral("mode")).toString().left(64);
    if (entry.mode.isEmpty())
        entry.mode = defaultMode(entry.modelFamily, entry.imageUrl);
    entry.kind = fields.value(QStringLiteral("kind"), QStringLiteral("user")).toString().left(64);
    entry.source = QStringLiteral("user");
    entry.folderId = fields.value(QStringLiteral("folderId")).toString().trimmed().left(256);
    entry.note = fields.value(QStringLiteral("note")).toString().left(1000);
    entry.visibility = normalizedVisibility(fields.value(QStringLiteral("visibility")));
    entry.enhance = fields.value(QStringLiteral("enhance"), true).toBool();
    entry.published = fields.value(QStringLiteral("published"), false).toBool();
    entry.isFavorite = aliasedValue(fields, { "isFavorite", "is_favorite" }).toBool();
    entry.createdAt = timestamp();
    entry.updatedAt = entry.createdAt;
    entry.syncState = QStringLiteral("local");
    if (entry.name.isEmpty() || (entry.prompt.isEmpty() && entry.imageUrl.isEmpty())) {
        setError(QStringLiteral("A PRESET NEEDS A NAME AND A PROMPT OR IMAGE"));
        return {};
    }
    if (!entry.folderId.isEmpty() && !folderExists(entry.folderId)) {
        setError(QStringLiteral("PRESET FOLDER DOES NOT EXIST"));
        return {};
    }
    entry.currentVersion = 1;
    PresetVersion version;
    version.version = 1;
    version.createdAt = entry.createdAt;
    version.values = snapshotValues(entry);
    entry.versions.append(version);
    const QString id = entry.id;
    const PersistedState previous = persistedState();
    m_entries.append(std::move(entry));
    if (!persistOrRestore(previous))
        return {};
    refresh();
    if (fields.value(QStringLiteral("select"), false).toBool())
        selectPreset(id);
    emit presetAdded(id);
    return id;
}

bool PresetModel::appendVersion(PresetEntry &entry)
{
    int next = 0;
    for (const PresetVersion &version : entry.versions)
        next = std::max(next, version.version);
    if (next == std::numeric_limits<int>::max())
        return false;
    ++next;
    PresetVersion version;
    version.version = next;
    version.createdAt = timestamp();
    version.values = snapshotValues(entry);
    entry.versions.append(version);
    if (entry.versions.size() > maxVersions)
        entry.versions.removeFirst();
    entry.currentVersion = next;
    return true;
}

bool PresetModel::applyVersion(PresetEntry &entry, const PresetVersion &version)
{
    return applySnapshotValues(entry, version.values);
}

void PresetModel::updateSyncState(PresetEntry &entry, bool conflict) const
{
    if (entry.serverId.isEmpty()) {
        entry.localChanges = false;
        entry.syncState = QStringLiteral("local");
    } else if (entry.localChanges) {
        entry.syncState = conflict ? QStringLiteral("conflict")
                                   : QStringLiteral("local_changes");
    } else if (!entry.serverPresent) {
        if (entry.syncState != QStringLiteral("missing"))
            entry.syncState = QStringLiteral("cached");
    } else {
        entry.syncState = QStringLiteral("synced");
    }
}

bool PresetModel::updatePreset(const QString &id, const QVariantMap &changes)
{
    const int index = entryIndex(id);
    if (index < 0) {
        setError(QStringLiteral("PRESET DOES NOT EXIST"));
        return false;
    }
    if (m_entries.at(index).source == QStringLiteral("builtin")) {
        setError(QStringLiteral("BUILT-IN PRESETS ARE READ-ONLY; SAVE A COPY INSTEAD"));
        return false;
    }
    const PersistedState previous = persistedState();
    PresetEntry &entry = m_entries[index];
    const PresetEntry before = entry;
    QVariant value = aliasedValue(changes, { "name" });
    if (value.isValid())
        entry.name = value.toString().trimmed().left(200);
    value = aliasedValue(changes, { "prompt" });
    if (value.isValid())
        entry.prompt = value.toString().trimmed().left(5000);
    value = aliasedValue(changes, { "shortPrompt", "description" });
    if (value.isValid())
        entry.shortPrompt = value.toString().left(1000);
    value = aliasedValue(changes, { "imageUrl", "image", "referenceImage", "image_url" });
    if (value.isValid())
        entry.imageUrl = localOrRemoteImage(value.toString());
    value = aliasedValue(changes, { "thumbnailUrl", "thumbnail" });
    if (value.isValid())
        entry.thumbnailUrl = localOrRemoteImage(value.toString());
    value = aliasedValue(changes, { "generatedThumbnailUrl" });
    if (value.isValid())
        entry.generatedThumbnailUrl = localOrRemoteImage(value.toString());
    value = aliasedValue(changes, { "modelFamily", "model", "family" });
    if (value.isValid())
        entry.modelFamily = normalizedFamily(value.toString());
    value = aliasedValue(changes, { "mode" });
    if (value.isValid())
        entry.mode = value.toString().left(64);
    value = aliasedValue(changes, { "kind" });
    if (value.isValid())
        entry.kind = value.toString().left(64);
    value = aliasedValue(changes, { "note" });
    if (value.isValid())
        entry.note = value.toString().left(1000);
    value = aliasedValue(changes, { "visibility" });
    if (value.isValid())
        entry.visibility = normalizedVisibility(value);
    value = aliasedValue(changes, { "enhance" });
    if (value.isValid())
        entry.enhance = value.toBool();
    value = aliasedValue(changes, { "published" });
    if (value.isValid())
        entry.published = value.toBool();
    value = aliasedValue(changes, { "isFavorite", "is_favorite" });
    if (value.isValid())
        entry.isFavorite = value.toBool();
    value = aliasedValue(changes, { "folderId", "folder" });
    if (value.isValid())
        entry.folderId = value.toString().trimmed().left(256);

    if (!validLocalEntry(entry)) {
        entry = before;
        setError(QStringLiteral("PRESET CHANGES ARE INVALID"));
        return false;
    }
    if (!entry.folderId.isEmpty() && !folderExists(entry.folderId)) {
        entry = before;
        setError(QStringLiteral("PRESET FOLDER DOES NOT EXIST"));
        return false;
    }
    const bool contentChanged = snapshotValues(before) != snapshotValues(entry);
    const bool serverChanged = before.name != entry.name || before.prompt != entry.prompt
                               || before.imageUrl != entry.imageUrl
                               || before.isFavorite != entry.isFavorite;
    const bool changed = contentChanged || serverChanged || before.folderId != entry.folderId;
    if (!changed) {
        setError({});
        return true;
    }
    entry.updatedAt = timestamp();
    if (contentChanged && !appendVersion(entry)) {
        entry = before;
        setError(QStringLiteral("PRESET VERSION NUMBER IS EXHAUSTED"));
        return false;
    }
    if (!entry.serverId.isEmpty() && serverChanged) {
        entry.localChanges = !sameServerContent(entry, entry.serverName, entry.serverPrompt,
                                                entry.serverImageUrl, entry.serverFavorite);
        updateSyncState(entry, before.syncState == QStringLiteral("conflict"));
    }
    if (!persistOrRestore(previous))
        return false;
    refresh();
    emit presetUpdated(id);
    return true;
}

bool PresetModel::renamePreset(const QString &id, const QString &name)
{
    return updatePreset(id, { { QStringLiteral("name"), name } });
}

bool PresetModel::removePreset(const QString &id)
{
    const int index = entryIndex(id);
    if (index < 0) {
        setError(QStringLiteral("PRESET DOES NOT EXIST"));
        return false;
    }
    if (m_entries.at(index).source == QStringLiteral("builtin")) {
        setError(QStringLiteral("BUILT-IN PRESETS CANNOT BE REMOVED"));
        return false;
    }
    const PersistedState previous = persistedState();
    const bool selected = m_selectedPresetId == id;
    m_entries.removeAt(index);
    if (selected)
        m_selectedPresetId.clear();
    if (!persistOrRestore(previous))
        return false;
    refresh();
    if (selected)
        emit selectedPresetChanged();
    emit presetRemoved(id);
    return true;
}

bool PresetModel::setFolder(const QString &id, const QString &folderId)
{
    return updatePreset(id, { { QStringLiteral("folderId"), folderId } });
}

bool PresetModel::setFavorite(const QString &id, bool favorite)
{
    return updatePreset(id, { { QStringLiteral("isFavorite"), favorite } });
}

int PresetModel::createVersion(const QString &id)
{
    const int index = entryIndex(id);
    if (index < 0) {
        setError(QStringLiteral("PRESET DOES NOT EXIST"));
        return 0;
    }
    if (m_entries.at(index).source == QStringLiteral("builtin")) {
        setError(QStringLiteral("BUILT-IN PRESETS DO NOT HAVE EDITABLE VERSIONS"));
        return 0;
    }
    const PersistedState previous = persistedState();
    PresetEntry &entry = m_entries[index];
    if (!appendVersion(entry)) {
        setError(QStringLiteral("PRESET VERSION NUMBER IS EXHAUSTED"));
        return 0;
    }
    entry.updatedAt = timestamp();
    const int version = entry.currentVersion;
    if (!persistOrRestore(previous))
        return 0;
    refresh();
    emit presetUpdated(id);
    return version;
}

bool PresetModel::rollback(const QString &id, int versionNumber)
{
    const int index = entryIndex(id);
    if (index < 0) {
        setError(QStringLiteral("PRESET DOES NOT EXIST"));
        return false;
    }
    if (m_entries.at(index).source == QStringLiteral("builtin")) {
        setError(QStringLiteral("BUILT-IN PRESETS ARE READ-ONLY; SAVE A COPY INSTEAD"));
        return false;
    }
    if (versionNumber <= 0) {
        setError(QStringLiteral("PRESET VERSION MUST BE POSITIVE"));
        return false;
    }
    const PersistedState previous = persistedState();
    PresetEntry &entry = m_entries[index];
    for (const PresetVersion &version : entry.versions) {
        if (version.version != versionNumber)
            continue;
        const PresetEntry before = entry;
        if (!applyVersion(entry, version)) {
            entry = before;
            setError(QStringLiteral("PRESET VERSION IS INVALID"));
            return false;
        }
        if (entry.currentVersion == versionNumber
            && snapshotValues(before) == snapshotValues(entry)) {
            setError({});
            return true;
        }
        entry.currentVersion = versionNumber;
        entry.updatedAt = timestamp();
        if (!entry.serverId.isEmpty()) {
            entry.localChanges = !sameServerContent(entry, entry.serverName, entry.serverPrompt,
                                                    entry.serverImageUrl, entry.serverFavorite);
            updateSyncState(entry, before.syncState == QStringLiteral("conflict"));
        }
        if (!persistOrRestore(previous))
            return false;
        refresh();
        emit presetUpdated(id);
        return true;
    }
    setError(QStringLiteral("PRESET VERSION IS OUTSIDE THE RETAINED HISTORY"));
    return false;
}

QVariantList PresetModel::versionsForPreset(const QString &id) const
{
    const int index = entryIndex(id);
    return index < 0 ? QVariantList() : versionList(m_entries.at(index));
}

void PresetModel::rename(int index, const QString &newName)
{
    if (index >= 0 && index < m_filtered.size())
        renamePreset(m_entries.at(m_filtered.at(index)).id, newName);
}

void PresetModel::removeAt(int index)
{
    if (index >= 0 && index < m_filtered.size())
        removePreset(m_entries.at(m_filtered.at(index)).id);
}

void PresetModel::move(int from, int to)
{
    if (from < 0 || from >= m_filtered.size() || to < 0 || to >= m_filtered.size() || from == to)
        return;
    const int source = m_filtered.at(from);
    const int destination = m_filtered.at(to);
    if (m_entries.at(source).source == QStringLiteral("builtin")
        || m_entries.at(destination).source == QStringLiteral("builtin")) {
        setError(QStringLiteral("BUILT-IN PRESETS CANNOT BE REORDERED"));
        return;
    }
    const PersistedState previous = persistedState();
    m_entries.move(source, destination);
    if (!persistOrRestore(previous))
        return;
    refresh();
}

QString PresetModel::createFolder(const QString &name)
{
    const QString trimmed = name.trimmed().left(100);
    if (trimmed.isEmpty()) {
        setError(QStringLiteral("FOLDER NAME IS REQUIRED"));
        return {};
    }
    if (m_folders.size() >= maxFolders) {
        setError(QStringLiteral("FOLDER LIBRARY IS FULL"));
        return {};
    }
    for (const PresetFolder &folder : m_folders) {
        if (folder.name.compare(trimmed, Qt::CaseInsensitive) == 0) {
            setError(QStringLiteral("A FOLDER WITH THIS NAME ALREADY EXISTS"));
            return {};
        }
    }
    PresetFolder folder;
    do {
        folder.id = QStringLiteral("folder-") + QUuid::createUuid().toString(QUuid::WithoutBraces);
    } while (folderExists(folder.id));
    folder.name = trimmed;
    folder.createdAt = timestamp();
    folder.updatedAt = folder.createdAt;
    const QString id = folder.id;
    const PersistedState previous = persistedState();
    m_folders.append(std::move(folder));
    if (!persistOrRestore(previous))
        return {};
    emit foldersChanged();
    return id;
}

bool PresetModel::renameFolder(const QString &id, const QString &name)
{
    const QString trimmed = name.trimmed().left(100);
    if (trimmed.isEmpty()) {
        setError(QStringLiteral("FOLDER NAME IS REQUIRED"));
        return false;
    }
    int index = -1;
    for (int position = 0; position < m_folders.size(); ++position) {
        const PresetFolder &folder = m_folders.at(position);
        if (folder.id == id)
            index = position;
        if (folder.id != id && folder.name.compare(trimmed, Qt::CaseInsensitive) == 0) {
            setError(QStringLiteral("A FOLDER WITH THIS NAME ALREADY EXISTS"));
            return false;
        }
    }
    if (index < 0) {
        setError(QStringLiteral("FOLDER DOES NOT EXIST"));
        return false;
    }
    if (m_folders.at(index).name == trimmed) {
        setError({});
        return true;
    }
    const PersistedState previous = persistedState();
    PresetFolder &folder = m_folders[index];
    folder.name = trimmed;
    folder.updatedAt = timestamp();
    if (!persistOrRestore(previous))
        return false;
    emit foldersChanged();
    return true;
}

bool PresetModel::deleteFolder(const QString &id)
{
    const int index = [&] {
        for (int position = 0; position < m_folders.size(); ++position) {
            if (m_folders.at(position).id == id)
                return position;
        }
        return -1;
    }();
    if (index < 0) {
        setError(QStringLiteral("FOLDER DOES NOT EXIST"));
        return false;
    }
    const PersistedState previous = persistedState();
    m_folders.removeAt(index);
    for (PresetEntry &entry : m_entries) {
        if (entry.folderId == id)
            entry.folderId.clear();
    }
    const bool filterReset = m_folderFilter == id;
    if (filterReset)
        m_folderFilter = QStringLiteral("all");
    if (!persistOrRestore(previous))
        return false;
    refresh();
    emit foldersChanged();
    if (filterReset) {
        emit folderFilterChanged();
        emit filterChanged();
    }
    return true;
}

QVariantMap PresetModel::reconcileInternal(const QVariantList &characters, bool markMissing,
                                           const QString &linkLocalId)
{
    const PersistedState previous = persistedState();
    int added = 0;
    int updated = 0;
    int conflicts = 0;
    int missing = 0;
    int ignored = 0;
    int unchanged = 0;
    QSet<QString> seen;
    const int count = std::min(static_cast<int>(characters.size()), maxServerBatch);
    ignored = static_cast<int>(characters.size()) - count;
    const bool completeSnapshot = markMissing && characters.size() <= maxServerBatch;
    if (completeSnapshot) {
        for (PresetEntry &entry : m_entries) {
            if (!entry.serverId.isEmpty())
                entry.serverPresent = false;
        }
    }
    for (int position = 0; position < count; ++position) {
        const QVariantMap map = characters.at(position).toMap();
        const QString serverId = serverIdentifier(map);
        const QString name = map.value(QStringLiteral("name")).toString().trimmed().left(100);
        const QString prompt = map.value(QStringLiteral("prompt")).toString().trimmed().left(4000);
        const QString image = remoteImage(aliasedValue(map, { "image_url", "imageUrl" }).toString());
        const bool favorite = aliasedValue(map, { "is_favorite", "isFavorite" }).toBool();
        const QString createdAt = aliasedValue(map, { "created_at", "createdAt" }).toString().left(64);
        const QString updatedAt = aliasedValue(map, { "updated_at", "updatedAt" }).toString().left(64);
        if (serverId.isEmpty() || name.isEmpty() || prompt.isEmpty() || seen.contains(serverId)) {
            ++ignored;
            continue;
        }
        seen.insert(serverId);

        int index = -1;
        bool linking = false;
        if (!linkLocalId.isEmpty()) {
            index = entryIndex(linkLocalId);
            const int other = serverEntryIndex(serverId);
            if (index < 0 || m_entries.at(index).source == QStringLiteral("builtin")
                || (!m_entries.at(index).serverId.isEmpty()
                    && m_entries.at(index).serverId != serverId)
                || (other >= 0 && other != index)) {
                ++ignored;
                continue;
            }
            linking = m_entries.at(index).serverId.isEmpty();
        } else {
            index = serverEntryIndex(serverId);
        }

        if (index < 0) {
            if (userCount() >= maxUserPresets) {
                ++ignored;
                continue;
            }
            PresetEntry entry;
            const QString desiredId = (QStringLiteral("server-") + serverId).left(256);
            entry.id = desiredId;
            if (entryIndex(entry.id) >= 0) {
                const QString base = desiredId.left(240) + QStringLiteral("-remote");
                entry.id = base;
                for (int suffix = 2; entryIndex(entry.id) >= 0; ++suffix)
                    entry.id = base + QString::number(suffix);
            }
            entry.name = name;
            entry.prompt = prompt;
            entry.shortPrompt = prompt.left(1000);
            entry.imageUrl = image;
            entry.modelFamily = QStringLiteral("lucy");
            entry.mode = defaultMode(entry.modelFamily, entry.imageUrl);
            entry.kind = QStringLiteral("character");
            entry.source = QStringLiteral("user");
            entry.visibility = QStringLiteral("private");
            entry.createdAt = timestamp();
            entry.updatedAt = entry.createdAt;
            entry.serverId = serverId;
            entry.serverName = name;
            entry.serverPrompt = prompt;
            entry.serverImageUrl = image;
            entry.serverCreatedAt = createdAt;
            entry.serverUpdatedAt = updatedAt;
            entry.isFavorite = favorite;
            entry.serverFavorite = favorite;
            entry.serverPresent = true;
            entry.syncState = QStringLiteral("synced");
            entry.currentVersion = 1;
            PresetVersion version;
            version.version = 1;
            version.createdAt = entry.createdAt;
            version.values = snapshotValues(entry);
            entry.versions.append(version);
            m_entries.append(std::move(entry));
            ++added;
            continue;
        }

        PresetEntry &entry = m_entries[index];
        const PresetEntry before = entry;
        const bool matches = sameServerContent(entry, name, prompt, image, favorite);
        const bool preserveLocal = (entry.localChanges || linking) && !matches;
        entry.serverId = serverId;
        entry.serverName = name;
        entry.serverPrompt = prompt;
        entry.serverImageUrl = image;
        entry.serverCreatedAt = createdAt;
        entry.serverUpdatedAt = updatedAt;
        entry.serverFavorite = favorite;
        entry.serverPresent = true;
        if (preserveLocal) {
            entry.localChanges = true;
            entry.syncState = QStringLiteral("conflict");
            ++conflicts;
        } else {
            const bool contentChanged = before.name != name || before.prompt != prompt
                                        || before.imageUrl != image;
            entry.name = name;
            entry.prompt = prompt;
            entry.imageUrl = image;
            entry.isFavorite = favorite;
            if (entry.shortPrompt.isEmpty())
                entry.shortPrompt = prompt.left(1000);
            if (entry.modelFamily.isEmpty() || entry.modelFamily == QStringLiteral("all"))
                entry.modelFamily = QStringLiteral("lucy");
            if (entry.mode.isEmpty())
                entry.mode = defaultMode(entry.modelFamily, entry.imageUrl);
            entry.localChanges = false;
            entry.syncState = QStringLiteral("synced");
            if (contentChanged && !appendVersion(entry)) {
                entry = before;
                ++ignored;
                continue;
            }
        }
        const bool changed = snapshotValues(before) != snapshotValues(entry)
                             || before.isFavorite != entry.isFavorite
                             || before.serverId != entry.serverId
                             || before.serverName != entry.serverName
                             || before.serverPrompt != entry.serverPrompt
                             || before.serverImageUrl != entry.serverImageUrl
                             || before.serverCreatedAt != entry.serverCreatedAt
                             || before.serverUpdatedAt != entry.serverUpdatedAt
                             || before.serverFavorite != entry.serverFavorite
                             || before.localChanges != entry.localChanges
                             || before.syncState != entry.syncState
                             || before.serverPresent != entry.serverPresent
                             || before.currentVersion != entry.currentVersion
                             || before.versions.size() != entry.versions.size();
        if (changed) {
            entry.updatedAt = timestamp();
            ++updated;
        } else {
            ++unchanged;
        }
    }
    bool missingChanged = false;
    if (completeSnapshot) {
        for (PresetEntry &entry : m_entries) {
            if (entry.serverId.isEmpty() || entry.serverPresent)
                continue;
            ++missing;
            const QString oldState = entry.syncState;
            const bool oldPresent = entry.serverPresent;
            if (!entry.localChanges && oldState != QStringLiteral("conflict"))
                entry.syncState = QStringLiteral("missing");
            updateSyncState(entry, oldState == QStringLiteral("conflict"));
            if (oldState != entry.syncState || oldPresent != entry.serverPresent) {
                entry.updatedAt = timestamp();
                missingChanged = true;
            }
        }
    }
    QVariantMap summary {
        { QStringLiteral("added"), added },
        { QStringLiteral("updated"), updated },
        { QStringLiteral("conflicts"), conflicts },
        { QStringLiteral("missing"), missing },
        { QStringLiteral("ignored"), ignored },
        { QStringLiteral("unchanged"), unchanged },
        { QStringLiteral("received"), count },
        { QStringLiteral("persisted"), true }
    };
    const bool dirty = added > 0 || updated > 0 || missingChanged;
    if (dirty && !persistOrRestore(previous)) {
        summary.insert(QStringLiteral("persisted"), false);
        summary.insert(QStringLiteral("error"), m_lastError);
        emit serverCharactersReconciled(summary);
        return summary;
    }
    if (dirty)
        refresh();
    if (ignored > 0)
        setError(QStringLiteral("SOME SERVER CHARACTER RECORDS WERE INVALID, DUPLICATED, OR OUTSIDE THE SUPPORTED BATCH"));
    else
        setError({});
    emit serverCharactersReconciled(summary);
    return summary;
}

QVariantMap PresetModel::reconcileServerCharacters(const QVariantList &characters)
{
    return reconcileInternal(characters, true);
}

QVariantMap PresetModel::reconcileServerResponse(const QVariantMap &response)
{
    QVariant value = response.value(QStringLiteral("characters"));
    if (!value.isValid())
        value = response.value(QStringLiteral("items"));
    if (value.isValid() && value.typeId() == QMetaType::QVariantList)
        return reconcileServerCharacters(value.toList());
    value = response.value(QStringLiteral("character"));
    if (value.isValid())
        return reconcileInternal({ value }, false);
    setError(QStringLiteral("SERVER CHARACTER RESPONSE HAS AN UNSUPPORTED SHAPE"));
    return {
        { QStringLiteral("added"), 0 },
        { QStringLiteral("updated"), 0 },
        { QStringLiteral("conflicts"), 0 },
        { QStringLiteral("missing"), 0 },
        { QStringLiteral("ignored"), 1 },
        { QStringLiteral("unchanged"), 0 },
        { QStringLiteral("received"), 0 },
        { QStringLiteral("persisted"), true }
    };
}

QString PresetModel::upsertServerCharacter(const QVariantMap &character)
{
    const QString serverId = serverIdentifier(character);
    if (serverId.isEmpty()) {
        setError(QStringLiteral("SERVER CHARACTER ID IS REQUIRED"));
        return {};
    }
    const QVariantMap summary = reconcileInternal({ character }, false);
    if (!summary.value(QStringLiteral("persisted")).toBool())
        return {};
    const int index = serverEntryIndex(serverId);
    return index < 0 ? QString() : m_entries.at(index).id;
}

bool PresetModel::linkServerCharacter(const QString &localId, const QVariantMap &character)
{
    const QString serverId = serverIdentifier(character);
    const int localIndex = entryIndex(localId);
    const int otherIndex = serverEntryIndex(serverId);
    if (serverId.isEmpty() || localIndex < 0
        || m_entries.at(localIndex).source == QStringLiteral("builtin")
        || (otherIndex >= 0 && otherIndex != localIndex)) {
        setError(QStringLiteral("SERVER CHARACTER CANNOT BE LINKED TO THIS PRESET"));
        return false;
    }
    const QVariantMap summary = reconcileInternal({ character }, false, localId);
    if (!summary.value(QStringLiteral("persisted")).toBool())
        return false;
    const int index = entryIndex(localId);
    return index >= 0 && m_entries.at(index).serverId == serverId;
}

bool PresetModel::markServerCharacterMissing(const QString &serverId)
{
    const int index = serverEntryIndex(serverId);
    if (index < 0) {
        setError(QStringLiteral("SERVER CHARACTER IS NOT LINKED TO A LOCAL PRESET"));
        return false;
    }
    PresetEntry &entry = m_entries[index];
    const QString nextState = entry.localChanges ? QStringLiteral("local_changes")
                                                : QStringLiteral("missing");
    if (!entry.serverPresent && entry.syncState == nextState) {
        setError({});
        return true;
    }
    const PersistedState previous = persistedState();
    entry.serverPresent = false;
    entry.syncState = nextState;
    entry.updatedAt = timestamp();
    const QString localId = entry.id;
    if (!persistOrRestore(previous))
        return false;
    refresh();
    emit presetUpdated(localId);
    return true;
}

bool PresetModel::confirmServerCharacterDeleted(const QString &serverId)
{
    const int index = serverEntryIndex(serverId);
    if (index < 0) {
        setError(QStringLiteral("SERVER CHARACTER IS NOT LINKED TO A LOCAL PRESET"));
        return false;
    }
    const PersistedState previous = persistedState();
    PresetEntry &entry = m_entries[index];
    entry.serverId.clear();
    entry.serverName.clear();
    entry.serverPrompt.clear();
    entry.serverImageUrl.clear();
    entry.serverCreatedAt.clear();
    entry.serverUpdatedAt.clear();
    entry.serverFavorite = false;
    entry.serverPresent = false;
    entry.localChanges = false;
    entry.syncState = QStringLiteral("local");
    entry.updatedAt = timestamp();
    const QString localId = entry.id;
    if (!persistOrRestore(previous))
        return false;
    refresh();
    emit presetUpdated(localId);
    return true;
}

QVariantMap PresetModel::serverCharacterCreatePayload(const QString &id) const
{
    const int index = entryIndex(id);
    if (index < 0 || m_entries.at(index).source == QStringLiteral("builtin"))
        return {};
    const PresetEntry &entry = m_entries.at(index);
    const QString name = entry.name.trimmed().left(100);
    const QString prompt = entry.prompt.trimmed().left(4000);
    if (name.isEmpty() || prompt.isEmpty())
        return {};
    QVariantMap payload {
        { QStringLiteral("name"), name },
        { QStringLiteral("prompt"), prompt }
    };
    const QString image = remoteImage(entry.imageUrl);
    if (!image.isEmpty())
        payload.insert(QStringLiteral("image_url"), image);
    return payload;
}

QVariantMap PresetModel::serverCharacterUpdatePayload(const QString &id) const
{
    const int index = entryIndex(id);
    if (index < 0 || m_entries.at(index).source == QStringLiteral("builtin")
        || m_entries.at(index).serverId.isEmpty())
        return {};
    const PresetEntry &entry = m_entries.at(index);
    QVariantMap payload;
    const QString name = entry.name.trimmed().left(100);
    const QString prompt = entry.prompt.trimmed().left(4000);
    if (name.isEmpty() || prompt.isEmpty())
        return {};
    if (name != entry.serverName)
        payload.insert(QStringLiteral("name"), name);
    if (prompt != entry.serverPrompt)
        payload.insert(QStringLiteral("prompt"), prompt);
    if (entry.isFavorite != entry.serverFavorite)
        payload.insert(QStringLiteral("is_favorite"), entry.isFavorite);
    const QString image = remoteImage(entry.imageUrl);
    if (image != entry.serverImageUrl)
        payload.insert(QStringLiteral("image_url"), image.isEmpty() ? QVariant() : QVariant(image));
    return payload;
}

bool PresetModel::requestServerSync(const QString &id)
{
    const int index = entryIndex(id);
    if (index < 0 || m_entries.at(index).source == QStringLiteral("builtin")) {
        setError(QStringLiteral("ONLY A USER PRESET CAN BE SYNCHRONIZED AS A SERVER CHARACTER"));
        return false;
    }
    const PresetEntry &entry = m_entries.at(index);
    if (entry.serverId.isEmpty()) {
        const QVariantMap payload = serverCharacterCreatePayload(id);
        if (payload.isEmpty()) {
            setError(QStringLiteral("SERVER CHARACTER CREATION REQUIRES A NAME, PROMPT, AND VALID REMOTE IMAGE URL"));
            return false;
        }
        setError({});
        emit characterCreateRequested(id, payload);
        return true;
    }
    const QVariantMap payload = serverCharacterUpdatePayload(id);
    if (payload.isEmpty()) {
        if (!entry.localChanges) {
            setError({});
            return true;
        }
        setError(QStringLiteral("LOCAL CHARACTER CHANGES EXCEED THE SUPPORTED SERVER FIELD CONTRACT"));
        return false;
    }
    setError({});
    emit characterUpdateRequested(id, entry.serverId, payload);
    return true;
}

bool PresetModel::requestServerDelete(const QString &id)
{
    const int index = entryIndex(id);
    if (index < 0 || m_entries.at(index).source == QStringLiteral("builtin")
        || m_entries.at(index).serverId.isEmpty()) {
        setError(QStringLiteral("SERVER DELETION REQUIRES A LINKED USER PRESET"));
        return false;
    }
    setError({});
    emit characterDeleteRequested(id, m_entries.at(index).serverId);
    return true;
}
