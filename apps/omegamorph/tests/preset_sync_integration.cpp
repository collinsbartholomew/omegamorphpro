#include "preset_sync_integration.h"

#include "core/PresetSyncController.h"
#include "models/PresetModel.h"
#include "services/ApiClient.h"
#include "loopback_api.h"

#include <QtTest/QtTest>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkProxy>
#include <QStandardPaths>
#include <QUuid>

#include <memory>
#include <utility>

namespace {
void isolateApplication()
{
    QStandardPaths::setTestModeEnabled(true);
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorphTest"));
    QCoreApplication::setApplicationName(QUuid::createUuid().toString(QUuid::WithoutBraces));
}

void finish(ApiClient *api, quint64 operationId, const ApiResult &result)
{
    QMetaObject::invokeMethod(api, "requestFinished", Qt::DirectConnection,
                              Q_ARG(quint64, operationId), Q_ARG(ApiResult, result));
}

QVariantMap serverCharacter(const QString &serverId, const QString &name, const QString &prompt)
{
    return {
        {QStringLiteral("id"), serverId},
        {QStringLiteral("name"), name},
        {QStringLiteral("prompt"), prompt},
    };
}

// QSaveFile must fail even for a privileged test user: the atomic target is
// temporarily replaced by a directory while the original file is retained.
class LibraryWriteBlocker final
{
public:
    explicit LibraryWriteBlocker(QString path)
        : m_path(std::move(path))
        , m_backup(m_path + QStringLiteral(".sync-audit-backup"))
    {
    }

    ~LibraryWriteBlocker() { restore(); }

    bool arm()
    {
        if (m_armed || m_path.isEmpty())
            return false;
        QFile::remove(m_backup);
        if (!QFile::rename(m_path, m_backup))
            return false;
        if (!QDir().mkdir(m_path)) {
            QFile::rename(m_backup, m_path);
            return false;
        }
        m_armed = true;
        return true;
    }

    void restore()
    {
        if (!m_armed)
            return;
        QDir().rmdir(m_path);
        QFile::rename(m_backup, m_path);
        m_armed = false;
    }

private:
    QString m_path;
    QString m_backup;
    bool m_armed = false;
};
}

void PresetSyncIntegrationTest::refresh_reconciles_characters()
{
    isolateApplication();
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    PresetModel model;
    PresetSyncController controller(&api, &model);
    QSignalSpy finishedSpy(&controller, &PresetSyncController::refreshFinished);
    const quint64 id = controller.refresh();
    QVERIFY(id > 0);
    QVERIFY(controller.refreshing());
    ApiResult result;
    result.ok = true;
    result.operationId = id;
    result.items = QVariantList{QVariantMap{{QStringLiteral("id"), QStringLiteral("server-1")},
                                            {QStringLiteral("name"), QStringLiteral("Server preset")},
                                            {QStringLiteral("prompt"), QStringLiteral("Server prompt")}}};
    finish(&api, id, result);
    QCOMPARE(finishedSpy.count(), 1);
    QCOMPARE(finishedSpy.first().first().toBool(), true);
    QVERIFY(!controller.refreshing());
    QVERIFY(model.totalCount() > 0);
    api.cancelAll();
}

