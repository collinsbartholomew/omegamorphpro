#include "models/PresetModel.h"
#include "core/PresetSyncController.h"
#include "services/ApiClient.h"

#include <QtTest/QtTest>

#include <QAbstractItemModel>
#include <QFile>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QUuid>

namespace {

// The Stage 3 audit lane owns only this test translation unit, so the new
// audit slots live in this self-contained test class. Each slot installs a
// fresh application identity so the preset store and settings are isolated.

void isolateApplication()
{
    QStandardPaths::setTestModeEnabled(true);
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorphTest"));
    QCoreApplication::setApplicationName(QUuid::createUuid().toString(QUuid::WithoutBraces));
}

QString storePathForCurrentApp()
{
    QString base = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    if (base.isEmpty())
        base = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
               + QStringLiteral("/OmegaMorph");
    return base.isEmpty() ? QString() : base + QStringLiteral("/presets/library.json");
}

void resetIsolation()
{
    isolateApplication();
    QFile::remove(storePathForCurrentApp());
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    settings.clear();
    settings.sync();
}

void finish(ApiClient *api, quint64 operationId, const ApiResult &result)
{
    QMetaObject::invokeMethod(api, "requestFinished", Qt::DirectConnection,
                              Q_ARG(quint64, operationId), Q_ARG(ApiResult, result));
}

QVariantMap character(const QString &id, const QString &name, const QString &prompt,
                      const QString &image = QString())
{
    QVariantMap map {
        { QStringLiteral("id"), id },
        { QStringLiteral("name"), name },
        { QStringLiteral("prompt"), prompt },
        { QStringLiteral("is_favorite"), false },
        { QStringLiteral("created_at"), QStringLiteral("2026-01-02T03:04:05.000Z") },
        { QStringLiteral("updated_at"), QStringLiteral("2026-01-02T03:04:05.000Z") }
    };
    map.insert(QStringLiteral("image_url"), image);
    return map;
}

int cancelledCount(const QSignalSpy &spy)
{
    int count = 0;
    for (const QList<QVariant> &args : spy) {
        if (args.size() >= 2 && args.at(1).value<ApiResult>().cancelled)
            ++count;
    }
    return count;
}

bool cancelledOperation(const QSignalSpy &spy, quint64 operationId)
{
    for (const QList<QVariant> &args : spy) {
        if (args.size() >= 2 && args.at(0).toULongLong() == operationId
            && args.at(1).value<ApiResult>().cancelled)
            return true;
    }
    return false;
}

class PresetFilterRemediationTest : public QObject
{
    Q_OBJECT

private slots:
    void searchUpdatesRowsWithoutResettingTheModel()
    {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        QVERIFY(qputenv("XDG_DATA_HOME", temporary.filePath(QStringLiteral("data")).toUtf8()));
        QVERIFY(qputenv("XDG_CONFIG_HOME", temporary.filePath(QStringLiteral("config")).toUtf8()));
        QStandardPaths::setTestModeEnabled(true);
        QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorphRemediation"));
        QCoreApplication::setApplicationName(QStringLiteral("PresetFilterRemediation"));

        PresetModel model;
        model.setActiveTab(QStringLiteral("all"));
        model.setModelFilter(QStringLiteral("all"));
        model.setFolderFilter(QStringLiteral("all"));
        model.setSearchText(QString());
        QCOMPARE(model.totalCount(), 51);
        QCOMPARE(model.rowCount(), 51);

        QSignalSpy resetSpy(&model, &QAbstractItemModel::modelReset);
        QSignalSpy insertedSpy(&model, &QAbstractItemModel::rowsInserted);
        QSignalSpy removedSpy(&model, &QAbstractItemModel::rowsRemoved);

        model.setSearchText(QStringLiteral("Pirates"));
        QCOMPARE(model.rowCount(), 1);
        QCOMPARE(model.get(0).value(QStringLiteral("id")).toString(),
                 QStringLiteral("lucy-restyle-pirates"));
        QVERIFY(removedSpy.count() > 0);

        model.setSearchText(QString());
        QCOMPARE(model.rowCount(), model.totalCount());
        QVERIFY(insertedSpy.count() > 0);

        model.setSearchText(QStringLiteral("no-such-preset-query"));
        QCOMPARE(model.rowCount(), 0);
        model.setSearchText(QStringLiteral("pIrAtEs"));
        QCOMPARE(model.rowCount(), 1);
        QCOMPARE(model.indexOfId(QStringLiteral("lucy-restyle-pirates")), 0);

        model.setSearchText(QString());
        QCOMPARE(model.rowCount(), model.totalCount());
        for (int row = 0; row < model.rowCount(); ++row) {
            const QString id = model.get(row).value(QStringLiteral("id")).toString();
            QVERIFY(!id.isEmpty());
            QCOMPARE(model.data(model.index(row, 0), PresetModel::IdRole).toString(), id);
            QCOMPARE(model.indexOfId(id), row);
        }
        QCOMPARE(resetSpy.count(), 0);
    }

