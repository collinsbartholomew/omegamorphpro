#include "media_controller_integration.h"

#include "core/MediaController.h"

#include <QtTest/QtTest>

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QPointer>
#include <QSemaphore>
#include <QTemporaryFile>

bool MediaControllerIntegrationTest::ensurePlayableClip()
{
    if (!m_dir.isValid())
        return false;
    m_fakePath = m_dir.filePath(QStringLiteral("input.mp4"));
    QFile file(m_fakePath);
    if (!file.open(QIODevice::WriteOnly))
        return false;
    file.write("test");
    file.close();
    return true;
}

void MediaControllerIntegrationTest::initTestCase()
{
    qRegisterMetaType<QImage>();
    QVERIFY(m_dir.isValid());
}

bool MediaControllerIntegrationTest::startFakeSession(
    DecartLiveKitSession &session, const std::shared_ptr<FakeDecartDriver> &driver)
{
    session.setDriverFactory([driver]() -> std::shared_ptr<DecartDriver> { return driver; });
    session.connectToProxy(QStringLiteral("wss://unit.test/api/v1/realtime"),
                           QStringLiteral("one-time-media-credential"),
                           QStringLiteral("lucy-2.6"), QStringLiteral("standard"),
                           QStringLiteral("intent-media"));
    if (!QTest::qWaitFor([&driver] { return driver->connectCount.load(std::memory_order_acquire) == 1; }, 5000))
        return false;
    driver->emitState(QStringLiteral("connected"));
    return QTest::qWaitFor([&session] { return session.isRunning() && session.isConnected(); }, 5000);
}

void MediaControllerIntegrationTest::cameraSelectionErrors()
{
    MediaController controller;
    QVERIFY(!controller.startCamera(QStringLiteral("missing-camera")));
    QCOMPARE(controller.errorCode(), QStringLiteral("camera_unavailable"));
    QVERIFY(!controller.switchCamera(QStringLiteral("missing-camera")));
    controller.setCurrentDeviceId(QStringLiteral("missing-camera"));
    QCOMPARE(controller.errorDomain(), MediaController::ErrorDomain::Camera);
    controller.clearError();
    QVERIFY(controller.errorCode().isEmpty());
}

void MediaControllerIntegrationTest::microphonePermissionContract()
{
    MediaController controller;
    const Qt::PermissionStatus status = controller.microphonePermission();
    QVERIFY(status == Qt::PermissionStatus::Granted || status == Qt::PermissionStatus::Denied
            || status == Qt::PermissionStatus::Undetermined);
    const QString statusText = controller.microphonePermissionStatus();
    QVERIFY(statusText == QStringLiteral("granted") || statusText == QStringLiteral("denied")
            || statusText == QStringLiteral("undetermined"));
    QCOMPARE(controller.isMicrophonePermissionGranted(), status == Qt::PermissionStatus::Granted);
    controller.requestMicrophonePermission();
    QVERIFY(controller.microphonePermission() == Qt::PermissionStatus::Granted
            || controller.microphonePermission() == Qt::PermissionStatus::Denied
            || controller.microphonePermission() == Qt::PermissionStatus::Undetermined);
    const QMetaObject &meta = MediaController::staticMetaObject;
    for (const char *property : {"microphonePermission", "microphonePermissionStatus",
                                 "microphonePermissionGranted"}) {
        QVERIFY2(meta.indexOfProperty(property) >= 0, property);
    }
    QVERIFY(meta.indexOfMethod("requestMicrophonePermission()") >= 0);

    // Revocation is also a frame-lifecycle boundary. A denied callback must not
    // leave the last camera image in the capture or preview mailboxes.
    controller.m_source = MediaController::Source::Camera;
    controller.m_cameraWanted = true;
    controller.m_pendingPermissionStart = true;
    QImage cameraImage(8, 8, QImage::Format_RGBA8888);
    cameraImage.fill(QColor(32, 64, 96));
    controller.m_captureSink->setVideoFrame(QVideoFrame(cameraImage));
    QVERIFY(controller.grabSourceFrame().isValid());
    QVERIFY(controller.m_previewSink->videoFrame().isValid());
    controller.updatePermission(Qt::PermissionStatus::Denied);
    QVERIFY(!controller.m_cameraWanted);
    QVERIFY(!controller.m_pendingPermissionStart);
    QVERIFY2(!controller.grabSourceFrame().isValid(),
             "permission revocation retained a stale capture frame");
    QVERIFY2(!controller.m_previewSink->videoFrame().isValid(),
             "permission revocation retained a stale preview frame");
}