void PresetSyncIntegrationTest::create_update_delete_lifecycle()
{
    isolateApplication();
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    PresetModel model;
    const QString localId = model.createPreset({{QStringLiteral("name"), QStringLiteral("Local")},
                                                {QStringLiteral("prompt"), QStringLiteral("Prompt")}});
    QVERIFY(!localId.isEmpty());
    PresetSyncController controller(&api, &model);
    QSignalSpy syncSpy(&controller, &PresetSyncController::syncFinished);
    model.requestServerSync(localId);
    QVERIFY(controller.isPending(localId));
    const quint64 createId = controller.operationIdFor(localId);
    QVERIFY(createId > 0);
    ApiResult created;
    created.ok = true;
    created.operationId = createId;
    created.data = {{QStringLiteral("id"), QStringLiteral("server-lifecycle")},
                    {QStringLiteral("name"), QStringLiteral("Local")},
                    {QStringLiteral("prompt"), QStringLiteral("Prompt")}};
    finish(&api, createId, created);
    QVERIFY(!controller.isPending(localId));
    QVERIFY(syncSpy.count() >= 1);

    const QVariantMap server = model.presetById(localId);
    const QString serverId = server.value(QStringLiteral("serverId")).toString();
    QVERIFY2(!serverId.isEmpty(), "Local preset was not linked to a server character");
    QVERIFY(model.updatePreset(localId, {{QStringLiteral("prompt"), QStringLiteral("Updated prompt")}}));
    model.requestServerSync(localId);
    const quint64 updateId = controller.operationIdFor(localId);
    QVERIFY(updateId > 0);
    ApiResult updated = created;
    updated.operationId = updateId;
    finish(&api, updateId, updated);
    model.requestServerDelete(localId);
    const quint64 deleteId = controller.operationIdFor(localId);
    QVERIFY(deleteId > 0);
    ApiResult deleted;
    deleted.ok = true;
    deleted.operationId = deleteId;
    finish(&api, deleteId, deleted);
    QVERIFY(!controller.isPending(localId));
    api.cancelAll();
}

void PresetSyncIntegrationTest::failure_retry_and_cancellation()
{
    isolateApplication();
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    PresetModel model;
    PresetSyncController controller(&api, &model);
    controller.setRetryPolicy(1, 0);
    QSignalSpy failedSpy(&controller, &PresetSyncController::refreshFinished);
    const quint64 id = controller.refresh();
    ApiResult failure;
    failure.operationId = id;
    failure.failure = ApiResult::Failure::Timeout;
    failure.code = QStringLiteral("timeout");
    failure.message = QStringLiteral("Timed out");
    failure.httpStatus = 408;
    finish(&api, id, failure);
    QVERIFY(controller.refreshing());
    QTRY_VERIFY(controller.operationIdFor(QStringLiteral("refresh")) > 0);
    const quint64 retryId = controller.operationIdFor(QStringLiteral("refresh"));
    ApiResult success;
    success.ok = true;
    success.operationId = retryId;
    success.items = {};
    finish(&api, retryId, success);
    QVERIFY(failedSpy.count() >= 1);
    QVERIFY(!controller.refreshing());

    const quint64 second = controller.refresh();
    ApiResult cancelled;
    cancelled.operationId = second;
    cancelled.cancelled = true;
    finish(&api, second, cancelled);
    QVERIFY(!controller.refreshing());
    controller.shutdown();
    controller.shutdown();
    api.cancelAll();
}

