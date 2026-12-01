#include "preset_sync_integration.h"

#include "core/PresetSyncController.h"
#include "models/PresetModel.h"
#include "services/ApiClient.h"
#include "loopback_api.h"

#include <QtTest/QtTest>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkProxy>
#include <QStandardPaths>
#include <QUuid>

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

QTEST_GUILESS_MAIN(PresetSyncIntegrationTest)
#include "preset_sync_integration.moc"