void MediaControllerIntegrationTest::uploadExampleSelectionAndErrors()
{
    QVERIFY(ensurePlayableClip());
    QFile textFile(m_dir.filePath(QStringLiteral("input.txt")));
    QVERIFY(textFile.open(QIODevice::WriteOnly));
    textFile.write("text");
    textFile.close();

    MediaController controller;
    QVERIFY(controller.selectUpload(QUrl::fromLocalFile(m_fakePath)));
    QCOMPARE(controller.sourceType(), QStringLiteral("upload"));
    QVERIFY(controller.selectExample(QUrl::fromLocalFile(m_fakePath)));
    QCOMPARE(controller.sourceType(), QStringLiteral("example"));
    QVERIFY(!controller.selectUpload(QUrl::fromLocalFile(textFile.fileName())));
    QCOMPARE(controller.errorCode(), QStringLiteral("source_type"));
    QVERIFY(!controller.selectUpload(QUrl(QStringLiteral("https://unit.test/input.mp4"))));
    QCOMPARE(controller.errorCode(), QStringLiteral("source_scheme"));
    controller.clearSource();
    QCOMPARE(controller.source(), MediaController::Source::None);
}

void MediaControllerIntegrationTest::inspectionIsSideEffectFreeAndCapped()
{
    QVERIFY(ensurePlayableClip());
    MediaController controller;
    const QVariantMap valid = controller.inspectUpload(QUrl::fromLocalFile(m_fakePath));
    QVERIFY(valid.value(QStringLiteral("valid")).toBool());
    QCOMPARE(valid.value(QStringLiteral("bytes")).toLongLong(), 4);
    QCOMPARE(controller.source(), MediaController::Source::None);

    const QVariantMap missing = controller.inspectUpload(
        QUrl::fromLocalFile(m_dir.filePath(QStringLiteral("missing.mp4"))));
    QVERIFY(!missing.value(QStringLiteral("valid")).toBool());
    QCOMPARE(missing.value(QStringLiteral("code")).toString(), QStringLiteral("source_unreadable"));

    QFile empty(m_dir.filePath(QStringLiteral("empty.mp4")));
    QVERIFY(empty.open(QIODevice::WriteOnly));
    empty.close();
    QCOMPARE(controller.inspectUpload(QUrl::fromLocalFile(empty.fileName()))
                 .value(QStringLiteral("code")).toString(), QStringLiteral("source_empty_file"));

    QTemporaryFile oversized(m_dir.filePath(QStringLiteral("oversized-XXXXXX.mp4")));
    QVERIFY(oversized.open());
    QVERIFY(oversized.resize(500LL * 1024LL * 1024LL + 1LL));
    oversized.close();
    QCOMPARE(controller.inspectUpload(QUrl::fromLocalFile(oversized.fileName()))
                 .value(QStringLiteral("code")).toString(), QStringLiteral("source_too_large"));
    QCOMPARE(controller.source(), MediaController::Source::None);
}