void PresetSyncIntegrationTest::wrapped_character_envelope_loopback()
{
    isolateApplication();
    qRegisterMetaType<ApiResult>();
    QNetworkProxy::setApplicationProxy(QNetworkProxy(QNetworkProxy::NoProxy));
    const QString charactersPath = QStringLiteral("/api/v1/characters/mine");
    const QString characterPath = QStringLiteral("/api/v1/characters/mine/server-wrapped-1");
    LoopbackApi server;
    QVERIFY(server.start());
    QVERIFY(server.port() != 0);
    // Wrapper-only regression: the character record exists solely under the
    // "character" key; no fields are duplicated at the response root, matching
    // the envelope ApiClient requires for character create/update.
    server.responder = [charactersPath, characterPath](const RecordedApiRequest &request) {
        LoopbackResponse response;
        QJsonObject character{{QStringLiteral("id"), QStringLiteral("server-wrapped-1")},
                              {QStringLiteral("name"), QStringLiteral("Wrapped")},
                              {QStringLiteral("prompt"), QStringLiteral("Wrapped prompt")}};
        if (request.path == charactersPath && request.method == QLatin1String("POST")) {
            response.status = 201;
            response.body = QJsonDocument(QJsonObject{{QStringLiteral("character"), character}})
                                .toJson(QJsonDocument::Compact);
            return response;
        }
        if (request.path == characterPath && request.method == QLatin1String("PUT")) {
            character.insert(QStringLiteral("prompt"), QStringLiteral("Wrapped prompt v2"));
            response.status = 200;
            response.body = QJsonDocument(QJsonObject{{QStringLiteral("character"), character}})
                                .toJson(QJsonDocument::Compact);
            return response;
        }
        response.status = 404;
        response.body = QByteArrayLiteral("{\"error\":\"not_found\"}");
        return response;
    };

    ApiClient api;
    QVERIFY(api.setBaseUrl(server.baseUrl()));
    QVERIFY(api.setDeviceId(QStringLiteral("device-1")));
    QVERIFY(api.setAppVersion(QStringLiteral("1.0.0-test")));
    api.setBearerToken(QStringLiteral("user-jwt"));
    PresetModel model;
    const QString localId = model.createPreset({{QStringLiteral("name"), QStringLiteral("Wrapped")},
                                                {QStringLiteral("prompt"), QStringLiteral("Wrapped prompt")}});
    QVERIFY(!localId.isEmpty());
    PresetSyncController controller(&api, &model);
    controller.setRetryPolicy(0, 0);
    QSignalSpy syncSpy(&controller, &PresetSyncController::syncFinished);

    QVERIFY(model.requestServerSync(localId));
    QVERIFY(controller.isPending(localId));
    QTRY_COMPARE_WITH_TIMEOUT(syncSpy.count(), 1, 5000);
    QCOMPARE(syncSpy.constFirst().at(0).toString(), localId);
    QVERIFY2(syncSpy.constFirst().at(1).toBool(), "Wrapped create response was not linked");
    QVERIFY(!controller.isPending(localId));
    QCOMPARE(model.presetById(localId).value(QStringLiteral("serverId")).toString(),
             QStringLiteral("server-wrapped-1"));
    QCOMPARE(server.count(charactersPath), 1);

    QVERIFY(model.updatePreset(localId, {{QStringLiteral("prompt"), QStringLiteral("Wrapped prompt v2")}}));
    QVERIFY(model.requestServerSync(localId));
    QTRY_COMPARE_WITH_TIMEOUT(syncSpy.count(), 2, 5000);
    QVERIFY2(syncSpy.at(1).at(1).toBool(), "Wrapped update response was not reconciled");
    QCOMPARE(model.presetById(localId).value(QStringLiteral("serverId")).toString(),
             QStringLiteral("server-wrapped-1"));
    QCOMPARE(server.count(characterPath), 1);

    // The link from the wrapped responses must survive a model reload.
    QVERIFY(model.persist());
    PresetModel reloaded;
    QVERIFY(reloaded.load());
    QVERIFY(reloaded.containsPreset(localId));
    QCOMPARE(reloaded.presetById(localId).value(QStringLiteral("serverId")).toString(),
             QStringLiteral("server-wrapped-1"));
    QCOMPARE(reloaded.presetById(localId).value(QStringLiteral("prompt")).toString(),
             QStringLiteral("Wrapped prompt v2"));

    api.cancelAll();
}

