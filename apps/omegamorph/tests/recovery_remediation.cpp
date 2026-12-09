#include "core/MediaController.h"
#include "core/SessionController.h"
#include "services/ApiClient.h"
#include "services/DecartLiveKitSession.h"
#include "services/RealtimeSignaling.h"
#include "loopback_api.h"

#include <QtTest/QtTest>

#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>

#include <memory>
#include <mutex>

namespace {

constexpr auto kSessionStartPath = "/api/v1/streaming/session-start";

class FakeDecartDriver final : public DecartDriver
{
public:
    void connect(const DecartConnectConfig &config,
                 const DecartDriverCallbacks &callbacks) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_configs.append(config);
            m_callbacks = callbacks;
        }
        if (callbacks.onSessionId)
            callbacks.onSessionId(QStringLiteral("runtime-session"));
        if (callbacks.onState)
            callbacks.onState(QStringLiteral("connected"));
    }

    void disconnect() override {}
    void setPrompt(const QString &, bool) override {}
    void setImage(const QString &, const QString &, bool) override {}
    void clearImage() override {}
    void captureFrame(const QImage &) override {}

    QList<DecartConnectConfig> configs() const
    {
        std::lock_guard lock(m_mutex);
        return m_configs;
    }

private:
    mutable std::mutex m_mutex;
    QList<DecartConnectConfig> m_configs;
    DecartDriverCallbacks m_callbacks;
};

struct SessionFixture
{
    SessionFixture()
        : api(QStringLiteral("secondary"))
        , signaling(QStringLiteral("secondary"), QStringLiteral("recovery-test"))
        , controller(&api, &signaling, &media)
        , fake(std::make_shared<FakeDecartDriver>())
    {
        rest.start();
        rest.responder = [](const RecordedApiRequest &) {
            // Tests complete operations explicitly after inspecting the pending
            // phase. Real network completions cannot race those assertions.
            LoopbackResponse response;
            response.delayMs = 30000;
            return response;
        };
        api.setBaseUrl(rest.baseUrl());
        api.setDeviceId(QStringLiteral("recovery-test"));
        signaling.setDriverFactory([driver = fake] { return driver; });
        controller.setAccessToken(QStringLiteral("user-jwt"));
    }

    ~SessionFixture()
    {
        controller.stopSession(QStringLiteral("test-teardown"));
        media.shutdown();
        api.cancelAll();
    }

    LoopbackApi rest;
    ApiClient api;
    RealtimeSignaling signaling;
    MediaController media;
    SessionController controller;
    std::shared_ptr<FakeDecartDriver> fake;
};

void finishIntent(SessionFixture &fixture, quint64 operationId, const QString &credential)
{
    ApiResult result;
    result.ok = true;
    result.operationId = operationId;
    result.path = QString::fromLatin1(kSessionStartPath);
    result.data = {
        {QStringLiteral("session_id"), QStringLiteral("intent-recovery")},
        {QStringLiteral("realtime_base_url"),
         QStringLiteral("ws://127.0.0.1:%1/api/v1/realtime").arg(fixture.rest.port())},
        {QStringLiteral("api_key"), credential},
        {QStringLiteral("model"), QStringLiteral("lucy-2.6")},
        {QStringLiteral("tier"), QStringLiteral("standard")}
    };
    emit fixture.api.requestFinished(operationId, result);
}

// A retryable credential-refresh failure: not terminal, not maintenance and
// not a credit condition, so the controller must stay in the same intent and
// re-arm the backoff ladder.
void failIntentWithRetryableError(SessionFixture &fixture, quint64 operationId)
{
    ApiResult result;
    result.ok = false;
    result.operationId = operationId;
    result.path = QString::fromLatin1(kSessionStartPath);
    result.httpStatus = 500;
    result.message = QStringLiteral("The credential service is warming up");
    emit fixture.api.requestFinished(operationId, result);
}

QJsonObject requestBody(const RecordedApiRequest &request)
{
    return QJsonDocument::fromJson(request.body).object();
}