void MediaControllerIntegrationTest::playbackState()
{
    const QString clip = QFileInfo(QStringLiteral(__FILE__)).absoluteDir().absoluteFilePath(
        QStringLiteral("../resources/models/about/lucy/01.mp4"));
    if (!QFileInfo::exists(clip))
        QSKIP("The local playback fixture is unavailable");

    MediaController controller;
    QVERIFY(controller.selectUpload(QUrl::fromLocalFile(clip)));
    QTRY_VERIFY_WITH_TIMEOUT(controller.duration() > 0, 5000);
    QTRY_VERIFY_WITH_TIMEOUT(controller.isPlaying(), 5000);
    controller.pause();
    QTRY_VERIFY_WITH_TIMEOUT(!controller.isPlaying(), 5000);
    controller.play();
    QTRY_VERIFY_WITH_TIMEOUT(controller.isPlaying(), 5000);
    controller.seek(0);
    controller.stop();
    QVERIFY(!controller.isPlaying());
}

void MediaControllerIntegrationTest::sinkOwnershipAndLifecycle()
{
    MediaController controller;
    FakeVideoOutput stage;
    FakeVideoOutput secondStage;
    FakeVideoOutput pip;
    FakeVideoOutput input;
    QVERIFY(controller.bindStageVideoOutput(&stage));
    QVERIFY(!controller.bindPipVideoOutput(&stage));
    QCOMPARE(controller.errorCode(), QStringLiteral("sink_in_use"));
    QVERIFY(controller.bindStageVideoOutput(&secondStage));
    QVERIFY(controller.bindPipVideoOutput(&pip));
    QVERIFY(controller.bindInputVideoOutput(&input));
    controller.unbindStageVideoOutput();
    QVERIFY(controller.bindStageVideoOutput(&secondStage));
    controller.unbindPipVideoOutput();
    controller.unbindInputVideoOutput();
    controller.unbindStageVideoOutput();
}

void MediaControllerIntegrationTest::mirrorBehavior()
{
    MediaController controller;
    QSignalSpy spy(&controller, &MediaController::mirroredChanged);
    controller.setMirrored(true);
    QVERIFY(controller.mirrored());
    controller.setMirrored(false);
    QVERIFY(!controller.mirrored());
    QCOMPARE(spy.count(), 1);
}

void MediaControllerIntegrationTest::sharedSessionAttachment()
{
    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(session, driver));
    MediaController controller;
    QVERIFY(!controller.startPeer());
    controller.setRealtimeSession(&session);
    QVERIFY(controller.startPeer(QStringLiteral("standard")));
    QCOMPARE(controller.peer(), &session);
    QTRY_VERIFY_WITH_TIMEOUT(controller.isPeerRunning(), 5000);
    QCOMPARE(controller.connectionState(), QStringLiteral("connected"));
    session.stop();
    QTRY_VERIFY_WITH_TIMEOUT(!controller.isPeerRunning(), 5000);
    controller.shutdown();
}