void PresetSyncIntegrationTest::persistence_failures_are_not_acknowledged()
{
    isolateApplication();
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    PresetModel model;
    const QString localId = model.createPreset({{QStringLiteral("name"), QStringLiteral("Durable")},
                                                {QStringLiteral("prompt"), QStringLiteral("v1")}});
    QVERIFY(!localId.isEmpty());
    const QString serverId = QStringLiteral("server-durable");
    QVERIFY(model.linkServerCharacter(localId, serverCharacter(serverId, QStringLiteral("Durable"),
                                                               QStringLiteral("v1"))));
    QVERIFY(model.updatePreset(localId, {{QStringLiteral("prompt"), QStringLiteral("v2")}}));

    PresetSyncController controller(&api, &model);
    controller.setRetryPolicy(0, 0);
    QSignalSpy syncSpy(&controller, &PresetSyncController::syncFinished);
    QSignalSpy refreshSpy(&controller, &PresetSyncController::refreshFinished);
    LibraryWriteBlocker blocker(model.storagePath());
    QVERIFY(blocker.arm());

    // The server accepted the update, but the confirmed server cache could not
    // be committed locally. The operation must not be acknowledged as synced.
    QVERIFY(model.requestServerSync(localId));
    const quint64 updateId = controller.operationIdFor(localId);
    QVERIFY(updateId > 0);
    ApiResult updated;
    updated.ok = true;
    updated.operationId = updateId;
    updated.data = {{QStringLiteral("character"),
                     serverCharacter(serverId, QStringLiteral("Durable"), QStringLiteral("v2"))}};
    finish(&api, updateId, updated);
    QCOMPARE(syncSpy.count(), 1);
    QCOMPARE(syncSpy.constLast().at(1).toBool(), false);
    QVERIFY(!controller.isPending(localId));
    QCOMPARE(model.presetById(localId).value(QStringLiteral("server")).toMap()
                 .value(QStringLiteral("prompt")).toString(), QStringLiteral("v1"));
    QCOMPARE(model.presetById(localId).value(QStringLiteral("prompt")).toString(),
             QStringLiteral("v2"));

    // A complete refresh has the same durability barrier: a rolled-back
    // reconciliation is a failed refresh, not a successful no-op.
    const quint64 refreshId = controller.refresh();
    QVERIFY(refreshId > 0);
    ApiResult refreshed;
    refreshed.ok = true;
    refreshed.operationId = refreshId;
    refreshed.items = {serverCharacter(serverId, QStringLiteral("Durable"), QStringLiteral("v3"))};
    finish(&api, refreshId, refreshed);
    QCOMPARE(refreshSpy.count(), 1);
    QCOMPARE(refreshSpy.constLast().constFirst().toBool(), false);
    QVERIFY(!controller.refreshing());
    QCOMPARE(model.presetById(localId).value(QStringLiteral("server")).toMap()
                 .value(QStringLiteral("prompt")).toString(), QStringLiteral("v1"));

    // A confirmed remote delete still requires the local unlink to be durable.
    QVERIFY(model.requestServerDelete(localId));
    const quint64 deleteId = controller.operationIdFor(localId);
    QVERIFY(deleteId > 0);
    ApiResult deleted;
    deleted.ok = true;
    deleted.operationId = deleteId;
    finish(&api, deleteId, deleted);
    QCOMPARE(syncSpy.count(), 2);
    QCOMPARE(syncSpy.constLast().at(1).toBool(), false);
    QCOMPARE(model.presetById(localId).value(QStringLiteral("serverId")).toString(), serverId);
    blocker.restore();
    api.cancelAll();
}