class FakeMediaController final : public MediaController
{
public:
    Qt::PermissionStatus cameraStatus = Qt::PermissionStatus::Denied;
    Qt::PermissionStatus microphoneStatus = Qt::PermissionStatus::Denied;
    mutable int cameraQueries = 0;
    mutable int microphoneQueries = 0;

private:
    Qt::PermissionStatus queryPermission(const QPermission &permission) const override
    {
        if (permission.type() == QMetaType::fromType<QCameraPermission>()) {
            ++cameraQueries;
            return cameraStatus;
        }
        if (permission.type() == QMetaType::fromType<QMicrophonePermission>()) {
            ++microphoneQueries;
            return microphoneStatus;
        }
        return Qt::PermissionStatus::Undetermined;
    }
};

} // namespace

class RecoveryRemediationTest final : public QObject
{
    Q_OBJECT

private slots:
    void reconnectNowCancelsBackoffAndRotatesSameIntent()
    {
        SessionFixture fixture;
        QVERIFY(fixture.rest.port() != 0);
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
        QSignalSpy availabilitySpy(&controller, &SessionController::reconnectAvailabilityChanged);

        QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {},
                                        QStringLiteral("standard")));
        const quint64 initialOperation = controller.m_startOperation;
        QVERIFY(initialOperation != 0);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QString::fromLatin1(kSessionStartPath)),
                                  1, 2000);
        finishIntent(fixture, initialOperation, QStringLiteral("credential-one"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QCOMPARE(controller.sessionId(), QStringLiteral("intent-recovery"));
        QVERIFY(controller.canReconnectNow());

        // The first manual reconnect enters the normal backoff ladder.
        controller.reconnect();
        QCOMPARE(controller.reconnectAttempt(), 1);
        QVERIFY(controller.m_reconnectTimer.isActive());
        QVERIFY(!controller.m_startPending);
        QVERIFY(controller.canReconnectNow());

        // Activating that same pending retry must not return merely because its
        // timer is active. It starts one same-intent credential rotation now.
        const int availabilityChangesBefore = availabilitySpy.count();
        controller.reconnect();
        QVERIFY(!controller.m_reconnectTimer.isActive());
        QVERIFY(controller.m_startPending);
        QVERIFY(!controller.canReconnectNow());
        QVERIFY(availabilitySpy.count() > availabilityChangesBefore);
        const quint64 rotationOperation = controller.m_startOperation;
        QVERIFY(rotationOperation != 0);
        QVERIFY(rotationOperation != initialOperation);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QString::fromLatin1(kSessionStartPath)),
                                  2, 2000);
        const auto requests = fixture.rest.requestsFor(QString::fromLatin1(kSessionStartPath));
        QCOMPARE(requests.size(), 2);
        QVERIFY(!requestBody(requests.at(0)).contains(QStringLiteral("session_id")));
        QCOMPARE(requestBody(requests.at(1)).value(QStringLiteral("session_id")).toString(),
                 QStringLiteral("intent-recovery"));

        // Repeated clicks and a stale timer notification cannot create a second
        // rotation while the first credential request is in flight.
        controller.reconnect();
        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout",
                                  Qt::DirectConnection);
        QCOMPARE(controller.m_startOperation, rotationOperation);

        finishIntent(fixture, rotationOperation, QStringLiteral("credential-two"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
        QCOMPARE(startedSpy.count(), 1);
        QCOMPARE(controller.sessionId(), QStringLiteral("intent-recovery"));
        QCOMPARE(fixture.rest.count(QString::fromLatin1(kSessionStartPath)), 2);
        const auto configs = fixture.fake->configs();
        QCOMPARE(configs.size(), 2);
        QCOMPARE(configs.at(0).credential, QStringLiteral("credential-one"));
        QCOMPARE(configs.at(1).credential, QStringLiteral("credential-two"));
        QCOMPARE(configs.at(0).intentId, QStringLiteral("intent-recovery"));
        QCOMPARE(configs.at(1).intentId, QStringLiteral("intent-recovery"));
    }

    void credentialRotationFailuresClimbTheBackoffLadderToTerminalError()
    {
        SessionFixture fixture;
        QVERIFY(fixture.rest.port() != 0);
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        QSignalSpy availabilitySpy(&controller, &SessionController::reconnectAvailabilityChanged);

        QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {},
                                        QStringLiteral("standard")));
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QString::fromLatin1(kSessionStartPath)),
                                  1, 2000);
        finishIntent(fixture, controller.m_startOperation, QStringLiteral("credential-one"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

        // The first manual reconnect arms attempt 1 of the backoff ladder.
        controller.reconnect();
        QCOMPARE(controller.reconnectAttempt(), 1);
        QVERIFY(controller.m_reconnectTimer.isActive());
        QCOMPARE(controller.stateName(), QStringLiteral("reconnecting"));

        // Each armed retry rotates the same intent's credential once. A
        // retryable failure re-arms the next attempt without ending the intent;
        // after the final attempt the ladder terminates the session.
        const int totalAttempts = SessionController::maxReconnectAttempts();
        quint64 previousOperation = 0;
        for (int attempt = 1; attempt <= totalAttempts; ++attempt) {
            QCOMPARE(controller.reconnectAttempt(), attempt);
            QVERIFY(controller.m_reconnectTimer.isActive());
            QVERIFY(controller.canReconnectNow());
            QCOMPARE(controller.stateName(), QStringLiteral("reconnecting"));

            QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout",
                                      Qt::DirectConnection);
            QVERIFY(controller.m_startPending);
            QVERIFY(!controller.canReconnectNow());
            const quint64 rotationOperation = controller.m_startOperation;
            QVERIFY(rotationOperation != 0);
            QVERIFY(rotationOperation != previousOperation);
            previousOperation = rotationOperation;

            // The real credential request is asynchronous; wait until the
            // loopback server has recorded it before completing it.
            QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QString::fromLatin1(kSessionStartPath)),
                                      attempt + 1, 2000);
            failIntentWithRetryableError(fixture, rotationOperation);
            if (attempt < totalAttempts) {
                QVERIFY(controller.isActive());
                QVERIFY(!controller.m_startPending);
                QCOMPARE(controller.stateName(), QStringLiteral("reconnecting"));
            }
        }

        QVERIFY(!controller.isActive());
        QVERIFY(!controller.canReconnectNow());
        QCOMPARE(controller.reconnectAttempt(), 0);
        QCOMPARE(controller.stateName(), QStringLiteral("error"));
        QCOMPARE(controller.errorCode(), QStringLiteral("reconnect_failed"));
        QCOMPARE(readySpy.count(), 1);
        QCOMPARE(errorSpy.count(), 1);
        QCOMPARE(errorSpy.constFirst().at(1).toString(), QStringLiteral("reconnect_failed"));
        QVERIFY(errorSpy.constFirst().constFirst().toString()
                    .contains(QString::number(totalAttempts)));
        QCOMPARE(stoppedSpy.count(), 1);
        QVERIFY(availabilitySpy.count() >= 2 * totalAttempts);

        // Every credential rotation reused the surviving intent id; only the
        // initial creation request is allowed to omit it.
        const auto requests = fixture.rest.requestsFor(QString::fromLatin1(kSessionStartPath));
        QCOMPARE(requests.size(), 1 + totalAttempts);
        QVERIFY(!requestBody(requests.constFirst()).contains(QStringLiteral("session_id")));
        for (int index = 1; index < requests.size(); ++index) {
            QCOMPARE(requestBody(requests.at(index)).value(QStringLiteral("session_id")).toString(),
                     QStringLiteral("intent-recovery"));
        }

        // A terminated session cannot be reconnected from, and the exhausted
        // ladder does not silently start a new intent.
        controller.reconnect();
        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
        QCOMPARE(fixture.rest.count(QString::fromLatin1(kSessionStartPath)), 1 + totalAttempts);
        QCOMPARE(controller.stateName(), QStringLiteral("error"));
    }

    void stopSessionDuringBackoffCancelsPendingRotation()
    {
        SessionFixture fixture;
        QVERIFY(fixture.rest.port() != 0);
        auto &controller = fixture.controller;
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);

        QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {},
                                        QStringLiteral("standard")));
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QString::fromLatin1(kSessionStartPath)),
                                  1, 2000);
        finishIntent(fixture, controller.m_startOperation, QStringLiteral("credential-one"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QVERIFY(controller.canReconnectNow());
        controller.reconnect();
        QCOMPARE(controller.reconnectAttempt(), 1);
        QVERIFY(controller.m_reconnectTimer.isActive());

        controller.stopSession(QStringLiteral("user"));
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.canReconnectNow());
        QCOMPARE(controller.reconnectAttempt(), 0);
        QVERIFY(!controller.m_reconnectTimer.isActive());
        QVERIFY(!controller.m_startPending);
        QCOMPARE(controller.m_startOperation, quint64(0));
        QCOMPARE(controller.stateName(), QStringLiteral("idle"));
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(stoppedSpy.constFirst().constFirst().toString(), QStringLiteral("user"));

        // Neither a stale timer notification nor a manual reconnect may start
        // a credential rotation for a stopped session.
        const int requestsBefore = fixture.rest.count(QString::fromLatin1(kSessionStartPath));
        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
        controller.reconnect();
        QCOMPARE(fixture.rest.count(QString::fromLatin1(kSessionStartPath)), requestsBefore);
        QCOMPARE(controller.m_startOperation, quint64(0));
        QCOMPARE(controller.stateName(), QStringLiteral("idle"));
    }

    void suspensionDuringBackoffDefersRotationUntilResume()
    {
        SessionFixture fixture;
        QVERIFY(fixture.rest.port() != 0);
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);

        QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {},
                                        QStringLiteral("standard")));
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QString::fromLatin1(kSessionStartPath)),
                                  1, 2000);
        finishIntent(fixture, controller.m_startOperation, QStringLiteral("credential-one"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

        controller.reconnect();
        QCOMPARE(controller.reconnectAttempt(), 1);
        QVERIFY(controller.m_reconnectTimer.isActive());

        // An OS suspension stops the backoff timer, clears the pending dial
        // state and announces the paused recovery in the status line.
        controller.setApplicationState(Qt::ApplicationSuspended);
        QVERIFY(!controller.m_reconnectTimer.isActive());
        QVERIFY(!controller.canReconnectNow());
        QVERIFY(controller.statusText().contains(QStringLiteral("suspended"),
                                                 Qt::CaseInsensitive));
        QCOMPARE(controller.stateName(), QStringLiteral("reconnecting"));
        QVERIFY(!controller.m_startPending);

        // A stale timer notification while suspended must not create a
        // credential request behind the OS's back.
        const int requestsBefore = fixture.rest.count(QString::fromLatin1(kSessionStartPath));
        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
        QCOMPARE(fixture.rest.count(QString::fromLatin1(kSessionStartPath)), requestsBefore);
        QCOMPARE(controller.m_startOperation, quint64(0));

        // Resuming rotates the surviving intent immediately with fresh
        // credentials instead of restoring the consumed one.
        controller.setApplicationState(Qt::ApplicationActive);
        QVERIFY(controller.m_startPending);
        const quint64 resumeOperation = controller.m_startOperation;
        QVERIFY(resumeOperation != 0);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QString::fromLatin1(kSessionStartPath)), requestsBefore + 1, 2000);
        const auto requests = fixture.rest.requestsFor(QString::fromLatin1(kSessionStartPath));
        QCOMPARE(requestBody(requests.constLast()).value(QStringLiteral("session_id")).toString(),
                 QStringLiteral("intent-recovery"));

        finishIntent(fixture, resumeOperation, QStringLiteral("credential-resume"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
        QCOMPARE(controller.sessionId(), QStringLiteral("intent-recovery"));
        QCOMPARE(fixture.fake->configs().constLast().credential,
                 QStringLiteral("credential-resume"));
        QCOMPARE(fixture.fake->configs().constLast().intentId, QStringLiteral("intent-recovery"));
    }

    void cameraRetryRereadsCameraAndMicrophonePermissions()
    {
        FakeMediaController controller;
        controller.refreshPermissions();
        QCOMPARE(controller.cameraPermission(), Qt::PermissionStatus::Denied);
        QCOMPARE(controller.microphonePermission(), Qt::PermissionStatus::Denied);

        // Supply only enumeration metadata. The null QCameraDevice deliberately
        // stops beginCamera at camera_unavailable, proving the retry passed the
        // old cached permission gate without touching physical camera hardware.
        controller.m_deviceIds = {QStringLiteral("fake-camera")};
        controller.m_deviceNames = {QStringLiteral("Fake camera")};
        controller.m_deviceSnapshotReady = true;
        controller.m_currentDeviceId = QStringLiteral("fake-camera");
        controller.cameraStatus = Qt::PermissionStatus::Granted;
        controller.microphoneStatus = Qt::PermissionStatus::Granted;
        const int cameraQueries = controller.cameraQueries;
        const int microphoneQueries = controller.microphoneQueries;

        QVERIFY(!controller.startCamera());
        QCOMPARE(controller.cameraPermission(), Qt::PermissionStatus::Granted);
        QCOMPARE(controller.microphonePermission(), Qt::PermissionStatus::Granted);
        QCOMPARE(controller.cameraQueries, cameraQueries + 1);
        QCOMPARE(controller.microphoneQueries, microphoneQueries + 1);
        QCOMPARE(controller.errorCode(), QStringLiteral("camera_unavailable"));
        QVERIFY(controller.errorCode() != QStringLiteral("camera_permission_denied"));
        QVERIFY(controller.errorCode() != QStringLiteral("microphone_permission_denied"));
    }

    void applicationResumeRefreshesBothPermissions()
    {
        auto *app = qobject_cast<QGuiApplication *>(QCoreApplication::instance());
        QVERIFY(app);
        FakeMediaController controller;
        controller.refreshPermissions();
        QCOMPARE(controller.cameraPermission(), Qt::PermissionStatus::Denied);
        QCOMPARE(controller.microphonePermission(), Qt::PermissionStatus::Denied);
        QSignalSpy permissionSpy(&controller, &MediaController::permissionChanged);
        const int cameraQueries = controller.cameraQueries;
        const int microphoneQueries = controller.microphoneQueries;

        controller.cameraStatus = Qt::PermissionStatus::Granted;
        controller.microphoneStatus = Qt::PermissionStatus::Granted;
        emit app->applicationStateChanged(Qt::ApplicationHidden);
        QCOMPARE(controller.cameraQueries, cameraQueries);
        QCOMPARE(controller.microphoneQueries, microphoneQueries);
        QCOMPARE(permissionSpy.count(), 0);

        emit app->applicationStateChanged(Qt::ApplicationActive);
        QCOMPARE(controller.cameraQueries, cameraQueries + 1);
        QCOMPARE(controller.microphoneQueries, microphoneQueries + 1);
        QCOMPARE(controller.cameraPermission(), Qt::PermissionStatus::Granted);
        QCOMPARE(controller.microphonePermission(), Qt::PermissionStatus::Granted);
        QCOMPARE(controller.permissionStatus(), QStringLiteral("granted"));
        QCOMPARE(controller.microphonePermissionStatus(), QStringLiteral("granted"));
        QCOMPARE(permissionSpy.count(), 2);

        const QMetaObject &meta = MediaController::staticMetaObject;
        QVERIFY(meta.indexOfMethod("refreshPermissions()") >= 0);
        QVERIFY(meta.indexOfMethod("openPermissionSettings()") >= 0);
    }
};

int main(int argc, char **argv)
{
    qputenv("QT_QPA_PLATFORM", QByteArrayLiteral("offscreen"));
    QGuiApplication app(argc, argv);
    RecoveryRemediationTest test;
    return QTest::qExec(&test, argc, argv);
}

#include "recovery_remediation.moc"