void MediaControllerIntegrationTest::remoteFrameFanoutAndRecordingPath()
{
    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(session, driver));
    DecartLiveKitSession replacement;
    auto replacementDriver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(replacement, replacementDriver));
    MediaController controller;
    controller.setRealtimeSession(&session);
    QVERIFY(controller.startPeer());
    FakeVideoOutput output;
    QVERIFY(controller.bindStageVideoOutput(&output));
    connect(&controller, &MediaController::recordingStartRequested, &controller,
            [&controller](const QString &path) { controller.recordingDidStart(path); });
    const QMetaObject::Connection stopConnection =
        connect(&controller, &MediaController::recordingStopRequested, &controller,
                [&controller](const QString &) { controller.recordingDidStop(); });
    const QString recordingPath = m_dir.filePath(QStringLiteral("capture.mp4"));
    QVERIFY(controller.startRecording(recordingPath));
    QVERIFY(controller.isRecording());

    QSignalSpy remoteSpy(&controller, &MediaController::remoteFrameReady);
    QSignalSpy recordingSpy(&controller, &MediaController::recordingFrameReady);
    bool auxSinkRemovedFromCallback = false;
    connect(output.videoSink(), &QVideoSink::videoFrameChanged, &controller,
            [&](const QVideoFrame &delivered) {
        if (auxSinkRemovedFromCallback || !delivered.isValid())
            return;
        auxSinkRemovedFromCallback = true;
        session.removeAuxSink(controller.stageVideoSink());
    });
    QImage frame(8, 6, QImage::Format_RGBA8888);
    frame.fill(QColor(12, 34, 56));
    driver->emitFrame(frame);
    QTRY_COMPARE_WITH_TIMEOUT(remoteSpy.count(), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(recordingSpy.count(), 1, 5000);
    QCOMPARE(output.videoSink()->videoFrame().toImage().pixelColor(0, 0), QColor(12, 34, 56));
    QVERIFY(auxSinkRemovedFromCallback);
    QVERIFY(controller.startPeer()); // restore the aux sink after the reentrant removal
    QVERIFY(controller.stopRecording(QStringLiteral("test")));
    QVERIFY(!controller.isRecording());
    QCOMPARE(controller.recordingPath(), recordingPath);

    // A recorder may acknowledge stopping asynchronously. While that old
    // recording is detaching, frames from a replacement session are displayable
    // but must never be routed into the old recorder.
    QVERIFY(controller.startRecording(recordingPath));
    QVERIFY(controller.isRecording());
    QObject::disconnect(stopConnection);
    const QMetaObject::Connection inertStopConnection =
        connect(&controller, &MediaController::recordingStopRequested, &controller,
                [](const QString &) {});
    controller.setRealtimeSession(&replacement);
    QVERIFY(controller.isRecording());
    QVERIFY(controller.startPeer());
    frame.fill(QColor(78, 90, 123));
    replacementDriver->emitFrame(frame);
    QTRY_COMPARE_WITH_TIMEOUT(remoteSpy.count(), 2, 5000);
    QCOMPARE(recordingSpy.count(), 1);
    controller.recordingDidStop();
    QVERIFY(!controller.isRecording());

    // Failure to request a stop must not weaken that isolation. Recording is
    // bound to its originating guarded session, independently of stop flags.
    QVERIFY(controller.startRecording(recordingPath));
    QVERIFY(controller.isRecording());
    QObject::disconnect(inertStopConnection);
    controller.setRealtimeSession(&session);
    QVERIFY(controller.isRecording());
    QCOMPARE(controller.errorCode(), QStringLiteral("recording_unavailable"));
    QVERIFY(controller.startPeer());
    frame.fill(QColor(101, 112, 131));
    driver->emitFrame(frame);
    QTRY_COMPARE_WITH_TIMEOUT(remoteSpy.count(), 3, 5000);
    QCOMPARE(recordingSpy.count(), 1);
    controller.recordingDidStop();
    QVERIFY(!controller.isRecording());
    controller.shutdown();
}