void PresetSyncIntegrationTest::mismatched_update_response_cannot_mutate_another_preset()
{
    isolateApplication();
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    PresetModel model;
    const QString first = model.createPreset({{QStringLiteral("name"), QStringLiteral("First")},
                                              {QStringLiteral("prompt"), QStringLiteral("first-v1")}});
    const QString second = model.createPreset({{QStringLiteral("name"), QStringLiteral("Second")},
                                               {QStringLiteral("prompt"), QStringLiteral("second-v1")}});
    QVERIFY(!first.isEmpty());
    QVERIFY(!second.isEmpty());
    QVERIFY(model.linkServerCharacter(first, serverCharacter(QStringLiteral("server-first"),
                                                              QStringLiteral("First"),
                                                              QStringLiteral("first-v1"))));
    QVERIFY(model.linkServerCharacter(second, serverCharacter(QStringLiteral("server-second"),
                                                               QStringLiteral("Second"),
                                                               QStringLiteral("second-v1"))));
    QVERIFY(model.updatePreset(first, {{QStringLiteral("prompt"), QStringLiteral("first-v2")}}));
    const QVariantMap secondBefore = model.presetById(second);

    PresetSyncController controller(&api, &model);
    controller.setRetryPolicy(0, 0);
    QSignalSpy syncSpy(&controller, &PresetSyncController::syncFinished);
    QVERIFY(model.requestServerSync(first));
    const quint64 operationId = controller.operationIdFor(first);
    QVERIFY(operationId > 0);
    ApiResult wrongRecord;
    wrongRecord.ok = true;
    wrongRecord.operationId = operationId;
    wrongRecord.data = {{QStringLiteral("character"),
                         serverCharacter(QStringLiteral("server-second"), QStringLiteral("Second"),
                                         QStringLiteral("wrongly-overwritten"))}};
    finish(&api, operationId, wrongRecord);

    QCOMPARE(syncSpy.count(), 1);
    QCOMPARE(syncSpy.constFirst().at(1).toBool(), false);
    QCOMPARE(model.presetById(second), secondBefore);
    QCOMPARE(model.presetById(first).value(QStringLiteral("server")).toMap()
                 .value(QStringLiteral("prompt")).toString(), QStringLiteral("first-v1"));
    QCOMPARE(model.userCount(), 2);
    api.cancelAll();
}

void PresetSyncIntegrationTest::model_and_api_destruction_cancel_jobs()
{
    isolateApplication();
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    auto model = std::make_unique<PresetModel>();
    const QString localId = model->createPreset({{QStringLiteral("name"), QStringLiteral("Owned")},
                                                 {QStringLiteral("prompt"), QStringLiteral("Prompt")}});
    QVERIFY(!localId.isEmpty());
    PresetSyncController controller(&api, model.get());
    QVERIFY(model->requestServerSync(localId));
    const quint64 createId = controller.operationIdFor(localId);
    QVERIFY(createId > 0);

    model.reset();
    QCOMPARE(controller.pending(), 0);
    ApiResult late;
    late.ok = true;
    late.operationId = createId;
    late.data = {{QStringLiteral("character"),
                  serverCharacter(QStringLiteral("server-late"), QStringLiteral("Owned"),
                                  QStringLiteral("Prompt"))}};
    finish(&api, createId, late);
    QCOMPARE(controller.pending(), 0);

    PresetModel liveModel;
    auto ownedApi = std::make_unique<ApiClient>();
    PresetSyncController apiOwnerObserver(ownedApi.get(), &liveModel);
    QVERIFY(apiOwnerObserver.refresh() > 0);
    ownedApi.reset();
    QCOMPARE(apiOwnerObserver.pending(), 0);
    QVERIFY(!apiOwnerObserver.refreshing());
    QCOMPARE(apiOwnerObserver.refresh(), quint64(0));
    api.cancelAll();
}

