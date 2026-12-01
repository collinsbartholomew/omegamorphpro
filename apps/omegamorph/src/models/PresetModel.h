#pragma once

#include <QAbstractListModel>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>

struct PresetVersion
{
    int version = 1;
    QString createdAt;
    QVariantMap values;
};

struct PresetEntry
{
    QString id;
    QString name;
    QString shortPrompt;
    QString prompt;
    QString imageUrl;
    QString thumbnailUrl;
    QString generatedThumbnailUrl;
    QString modelFamily;
    QString mode;
    QString kind;
    QString source;
    QString folderId;
    QString note;
    QString visibility;
    QString createdAt;
    QString updatedAt;
    QString syncState;
    QString serverId;
    QString serverName;
    QString serverPrompt;
    QString serverImageUrl;
    QString serverCreatedAt;
    QString serverUpdatedAt;
    bool enhance = true;
    bool published = false;
    bool isFavorite = false;
    bool serverFavorite = false;
    bool serverPresent = false;
    bool localChanges = false;
    int currentVersion = 1;
    QVector<PresetVersion> versions;
};

struct PresetFolder
{
    QString id;
    QString name;
    QString createdAt;
    QString updatedAt;
};

class PresetModel : public QAbstractListModel
{
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(int filteredCount READ rowCount NOTIFY countChanged)
    Q_PROPERTY(int totalCount READ totalCount NOTIFY libraryChanged)
    Q_PROPERTY(int builtInCount READ builtInCount NOTIFY libraryChanged)
    Q_PROPERTY(int userCount READ userCount NOTIFY libraryChanged)
    Q_PROPERTY(bool loaded READ loaded NOTIFY loadedChanged)
    Q_PROPERTY(QString activeTab READ activeTab WRITE setActiveTab NOTIFY activeTabChanged)
    Q_PROPERTY(QString tab READ activeTab WRITE setActiveTab NOTIFY activeTabChanged)
    Q_PROPERTY(QString searchText READ searchText WRITE setSearchText NOTIFY searchTextChanged)
    Q_PROPERTY(QString modelFilter READ modelFilter WRITE setModelFilter NOTIFY modelFilterChanged)
    Q_PROPERTY(QString folderFilter READ folderFilter WRITE setFolderFilter NOTIFY folderFilterChanged)
    Q_PROPERTY(QString selectedPresetId READ selectedPresetId WRITE setSelectedPresetId NOTIFY selectedPresetChanged)
    Q_PROPERTY(QVariantMap selectedPreset READ selectedPreset NOTIFY selectedPresetChanged)
    Q_PROPERTY(QStringList availableModels READ availableModels CONSTANT)
    Q_PROPERTY(QVariantList folders READ folders NOTIFY foldersChanged)
    Q_PROPERTY(QString storagePath READ storagePath NOTIFY storagePathChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY lastErrorChanged)

public:
    enum Roles {
        IdRole = Qt::UserRole + 1,
        NameRole,
        ShortPromptRole,
        DescriptionRole,
        PromptRole,
        ImageUrlRole,
        ReferenceImageRole,
        ThumbnailUrlRole,
        ThumbnailRole,
        GeneratedThumbnailUrlRole,
        DisplayImageRole,
        ModelFamilyRole,
        ModelRole,
        ModeRole,
        KindRole,
        SourceRole,
        IsBuiltInRole,
        IsUserRole,
        RequiresReferenceRole,
        FolderIdRole,
        NoteRole,
        VisibilityRole,
        EnhanceRole,
        PublishedRole,
        IsFavoriteRole,
        CurrentVersionRole,
        VersionCountRole,
        VersionsRole,
        CreatedAtRole,
        UpdatedAtRole,
        ServerIdRole,
        ServerImageUrlRole,
        ServerCreatedAtRole,
        ServerUpdatedAtRole,
        ServerPresentRole,
        SyncStateRole,
        LocalChangesRole,
        IsSelectedRole
    };
    Q_ENUM(Roles)

    explicit PresetModel(QObject *parent = nullptr);
    ~PresetModel() override;

    int rowCount(const QModelIndex &parent = {}) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    int totalCount() const;
    int builtInCount() const;
    int userCount() const;
    bool loaded() const { return m_loaded; }
    QString activeTab() const { return m_activeTab; }
    QString searchText() const { return m_searchText; }
    QString modelFilter() const { return m_modelFilter; }
    QString folderFilter() const { return m_folderFilter; }
    QString selectedPresetId() const { return m_selectedPresetId; }
    QVariantMap selectedPreset() const;
    QStringList availableModels() const;
    QVariantList folders() const;
    QString storagePath() const;
    QString lastError() const { return m_lastError; }
    int storageSchemaVersion() const { return 1; }

    Q_INVOKABLE void setActiveTab(const QString &tab);
    Q_INVOKABLE void setSearchText(const QString &text);
    Q_INVOKABLE void setModelFilter(const QString &model);
    Q_INVOKABLE void setFolderFilter(const QString &folderId);
    Q_INVOKABLE void setSelectedPresetId(const QString &id);