void MediaControllerIntegrationTest::inputFramesReachAttachedSession()
{
    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(session, driver));
    MediaController controller;
    controller.setRealtimeSession(&session);
    QVERIFY(controller.startPeer());
    controller.m_source = MediaController::Source::Example;
    QImage image(16, 12, QImage::Format_RGBA8888);
    image.fill(QColor(90, 30, 60));
    controller.onInputFrame(QVideoFrame(image));
    QTRY_VERIFY_WITH_TIMEOUT(driver->captureCount.load() > 0, 5000);
    QCOMPARE(driver->lastCaptured.pixelColor(0, 0), QColor(90, 30, 60));

    controller.addFrameConsumer();
    QSignalSpy sourceFrames(&controller, &MediaController::sourceFrameReady);
    controller.onInputFrame(QVideoFrame());
    QVERIFY(!controller.m_previewSink->videoFrame().isValid());
    QCOMPARE(sourceFrames.count(), 0);
    QTest::qWait(75);
    const int invalidCaptureCount = driver->captureCount.load();
    QTest::qWait(75);
    QCOMPARE(driver->captureCount.load(), invalidCaptureCount);
    controller.onInputFrame(QVideoFrame(image));
    QTRY_VERIFY_WITH_TIMEOUT(driver->captureCount.load() > invalidCaptureCount, 5000);
    controller.removeFrameConsumer();

    driver->emitFrame(image);
    QTRY_VERIFY_WITH_TIMEOUT(controller.m_stageSink->videoFrame().isValid(), 5000);

    // Detaching the stage must also disable input publication and clear the
    // session's repeating capture mailbox. Otherwise the shared LiveKit session
    // keeps sending the last frame after Media.stopPeer().
    controller.stopPeer();
    QVERIFY(!controller.m_stageSink->videoFrame().isValid());
    QVERIFY(!controller.m_peerCaptureEnabled);
    QTest::qWait(75); // allow an already-converting frame to finish
    const int detachedCaptureCount = driver->captureCount.load();
    image.fill(QColor(91, 31, 61));
    controller.onInputFrame(QVideoFrame(image));
    QTest::qWait(75);
    QCOMPARE(driver->captureCount.load(), detachedCaptureCount);

    QVERIFY(controller.restartPeer());
    controller.onInputFrame(QVideoFrame(image));
    QTRY_VERIFY_WITH_TIMEOUT(driver->captureCount.load() > detachedCaptureCount, 5000);
    controller.shutdown();

    DecartLiveKitSession destructiveSession;
    auto destructiveDriver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(destructiveSession, destructiveDriver));
    auto destructiveController = std::make_unique<MediaController>();
    QPointer<MediaController> guardedController(destructiveController.get());
    destructiveController->setRealtimeSession(&destructiveSession);
    QVERIFY(destructiveController->startPeer());
    destructiveController->m_source = MediaController::Source::Example;
    FakeVideoOutput pip;
    FakeVideoOutput input;
    QVERIFY(destructiveController->bindPipVideoOutput(&pip));
    QVERIFY(destructiveController->bindInputVideoOutput(&input));
    bool deleted = false;
    int validInputNotifications = 0;
    connect(pip.videoSink(), &QVideoSink::videoFrameChanged, &pip,
            [&](const QVideoFrame &frame) {
        if (!frame.isValid() || deleted)
            return;
        deleted = true;
        destructiveController.reset();
    });
    connect(input.videoSink(), &QVideoSink::videoFrameChanged, &input,
            [&validInputNotifications](const QVideoFrame &frame) {
        if (frame.isValid())
            ++validInputNotifications;
        });
    destructiveController->onInputFrame(QVideoFrame(image));
    QVERIFY(deleted);
    QVERIFY(guardedController.isNull());
    QCOMPARE(validInputNotifications, 0);
    QTest::qWait(75);
    QCOMPARE(destructiveDriver->captureCount.load(), 0);
    destructiveSession.stop();
    QTRY_COMPARE_WITH_TIMEOUT(destructiveDriver->disconnectCount.load(), 1, 5000);
}

void MediaControllerIntegrationTest::noDuplicateOwnershipAndRestart()
{
    auto *session = new DecartLiveKitSession;
    QPointer<DecartLiveKitSession> guarded(session);
    auto driver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(*session, driver));
    DecartLiveKitSession replacement;
    auto replacementDriver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(replacement, replacementDriver));
    MediaController controller;
    controller.setRealtimeSession(session);
    QVERIFY(controller.startPeer());
    QVERIFY(controller.startPeer());
    QVERIFY(controller.restartPeer());
    QCOMPARE(driver->connectCount.load(), 1);

    // Clearing a stage sink invokes external VideoOutput code. If that code
    // installs and starts a replacement session, the older detach must not
    // resume and overwrite the replacement's running/connection state.
    FakeVideoOutput output;
    QVERIFY(controller.bindStageVideoOutput(&output));
    QImage remote(8, 8, QImage::Format_RGBA8888);
    remote.fill(QColor(42, 84, 126));
    driver->emitFrame(remote);
    QTRY_VERIFY_WITH_TIMEOUT(output.videoSink()->videoFrame().isValid(), 5000);
    bool reentered = false;
    bool replacementStartAccepted = false;
    connect(output.videoSink(), &QVideoSink::videoFrameChanged, &controller,
            [&](const QVideoFrame &frame) {
        if (reentered || frame.isValid())
            return;
        reentered = true;
        controller.setRealtimeSession(&replacement);
        replacementStartAccepted = controller.startPeer();
    });
    controller.stopPeer();
    QVERIFY(reentered);
    QVERIFY(replacementStartAccepted);
    QCOMPARE(controller.peer(), &replacement);
    QVERIFY(controller.isPeerRunning());
    QCOMPARE(controller.connectionState(), QStringLiteral("connected"));

    controller.destroyPeer();
    QVERIFY(controller.peer() == nullptr);
    QVERIFY(!guarded.isNull());
    controller.shutdown();
    QVERIFY(!guarded.isNull());
    delete session;
    QVERIFY(guarded.isNull());
}