void PresetSyncIntegrationTest::retry_preserves_server_id_and_bounded_attempts()
{
    isolateApplication();
    qRegisterMetaType<ApiResult>();
    QNetworkProxy::setApplicationProxy(QNetworkProxy(QNetworkProxy::NoProxy));
    const QString updatePath = QStringLiteral("/api/v1/characters/mine/server-retry");
    LoopbackApi server;
    QVERIFY(server.start());
    server.responder = [updatePath](const RecordedApiRequest &request) {
        LoopbackResponse response;
        if (request.path == updatePath && request.method == QLatin1String("PUT")) {
            // The request count is captured below by the server itself; the
            // first three responses drive two automatic retries plus failure.
            static int attempts = 0;
            ++attempts;
            if (attempts <= 3) {
                response.status = 503;
                response.body = QByteArrayLiteral("{\"error\":\"retry\"}");
            } else {
                response.body = QJsonDocument(QJsonObject{
                    {QStringLiteral("character"), QJsonObject{
                        {QStringLiteral("id"), QStringLiteral("server-retry")},
                        {QStringLiteral("name"), QStringLiteral("Retry")},
                        {QStringLiteral("prompt"), QStringLiteral("v2")},
                    }}}).toJson(QJsonDocument::Compact);
            }
            return response;
        }
        if (request.path == updatePath && request.method == QLatin1String("DELETE")) {
            static int attempts = 0;
            ++attempts;
            if (attempts <= 2) {
                response.status = 503;
                response.body = QByteArrayLiteral("{\"error\":\"retry\"}");
            } else {
                response.status = 204;
                response.body.clear();
            }
            return response;
        }
        response.status = 404;
        response.body = QByteArrayLiteral("{\"error\":\"not_found\"}");
        return response;
    };

    ApiClient api;
    QVERIFY(api.setBaseUrl(server.baseUrl()));
    QVERIFY(api.setDeviceId(QStringLiteral("device-retry")));
    QVERIFY(api.setAppVersion(QStringLiteral("1.0.0-test")));
    api.setBearerToken(QStringLiteral("user-jwt"));
    PresetModel model;
    const QString localId = model.createPreset({{QStringLiteral("name"), QStringLiteral("Retry")},
                                                {QStringLiteral("prompt"), QStringLiteral("v1")}});
    QVERIFY(!localId.isEmpty());
    QVERIFY(model.linkServerCharacter(localId,
                                      serverCharacter(QStringLiteral("server-retry"),
                                                      QStringLiteral("Retry"), QStringLiteral("v1"))));
    QVERIFY(model.updatePreset(localId, {{QStringLiteral("prompt"), QStringLiteral("v2")}}));
    PresetSyncController controller(&api, &model);
    controller.setRetryPolicy(2, 0);
    QSignalSpy syncSpy(&controller, &PresetSyncController::syncFinished);

    QVERIFY(model.requestServerSync(localId));
    QTRY_COMPARE_WITH_TIMEOUT(syncSpy.count(), 1, 5000);
    QCOMPARE(syncSpy.constFirst().at(1).toBool(), false);
    QCOMPARE(server.requestsFor(updatePath).size(), 3);
    QCOMPARE(model.presetById(localId).value(QStringLiteral("serverId")).toString(),
             QStringLiteral("server-retry"));

    QVERIFY(controller.retry());
    QTRY_COMPARE_WITH_TIMEOUT(syncSpy.count(), 2, 5000);
    QCOMPARE(syncSpy.at(1).at(1).toBool(), true);
    QCOMPARE(server.requestsFor(updatePath).size(), 4);
    QCOMPARE(model.presetById(localId).value(QStringLiteral("serverId")).toString(),
             QStringLiteral("server-retry"));

    controller.setRetryPolicy(1, 0);
    QVERIFY(model.requestServerDelete(localId));
    QTRY_COMPARE_WITH_TIMEOUT(syncSpy.count(), 3, 5000);
    QCOMPARE(syncSpy.at(2).at(1).toBool(), false);
    QCOMPARE(server.requestsFor(updatePath).size(), 6);
    QCOMPARE(model.presetById(localId).value(QStringLiteral("serverId")).toString(),
             QStringLiteral("server-retry"));

    QVERIFY(controller.retry());
    QTRY_COMPARE_WITH_TIMEOUT(syncSpy.count(), 4, 5000);
    QCOMPARE(syncSpy.at(3).at(1).toBool(), true);
    QCOMPARE(server.requestsFor(updatePath).size(), 7);
    QVERIFY(model.presetById(localId).value(QStringLiteral("serverId")).toString().isEmpty());
    api.cancelAll();
}

QTEST_GUILESS_MAIN(PresetSyncIntegrationTest)