    Q_INVOKABLE bool load();
    Q_INVOKABLE bool persist();
    Q_INVOKABLE QVariantMap get(int index) const;
    Q_INVOKABLE QVariantMap presetById(const QString &id) const;
    Q_INVOKABLE QVariantMap getById(const QString &id) const { return presetById(id); }
    Q_INVOKABLE int indexOfId(const QString &id) const;
    Q_INVOKABLE bool containsPreset(const QString &id) const;
    Q_INVOKABLE bool selectPreset(const QString &id);
    Q_INVOKABLE bool select(int index);
    Q_INVOKABLE void clearSelection();

    Q_INVOKABLE QString addCustom(const QString &name, const QString &prompt,
                                  const QString &mode = QStringLiteral("prompt"));
    Q_INVOKABLE QString createPreset(const QVariantMap &fields);
    Q_INVOKABLE bool updatePreset(const QString &id, const QVariantMap &changes);
    Q_INVOKABLE bool renamePreset(const QString &id, const QString &name);
    Q_INVOKABLE bool removePreset(const QString &id);
    Q_INVOKABLE bool setFolder(const QString &id, const QString &folderId);
    Q_INVOKABLE bool setFavorite(const QString &id, bool favorite);
    Q_INVOKABLE int createVersion(const QString &id);
    Q_INVOKABLE bool rollback(const QString &id, int version);
    Q_INVOKABLE bool selectVersion(const QString &id, int version) { return rollback(id, version); }
    Q_INVOKABLE QVariantList versionsForPreset(const QString &id) const;

    Q_INVOKABLE QString createFolder(const QString &name);
    Q_INVOKABLE bool renameFolder(const QString &id, const QString &name);
    Q_INVOKABLE bool deleteFolder(const QString &id);

    Q_INVOKABLE QVariantMap reconcileServerCharacters(const QVariantList &characters);
    Q_INVOKABLE QVariantMap reconcileServerResponse(const QVariantMap &response);
    Q_INVOKABLE QString upsertServerCharacter(const QVariantMap &character);
    Q_INVOKABLE bool linkServerCharacter(const QString &localId, const QVariantMap &character);
    Q_INVOKABLE bool markServerCharacterMissing(const QString &serverId);
    Q_INVOKABLE bool confirmServerCharacterDeleted(const QString &serverId);
    Q_INVOKABLE QVariantMap serverCharacterCreatePayload(const QString &id) const;
    Q_INVOKABLE QVariantMap serverCharacterUpdatePayload(const QString &id) const;
    Q_INVOKABLE bool requestServerSync(const QString &id);
    Q_INVOKABLE bool requestServerDelete(const QString &id);

public slots:
    void rename(int index, const QString &newName);
    void removeAt(int index);
    void move(int from, int to);
    void setTab(const QString &tab) { setActiveTab(tab); }

signals:
    void countChanged();
    void libraryChanged();
    void loadedChanged();
    void activeTabChanged();
    void searchTextChanged();
    void modelFilterChanged();
    void folderFilterChanged();
    void filterChanged();
    void selectedPresetChanged();
    void foldersChanged();
    void storagePathChanged();
    void lastErrorChanged();
    void presetAdded(const QString &id);
    void presetUpdated(const QString &id);
    void presetRemoved(const QString &id);
    void serverCharactersReconciled(const QVariantMap &summary);
    void characterCreateRequested(const QString &localId, const QVariantMap &fields);
    void characterUpdateRequested(const QString &localId, const QString &serverId,
                                  const QVariantMap &fields);
    void characterDeleteRequested(const QString &localId, const QString &serverId);

private:
    int entryIndex(const QString &id) const;
    int serverEntryIndex(const QString &serverId) const;
    QVariantMap entryMap(const PresetEntry &entry) const;
    QVariantMap serverCharacterMap(const PresetEntry &entry) const;
    bool entryMatchesFilters(const PresetEntry &entry, const QString &query) const;
    void rebuildFiltered();
    void applySearchFilter();
    void refresh();
    void setError(const QString &error);
    bool saveSettings();
    void scheduleSettingsPersist();
    bool flushSettings();
    QVariantMap reconcileInternal(const QVariantList &characters, bool markMissing,
                                  const QString &linkLocalId = {});
    struct PersistedState {
        QVector<PresetEntry> entries;
        QVector<PresetFolder> folders;
        QString selectedPresetId;
        QString folderFilter;
        bool libraryDirty;
        bool settingsDirty;
    };

    PersistedState persistedState() const;
    bool persistOrRestore(const PersistedState &previous);
    bool folderExists(const QString &id) const;
    bool appendVersion(PresetEntry &entry);
    bool applyVersion(PresetEntry &entry, const PresetVersion &version);
    void updateSyncState(PresetEntry &entry, bool conflict = false) const;

    QVector<PresetEntry> m_entries;
    QVector<int> m_filtered;
    QVector<PresetFolder> m_folders;
    QString m_activeTab = QStringLiteral("all");
    QString m_searchText;
    QString m_modelFilter = QStringLiteral("all");
    QString m_folderFilter = QStringLiteral("all");
    QString m_selectedPresetId;
    QString m_lastError;
    QTimer m_settingsPersistTimer;
    bool m_loaded = false;
    bool m_libraryDirty = true;
    bool m_settingsDirty = false;
};