void MediaControllerIntegrationTest::recordingStateMachine()
{
    MediaController controller;
    QVERIFY(!controller.startRecording(m_dir.filePath(QStringLiteral("idle.mp4"))));
    QCOMPARE(controller.errorCode(), QStringLiteral("remote_unavailable"));

    DecartLiveKitSession session;
    auto driver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(session, driver));
    controller.setRealtimeSession(&session);
    QVERIFY(controller.startPeer());
    QVERIFY(!controller.startRecording(m_dir.filePath(QStringLiteral("unavailable.mp4"))));
    QCOMPARE(controller.errorCode(), QStringLiteral("recording_unavailable"));

    connect(&controller, &MediaController::recordingStartRequested, &controller,
            [&controller](const QString &path) { controller.recordingDidStart(path); });
    connect(&controller, &MediaController::recordingStopRequested, &controller,
            [&controller](const QString &) { controller.recordingDidStop(); });
    const QString path = m_dir.filePath(QStringLiteral("state.mp4"));
    QVERIFY(controller.startRecording(path));
    QVERIFY(!controller.startRecording(path));
    QCOMPARE(controller.errorCode(), QStringLiteral("recording_active"));
    QVERIFY(controller.stopRecording(QStringLiteral("test")));
    QVERIFY(!controller.stopRecording(QStringLiteral("test-again")));
    QVERIFY(!controller.isRecording());

    controller.m_recordingCapMs = 1;
    QVERIFY(controller.startRecording(path));
    QTRY_VERIFY_WITH_TIMEOUT(!controller.isRecording(), 5000);
    controller.m_recordingCapMs = 1000;
    QVERIFY(controller.startRecording(path));
    controller.recordingDidFail(QStringLiteral("synthetic recorder failure"));
    QVERIFY(!controller.isRecording());
    QCOMPARE(controller.errorCode(), QStringLiteral("recording_failed"));
    controller.shutdown();
}