    // Filtered rows (get/select/rename/removeAt/move/indexOfId) and direct-ID
    // lookups (presetById/containsPreset/selectPreset/CRUD) must stay consistent:
    // a filtered-out preset has no row but remains addressable by id.
    void filteredRowsAndDirectIdLookupsStayConsistent()
    {
        resetIsolation();
        PresetModel model;
        const QString a = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Alpha") },
                                              { QStringLiteral("prompt"), QStringLiteral("p1 needle-7f3a") }});
        const QString b = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Beta") },
                                              { QStringLiteral("prompt"), QStringLiteral("needle-7f3a p2") }});
        const QString c = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Gamma") },
                                              { QStringLiteral("prompt"), QStringLiteral("p3") }});
        QVERIFY(!a.isEmpty() && !b.isEmpty() && !c.isEmpty());

        model.setActiveTab(QStringLiteral("mine"));
        QCOMPARE(model.rowCount(), 3);
        model.setSearchText(QStringLiteral("needle-7f3a"));
        QCOMPARE(model.rowCount(), 2);
        QCOMPARE(model.indexOfId(a), 0);
        QCOMPARE(model.indexOfId(b), 1);
        QCOMPARE(model.indexOfId(c), -1); // filtered out: no row...
        QVERIFY(model.containsPreset(c)); // ...but direct-ID lookups still work
        QVERIFY(!model.presetById(c).isEmpty());
        QVERIFY(model.updatePreset(c, {{ QStringLiteral("note"), QStringLiteral("edited while hidden") }}));
        QVERIFY(model.selectPreset(c));
        QCOMPARE(model.selectedPresetId(), c);

        QVERIFY(model.select(0));
        QCOMPARE(model.selectedPresetId(), a);
        QCOMPARE(model.get(0).value(QStringLiteral("id")).toString(), a);
        QCOMPARE(model.data(model.index(0, 0), PresetModel::IdRole).toString(), a);
        QCOMPARE(model.data(model.index(0, 0), PresetModel::IsSelectedRole).toBool(), true);

        model.setSearchText(QString());
        QCOMPARE(model.rowCount(), 3);
        QCOMPARE(model.indexOfId(c), 2);
        QCOMPARE(model.presetById(c).value(QStringLiteral("note")).toString(),
                 QStringLiteral("edited while hidden"));

        model.setSearchText(QStringLiteral("needle-7f3a"));
        model.removeAt(0); // row-based removal uses the filtered row
        QVERIFY(!model.containsPreset(a));
        QVERIFY(model.containsPreset(b));
        QVERIFY(model.containsPreset(c));
        QCOMPARE(model.selectedPresetId(), QString()); // removing the selection clears it
    }

    // A burst of selection changes is debounced: nothing is written synchronously,
    // and the single trailing flush persists the final value across a restart.
    void selectionChangeDebouncesToOneTrailingFlush()
    {
        resetIsolation();
        PresetModel model;
        const QString a = model.createPreset({{ QStringLiteral("name"), QStringLiteral("A") },
                                              { QStringLiteral("prompt"), QStringLiteral("pa") }});
        const QString b = model.createPreset({{ QStringLiteral("name"), QStringLiteral("B") },
                                              { QStringLiteral("prompt"), QStringLiteral("pb") }});
        const QString c = model.createPreset({{ QStringLiteral("name"), QStringLiteral("C") },
                                              { QStringLiteral("prompt"), QStringLiteral("pc") }});
        QVERIFY(!a.isEmpty() && !b.isEmpty() && !c.isEmpty());
        QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        const QString settingsFile = settings.fileName();
        QFile::remove(settingsFile);
        const auto containsFinalSelection = [&]() {
            QFile file(settingsFile);
            return file.open(QIODevice::ReadOnly)
                   && file.readAll().contains("selectedPresetId=" + c.toUtf8());
        };
        model.setSelectedPresetId(a);
        model.setSelectedPresetId(b);
        model.setSelectedPresetId(c); // burst, no event processing in between
        QVERIFY(!containsFinalSelection());
        QTRY_VERIFY_WITH_TIMEOUT(containsFinalSelection(), 5000);

        PresetModel reloaded;
        QCOMPARE(reloaded.selectedPresetId(), c);
    }

    // The exact field map the Stage 3 create dialogs (PresetEditorDialog /
    // SavePresetDialog) pass to createPreset must persist across a restart.
    void stage3CreateDialogDraftPersistsAcrossRestart()
    {
        resetIsolation();
        QString id;
        QString folder;
        {
            PresetModel model;
            folder = model.createFolder(QStringLiteral("Stage3 Folder"));
            QVERIFY(!folder.isEmpty());
            model.setActiveTab(QStringLiteral("mine"));
            model.setFolderFilter(folder);
            const QVariantMap fields {
                { QStringLiteral("name"), QStringLiteral("Dialog Preset") },
                { QStringLiteral("prompt"), QStringLiteral("dialog prompt") },
                { QStringLiteral("modelFamily"), QStringLiteral("lucy-vton") },
                { QStringLiteral("folderId"), folder },
                { QStringLiteral("visibility"), QStringLiteral("private") },
                { QStringLiteral("note"), QStringLiteral("dialog note") },
                { QStringLiteral("enhance"), false },
                { QStringLiteral("imageUrl"), QStringLiteral("file:///tmp/stage3/pic.png") },
                { QStringLiteral("select"), true }
            };
            id = model.createPreset(fields);
            QVERIFY2(!id.isEmpty(), qPrintable(model.lastError()));
            QCOMPARE(model.selectedPresetId(), id);
            QVERIFY(model.persist());
        }
        {
            PresetModel reloaded;
            QVERIFY(reloaded.load());
            QCOMPARE(reloaded.activeTab(), QStringLiteral("mine"));
            QCOMPARE(reloaded.folderFilter(), folder);
            QCOMPARE(reloaded.selectedPresetId(), id);
            const QVariantMap entry = reloaded.presetById(id);
            QVERIFY(!entry.isEmpty());
            QCOMPARE(entry.value(QStringLiteral("name")).toString(), QStringLiteral("Dialog Preset"));
            QCOMPARE(entry.value(QStringLiteral("prompt")).toString(), QStringLiteral("dialog prompt"));
            QCOMPARE(entry.value(QStringLiteral("modelFamily")).toString(), QStringLiteral("lucy-vton"));
            QCOMPARE(entry.value(QStringLiteral("mode")).toString(), QStringLiteral("garment"));
            QCOMPARE(entry.value(QStringLiteral("folderId")).toString(), folder);
            QCOMPARE(entry.value(QStringLiteral("visibility")).toString(), QStringLiteral("private"));
            QCOMPARE(entry.value(QStringLiteral("note")).toString(), QStringLiteral("dialog note"));
            QCOMPARE(entry.value(QStringLiteral("enhance")).toBool(), false);
            QCOMPARE(entry.value(QStringLiteral("imageUrl")).toString(),
                     QStringLiteral("/tmp/stage3/pic.png"));
            QCOMPARE(entry.value(QStringLiteral("currentVersion")).toInt(), 1);
            QCOMPARE(entry.value(QStringLiteral("syncState")).toString(), QStringLiteral("local"));
            QCOMPARE(reloaded.folders().size(), 1);
        }
    }

    void createDraftAndFolderValidation()
    {
        resetIsolation();
        PresetModel model;
        QVERIFY(model.createPreset({{ QStringLiteral("name"), QString() },
                                    { QStringLiteral("prompt"), QString() }}).isEmpty());
        QVERIFY(!model.lastError().isEmpty());
        QVERIFY(model.createPreset({{ QStringLiteral("name"), QStringLiteral("No prompt or image") },
                                    { QStringLiteral("prompt"), QString() }}).isEmpty());
        const QString imageOnly = model.createPreset({
            { QStringLiteral("name"), QStringLiteral("Image only") },
            { QStringLiteral("prompt"), QString() },
            { QStringLiteral("imageUrl"), QStringLiteral("https://example.com/x.png") }});
        QVERIFY(!imageOnly.isEmpty()); // an image alone satisfies the draft contract
        QVERIFY(model.createPreset({{ QStringLiteral("name"), QStringLiteral("Bad folder") },
                                    { QStringLiteral("prompt"), QStringLiteral("p") },
                                    { QStringLiteral("folderId"), QStringLiteral("folder-missing") }}).isEmpty());
        QCOMPARE(model.lastError(), QStringLiteral("Preset folder does not exist"));

        const QString folder = model.createFolder(QStringLiteral("F1"));
        QVERIFY(!folder.isEmpty());
        const QString id = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Ok") },
                                               { QStringLiteral("prompt"), QStringLiteral("p") },
                                               { QStringLiteral("folderId"), folder }});
        QVERIFY(!id.isEmpty());
        QVERIFY(!model.updatePreset(id, {{ QStringLiteral("folderId"), QStringLiteral("folder-missing") }}));
        QCOMPARE(model.presetById(id).value(QStringLiteral("folderId")).toString(), folder);

        QVERIFY(model.createFolder(QString()).isEmpty());
        QVERIFY(model.createFolder(QStringLiteral("   ")).isEmpty());
        QVERIFY(model.createFolder(QStringLiteral("f1")).isEmpty()); // duplicate, case-insensitive
        QVERIFY(!model.renameFolder(QStringLiteral("folder-missing"), QStringLiteral("X")));
        QVERIFY(!model.deleteFolder(QStringLiteral("folder-missing")));
    }

    // The publish marker is local-only: it never leaks into a server payload and
    // it persists across a restart without touching the sync state.
    void publishMarkerIsLocalOnlyAndPersisted()
    {
        resetIsolation();
        PresetModel model;
        const QString id = model.createPreset({{ QStringLiteral("name"), QStringLiteral("P") },
                                               { QStringLiteral("prompt"), QStringLiteral("p") }});
        QVERIFY(!id.isEmpty());
        QVERIFY(model.updatePreset(id, {{ QStringLiteral("published"), true }}));
        QVERIFY(model.presetById(id).value(QStringLiteral("published")).toBool());

        QSignalSpy createSpy(&model, &PresetModel::characterCreateRequested);
        QVERIFY(model.requestServerSync(id));
        QCOMPARE(createSpy.count(), 1);
        const QVariantMap payload = createSpy.first().at(1).toMap();
        QVERIFY(!payload.contains(QStringLiteral("published")));
        QVERIFY(!payload.contains(QStringLiteral("visibility")));

        QVERIFY(model.persist());
        PresetModel reloaded;
        QVERIFY(reloaded.load());
        const QVariantMap entry = reloaded.presetById(id);
        QVERIFY(entry.value(QStringLiteral("published")).toBool());
        QCOMPARE(entry.value(QStringLiteral("syncState")).toString(), QStringLiteral("local"));
        QVERIFY(entry.value(QStringLiteral("serverId")).toString().isEmpty());
    }

    // cancelAll must cancel every in-flight API operation exactly once and must
    // not leave a recorded failed action that retry() could resurrect.
    void cancelAllCancelsEveryInFlightOperation()
    {
        resetIsolation();
        qRegisterMetaType<ApiResult>();
        ApiClient api;
        PresetModel model;
        PresetSyncController controller(&api, &model);
        controller.setRetryPolicy(0, 0);
        const QString localId = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Local") },
                                                    { QStringLiteral("prompt"), QStringLiteral("Prompt") }});
        QVERIFY(!localId.isEmpty());

        const quint64 failId = controller.refresh();
        QVERIFY(failId > 0);
        ApiResult fail;
        fail.operationId = failId;
        fail.httpStatus = 400;
        fail.failure = ApiResult::Failure::Http;
        fail.code = QStringLiteral("bad");
        fail.message = QStringLiteral("bad");
        finish(&api, failId, fail);
        QCOMPARE(controller.pending(), 0);

        const quint64 refreshId = controller.refresh();
        QVERIFY(refreshId > 0);
        QVERIFY(model.requestServerSync(localId)); // queued behind the refresh
        QVERIFY(controller.isPending(localId));
        QCOMPARE(controller.pending(), 2);

        QSignalSpy apiSpy(&api, &ApiClient::requestFinished);
        controller.cancelAll();
        QCOMPARE(controller.pending(), 0);
        QVERIFY(!controller.refreshing());
        QVERIFY(!controller.isPending(localId));
        QVERIFY(!controller.retry()); // cancel-all clears the recorded failed action
        api.cancelAll(); // must find nothing left in flight at the API level
        QCOMPARE(cancelledCount(apiSpy), 1); // exactly the in-flight refresh was cancelled
    }

    // retry() must re-enqueue a failed update/delete with the current server id.
    void retryReenqueuesFailedUpdateAndDelete()
    {
        resetIsolation();
        qRegisterMetaType<ApiResult>();
        ApiClient api;
        PresetModel model;
        PresetSyncController controller(&api, &model);
        controller.setRetryPolicy(0, 0);
        const QString localId = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Local") },
                                                    { QStringLiteral("prompt"), QStringLiteral("v1") }});
        QVERIFY(!localId.isEmpty());
        QVERIFY(model.linkServerCharacter(localId, character(QStringLiteral("server-9"),
                                                             QStringLiteral("Local"), QStringLiteral("v1"))));
        QVERIFY(model.updatePreset(localId, {{ QStringLiteral("prompt"), QStringLiteral("v2") }}));
        QVERIFY(model.requestServerSync(localId));
        const quint64 op = controller.operationIdFor(localId);
        QVERIFY(op > 0);

        QSignalSpy syncSpy(&controller, &PresetSyncController::syncFinished);
        ApiResult fail;
        fail.operationId = op;
        fail.httpStatus = 400;
        fail.failure = ApiResult::Failure::Http;
        fail.code = QStringLiteral("bad");
        fail.message = QStringLiteral("bad");
        finish(&api, op, fail);
        QCOMPARE(syncSpy.count(), 1);
        QCOMPARE(syncSpy.last().at(1).toBool(), false);

        QVERIFY(controller.retry());
        QVERIFY(controller.isPending(localId));
        const quint64 retryOp = controller.operationIdFor(localId);
        QVERIFY(retryOp > 0);
        QVERIFY(retryOp != op);
        ApiResult ok;
        ok.ok = true;
        ok.operationId = retryOp;
        ok.data = character(QStringLiteral("server-9"), QStringLiteral("Local"), QStringLiteral("v2"));
        finish(&api, retryOp, ok);
        QCOMPARE(syncSpy.count(), 2);
        QCOMPARE(syncSpy.last().at(1).toBool(), true);
        QCOMPARE(model.presetById(localId).value(QStringLiteral("syncState")).toString(),
                 QStringLiteral("synced"));
        QVERIFY(!model.presetById(localId).value(QStringLiteral("localChanges")).toBool());

        QVERIFY(model.requestServerDelete(localId));
        const quint64 deleteOp = controller.operationIdFor(localId);
        QVERIFY(deleteOp > 0);
        ApiResult deleteFail;
        deleteFail.operationId = deleteOp;
        deleteFail.httpStatus = 400;
        deleteFail.failure = ApiResult::Failure::Http;
        finish(&api, deleteOp, deleteFail);
        QVERIFY(controller.retry());
        const quint64 deleteRetry = controller.operationIdFor(localId);
        QVERIFY(deleteRetry > 0);
        QVERIFY(deleteRetry != deleteOp);
        ApiResult deleteOk;
        deleteOk.ok = true;
        deleteOk.operationId = deleteRetry;
        finish(&api, deleteRetry, deleteOk);
        QVERIFY(model.presetById(localId).value(QStringLiteral("serverId")).toString().isEmpty());
        api.cancelAll();
    }

    // A newer sync request for the same preset supersedes the in-flight one so the
    // server never receives a stale snapshot; the stale response is ignored.
    void newerSyncRequestSupersedesInFlightRequest()
    {
        resetIsolation();
        qRegisterMetaType<ApiResult>();
        ApiClient api;
        PresetModel model;
        PresetSyncController controller(&api, &model);
        const QString localId = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Local") },
                                                    { QStringLiteral("prompt"), QStringLiteral("v1") }});
        QVERIFY(!localId.isEmpty());
        QVERIFY(model.requestServerSync(localId));
        const quint64 op1 = controller.operationIdFor(localId);
        QVERIFY(op1 > 0);

        QSignalSpy apiSpy(&api, &ApiClient::requestFinished);
        QSignalSpy syncSpy(&controller, &PresetSyncController::syncFinished);
        QVERIFY(model.updatePreset(localId, {{ QStringLiteral("prompt"), QStringLiteral("v2") }}));
        QVERIFY(model.requestServerSync(localId));
        const quint64 op2 = controller.operationIdFor(localId);
        QVERIFY(op2 > 0);
        QVERIFY(op2 != op1);
        QVERIFY(cancelledOperation(apiSpy, op1));

        // A late response for the superseded operation is ignored.
        ApiResult stale;
        stale.ok = true;
        stale.operationId = op1;
        stale.data = character(QStringLiteral("server-stale"), QStringLiteral("Stale"), QStringLiteral("s"));
        finish(&api, op1, stale);
        QCOMPARE(syncSpy.count(), 0);
        QVERIFY(model.presetById(localId).value(QStringLiteral("serverId")).toString().isEmpty());

        ApiResult ok;
        ok.ok = true;
        ok.operationId = op2;
        ok.data = character(QStringLiteral("server-7"), QStringLiteral("Local"), QStringLiteral("v2"));
        finish(&api, op2, ok);
        QCOMPARE(syncSpy.count(), 1);
        QCOMPARE(syncSpy.last().at(1).toBool(), true);
        const QVariantMap entry = model.presetById(localId);
        QCOMPARE(entry.value(QStringLiteral("serverId")).toString(), QStringLiteral("server-7"));
        QCOMPARE(entry.value(QStringLiteral("syncState")).toString(), QStringLiteral("synced"));
        QVERIFY(!entry.value(QStringLiteral("localChanges")).toBool());
        api.cancelAll();
    }

    // A successful update must not resurrect a locally removed preset as a new
    // server entry, and it must be reported as failed for that preset.
    void updateSuccessRequiresLiveLocalLink()
    {
        resetIsolation();
        qRegisterMetaType<ApiResult>();
        ApiClient api;
        PresetModel model;
        PresetSyncController controller(&api, &model);
        const QString localId = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Local") },
                                                    { QStringLiteral("prompt"), QStringLiteral("v1") }});
        QVERIFY(!localId.isEmpty());
        QVERIFY(model.linkServerCharacter(localId, character(QStringLiteral("server-5"),
                                                             QStringLiteral("Local"), QStringLiteral("v1"))));
        QVERIFY(model.updatePreset(localId, {{ QStringLiteral("prompt"), QStringLiteral("v2") }}));
        QVERIFY(model.requestServerSync(localId));
        const quint64 op = controller.operationIdFor(localId);
        QVERIFY(op > 0);

        QSignalSpy syncSpy(&controller, &PresetSyncController::syncFinished);
        QVERIFY(model.removePreset(localId)); // local target disappears mid-flight
        ApiResult ok;
        ok.ok = true;
        ok.operationId = op;
        ok.data = character(QStringLiteral("server-5"), QStringLiteral("Local"), QStringLiteral("v2"));
        finish(&api, op, ok);
        QCOMPARE(syncSpy.count(), 1);
        QCOMPARE(syncSpy.last().at(1).toBool(), false);
        QCOMPARE(model.userCount(), 0);
        QVERIFY(!model.containsPreset(QStringLiteral("server-server-5")));
        api.cancelAll();
    }

    // A successful update whose response omits the character id is still
    // reconciled against the linked preset via the job's server id.
    void updateSuccessWithoutEchoedIdStillReconciles()
    {
        resetIsolation();
        qRegisterMetaType<ApiResult>();
        ApiClient api;
        PresetModel model;
        PresetSyncController controller(&api, &model);
        const QString localId = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Local") },
                                                    { QStringLiteral("prompt"), QStringLiteral("v1") }});
        QVERIFY(!localId.isEmpty());
        QVERIFY(model.linkServerCharacter(localId, character(QStringLiteral("server-6"),
                                                             QStringLiteral("Local"), QStringLiteral("v1"))));
        QVERIFY(model.updatePreset(localId, {{ QStringLiteral("prompt"), QStringLiteral("v2") }}));
        QVERIFY(model.requestServerSync(localId));
        const quint64 op = controller.operationIdFor(localId);
        QVERIFY(op > 0);

        QSignalSpy syncSpy(&controller, &PresetSyncController::syncFinished);
        ApiResult ok;
        ok.ok = true;
        ok.operationId = op;
        ok.data = QVariantMap { // no "id" echoed back
            { QStringLiteral("name"), QStringLiteral("Local") },
            { QStringLiteral("prompt"), QStringLiteral("v2") }
        };
        finish(&api, op, ok);
        QCOMPARE(syncSpy.count(), 1);
        QCOMPARE(syncSpy.last().at(1).toBool(), true);
        const QVariantMap entry = model.presetById(localId);
        QCOMPARE(entry.value(QStringLiteral("server")).toMap().value(QStringLiteral("prompt")).toString(),
                 QStringLiteral("v2"));
        QCOMPARE(entry.value(QStringLiteral("syncState")).toString(), QStringLiteral("synced"));
        api.cancelAll();
    }

    // A refresh response without any list must not fabricate an empty snapshot
    // (which would mark every linked character missing); a response carrying an
    // "items" array is reconciled like an array response.
    void refreshResponseShapesDoNotFabricateEmptySnapshot()
    {
        resetIsolation();
        qRegisterMetaType<ApiResult>();
        ApiClient api;
        PresetModel model;
        PresetSyncController controller(&api, &model);
        const QString localId = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Local") },
                                                    { QStringLiteral("prompt"), QStringLiteral("v1") }});
        QVERIFY(!localId.isEmpty());
        QVERIFY(model.linkServerCharacter(localId, character(QStringLiteral("server-1"),
                                                             QStringLiteral("Local"), QStringLiteral("v1"))));
        QCOMPARE(model.presetById(localId).value(QStringLiteral("syncState")).toString(),
                 QStringLiteral("synced"));

        QSignalSpy refreshSpy(&controller, &PresetSyncController::refreshFinished);
        const quint64 r1 = controller.refresh();
        QVERIFY(r1 > 0);
        ApiResult emptyOk;
        emptyOk.ok = true;
        emptyOk.operationId = r1;
        finish(&api, r1, emptyOk);
        QCOMPARE(refreshSpy.count(), 1);
        QCOMPARE(refreshSpy.last().at(0).toBool(), true);
        QCOMPARE(model.presetById(localId).value(QStringLiteral("syncState")).toString(),
                 QStringLiteral("synced"));

        const quint64 r2 = controller.refresh();
        QVERIFY(r2 > 0);
        ApiResult itemsOk;
        itemsOk.ok = true;
        itemsOk.operationId = r2;
        itemsOk.data = QVariantMap {
            { QStringLiteral("items"), QVariantList { character(QStringLiteral("server-1"),
                                                                QStringLiteral("Remote"),
                                                                QStringLiteral("rv")) } }
        };
        finish(&api, r2, itemsOk);
        QCOMPARE(refreshSpy.count(), 2);
        const QVariantMap entry = model.presetById(localId);
        QCOMPARE(entry.value(QStringLiteral("name")).toString(), QStringLiteral("Remote"));
        QCOMPARE(entry.value(QStringLiteral("syncState")).toString(), QStringLiteral("synced"));
        api.cancelAll();
    }

    // retry() restores the server id recorded when the job failed, even if the
    // local link has since been removed: the retried delete still targets the
    // original server character.
    void retryRestoresFailedJobServerId()
    {
        resetIsolation();
        qRegisterMetaType<ApiResult>();
        ApiClient api;
        PresetModel model;
        PresetSyncController controller(&api, &model);
        controller.setRetryPolicy(0, 0);
        const QString localId = model.createPreset({{ QStringLiteral("name"), QStringLiteral("Local") },
                                                    { QStringLiteral("prompt"), QStringLiteral("v1") }});
        QVERIFY(!localId.isEmpty());
        QVERIFY(model.linkServerCharacter(localId, character(QStringLiteral("server-11"),
                                                             QStringLiteral("Local"),
                                                             QStringLiteral("v1"))));
        QVERIFY(model.requestServerDelete(localId));
        const quint64 deleteOp = controller.operationIdFor(localId);
        QVERIFY(deleteOp > 0);
        ApiResult fail;
        fail.operationId = deleteOp;
        fail.httpStatus = 400;
        fail.failure = ApiResult::Failure::Http;
        fail.code = QStringLiteral("bad");
        finish(&api, deleteOp, fail);
        QVERIFY(model.confirmServerCharacterDeleted(QStringLiteral("server-11")));
        QVERIFY(model.presetById(localId).value(QStringLiteral("serverId")).toString().isEmpty());

        QVERIFY(controller.retry());
        QVERIFY(controller.isPending(localId));
        const quint64 retryOp = controller.operationIdFor(localId);
        QVERIFY(retryOp > 0);
        QVERIFY(retryOp != deleteOp);
        ApiResult ok;
        ok.ok = true;
        ok.operationId = retryOp;
        finish(&api, retryOp, ok);
        QCOMPARE(controller.pending(), 0);
        api.cancelAll();
    }

    // The preset library settings must stay in the application scope (matching
    // Settings): organization-scope storage shared with other OmegaMorph builds
    // must neither be read nor written.
    void presetSettingsStayInApplicationScope()
    {
        resetIsolation();
        QSettings orgScope(QStringLiteral("OmegaMorph"));
        orgScope.setFallbacksEnabled(false);
        const QString orgFile = orgScope.fileName();
        QFile::remove(orgFile);
        orgScope.beginGroup(QStringLiteral("presetLibrary"));
        orgScope.setValue(QStringLiteral("activeTab"), QStringLiteral("builtin"));
        orgScope.endGroup();
        orgScope.sync();

        PresetModel model;
        QCOMPARE(model.activeTab(), QStringLiteral("all")); // org-scope value ignored

        model.setActiveTab(QStringLiteral("mine"));
        QVERIFY(model.persist());
        QFile orgRead(orgFile);
        QVERIFY(orgRead.open(QIODevice::ReadOnly));
        const QByteArray orgBytes = orgRead.readAll();
        orgRead.close();
        QVERIFY(orgBytes.contains("activeTab=builtin")); // untouched by the model write
        QVERIFY(!orgBytes.contains("activeTab=mine"));

        QSettings appScope(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
        appScope.setFallbacksEnabled(false);
        QCOMPARE(appScope.value(QStringLiteral("presetLibrary/activeTab")).toString(),
                 QStringLiteral("mine"));
        QFile::remove(orgFile);
    }
};

} // namespace

QTEST_GUILESS_MAIN(PresetFilterRemediationTest)
#include "preset_filter_remediation.moc"