void MediaControllerIntegrationTest::externalSessionDestructionIsSafe()
{
    auto *controller = new MediaController;
    auto *session = new DecartLiveKitSession;
    auto driver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(*session, driver));
    controller->setRealtimeSession(session);
    QVERIFY(controller->startPeer());
    delete session;
    QVERIFY(controller->peer() == nullptr);

    auto *stoppedSession = new DecartLiveKitSession;
    auto stoppedDriver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(*stoppedSession, stoppedDriver));
    controller->setRealtimeSession(stoppedSession);
    QVERIFY(controller->startPeer());
    controller->stopPeer();
    QSignalSpy peerChanges(controller, &MediaController::peerChanged);
    delete stoppedSession;
    QVERIFY(controller->peer() == nullptr);
    QCOMPARE(peerChanges.count(), 1);

    controller->shutdown();
    delete controller;

    DecartLiveKitSession recordingSession;
    auto recordingDriver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(recordingSession, recordingDriver));
    auto recordingController = std::make_unique<MediaController>();
    QPointer<MediaController> guardedRecordingController(recordingController.get());
    recordingController->setRealtimeSession(&recordingSession);
    QVERIFY(recordingController->startPeer());
    connect(recordingController.get(), &MediaController::recordingStartRequested,
            recordingController.get(), [&recordingController](const QString &path) {
        if (recordingController)
            recordingController->recordingDidStart(path);
    });
    bool deletedFromStop = false;
    QObject stopObserver;
    connect(recordingController.get(), &MediaController::recordingStopRequested, &stopObserver,
            [&recordingController, &deletedFromStop](const QString &) {
        if (deletedFromStop)
            return;
        deletedFromStop = true;
        recordingController.reset();
    });
    QVERIFY(recordingController->startRecording(m_dir.filePath(QStringLiteral("delete-on-stop.mp4"))));
    QVERIFY(recordingController->isRecording());
    recordingController->stopPeer();
    QVERIFY(deletedFromStop);
    QVERIFY(guardedRecordingController.isNull());
    recordingSession.stop();
    QTRY_COMPARE_WITH_TIMEOUT(recordingDriver->disconnectCount.load(), 1, 5000);
}

void MediaControllerIntegrationTest::shutdownIsIdempotent()
{
    auto *session = new DecartLiveKitSession;
    QPointer<DecartLiveKitSession> guarded(session);
    auto driver = std::make_shared<FakeDecartDriver>();
    QVERIFY(startFakeSession(*session, driver));
    MediaController controller;
    controller.setRealtimeSession(session);
    QVERIFY(controller.startPeer());
    connect(&controller, &MediaController::recordingStartRequested, &controller,
            [](const QString &) {});
    QSignalSpy stopRequests(&controller, &MediaController::recordingStopRequested);
    QVERIFY(controller.startRecording(m_dir.filePath(QStringLiteral("shutdown.mp4"))));
    controller.shutdown();
    controller.shutdown();
    QCOMPARE(stopRequests.count(), 1);

    // Once the shutdown stop has been acknowledged, a duplicate/late recorder
    // completion is inert; it must not recreate pending state or emit into a
    // destroyed recording pipeline.
    controller.recordingDidStop();
    const int completedStopRequests = stopRequests.count();
    controller.recordingDidStart(m_dir.filePath(QStringLiteral("late.mp4")));
    QCOMPARE(stopRequests.count(), completedStopRequests);
    QVERIFY(!controller.isRecording());

    QCOMPARE(controller.source(), MediaController::Source::None);
    QVERIFY(!controller.isPeerRunning());
    QVERIFY(controller.peer() == nullptr);
    QVERIFY(!guarded.isNull());
    delete session;

    auto blockedController = std::make_unique<MediaController>();
    QPointer<MediaController> guardedBlockedController(blockedController.get());
    QSemaphore workEntered;
    QSemaphore releaseWork;
    QSemaphore workFinished;
    blockedController->m_workPool->start([&workEntered, &releaseWork, &workFinished] {
        workEntered.release();
        releaseWork.tryAcquire(1, 5000);
        workFinished.release();
    });
    QVERIFY(workEntered.tryAcquire(1, 5000));
    QElapsedTimer elapsed;
    elapsed.start();
    blockedController->shutdown();
    QVERIFY2(elapsed.elapsed() < 1000, "blocked work stalled MediaController.shutdown()");
    blockedController.reset();
    QVERIFY2(elapsed.elapsed() < 1000, "blocked work stalled MediaController destruction");
    QVERIFY(guardedBlockedController.isNull());
    releaseWork.release();
    QVERIFY(workFinished.tryAcquire(1, 5000));
}

int main(int argc, char **argv)
{
    qputenv("QT_QPA_PLATFORM", QByteArrayLiteral("offscreen"));
    QGuiApplication app(argc, argv);
    MediaControllerIntegrationTest test;
    return QTest::qExec(&test, argc, argv);
}

#include "media_controller_integration.moc"
