#include "MediaController.h"
#include "services/DecartLiveKitSession.h"

#include <QCamera>
#include <QCameraDevice>
#include <QCoreApplication>
#include <QDateTime>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QMediaCaptureSession>
#include <QMediaDevices>
#include <QMediaFormat>
#include <QMediaPlayer>
#include <QMediaRecorder>
#include <QMetaObject>
#include <QMimeDatabase>
#include <QStandardPaths>
#include <QTemporaryFile>
#include <QTimer>
#include <QVideoFrameInput>
#include <QVideoSink>
#include <QtCore/qpermissions.h>

#if defined(Q_OS_ANDROID)
#include <QJniEnvironment>
#include <QJniObject>
#include <QNativeInterface>
#endif

#include <chrono>
#include <cmath>
#include <limits>
#include <utility>

class MediaControllerCacheFile
{
public:
    explicit MediaControllerCacheFile(QString path)
        : m_path(std::move(path))
    {
    }

    ~MediaControllerCacheFile()
    {
        if (!m_path.isEmpty())
            QFile::remove(m_path);
    }

    MediaControllerCacheFile(const MediaControllerCacheFile &) = delete;
    MediaControllerCacheFile &operator=(const MediaControllerCacheFile &) = delete;

    void release()
    {
        m_path.clear();
    }

private:
    QString m_path;
};

namespace {
QVideoSink *outputVideoSink(QObject *output)
{
    return output ? output->property("videoSink").value<QVideoSink *>() : nullptr;
}

bool requiresMicrophonePermission()
{
#if defined(Q_OS_ANDROID) || defined(Q_OS_IOS)
    return true;
#else
    return false;
#endif
}

QCameraFormat preferredCameraFormat(const QCameraDevice &device)
{
    QCameraFormat bestFormat;
    double bestScore = -std::numeric_limits<double>::max();
    const auto formats = device.videoFormats();
    for (const QCameraFormat &format : formats) {
        const QSize resolution = format.resolution();
        if (resolution.isEmpty())
            continue;
        const double fps = format.maxFrameRate();
        const double aspect = static_cast<double>(resolution.width()) / resolution.height();
        const double score =
            -std::abs(static_cast<double>(resolution.width() * resolution.height())
                      - 1280.0 * 720.0) / 1000.0
            - std::abs(aspect - 16.0 / 9.0) * 500.0
            - std::abs(fps - 30.0) * 5.0;
        if (score > bestScore) {
            bestScore = score;
            bestFormat = format;
        }
    }
    return bestFormat;
}

struct DeviceEnumerationResult {
    QList<QCameraDevice> inputs;
    QCameraDevice defaultInput;
    QHash<QString, QCameraFormat> formats;
};

DeviceEnumerationResult enumerateVideoInputs()
{
    DeviceEnumerationResult result;
    result.inputs = QMediaDevices::videoInputs();
    result.defaultInput = QMediaDevices::defaultVideoInput();
    for (const QCameraDevice &device : result.inputs) {
        const QString id = QString::fromUtf8(device.id());
        const QCameraFormat format = preferredCameraFormat(device);
        if (!format.resolution().isEmpty())
            result.formats.insert(id, format);
    }
    return result;
}

struct SourceResolutionResult {
    bool valid = false;
    QUrl url;
    QString path;
    QString code;
    QString message;
    std::shared_ptr<MediaControllerCacheFile> cacheFile;
};
} // namespace

// Records the generated remote video, not the camera/input preview. Qt owns the
// encoder thread; this class keeps producer delivery bounded to one latest-wins
// mailbox and exposes only finalized MP4 files through MediaController.

// Fixed recording grid: the recorder runs at 30 fps and every submitted frame
// is stamped on that grid (frame N owns [N * period, (N + 1) * period) in
// microseconds). Wall-clock stamps made the stream variable-rate, which forces
// Qt's frame-rate adapter to re-time the input frames; the deterministic grid
// keeps input timestamps monotonic and gives every frame a positive duration.
constexpr qreal kRecordingFrameRate = 30.0;
constexpr qint64 kRecordingFramePeriodUs = 1'000'000 / 30; // Qt's 30 fps slot

class MediaControllerRecordingWriter : public QObject
{
public:
    using TextCallback = std::function<void(const QString &)>;

    explicit MediaControllerRecordingWriter(QObject *parent = nullptr)
        : QObject(parent)
    {
        m_captureSession = new QMediaCaptureSession(this);
        m_frameInput = new QVideoFrameInput(this);
        m_recorder = new QMediaRecorder(this);
        m_captureSession->setVideoFrameInput(m_frameInput);
        m_captureSession->setRecorder(m_recorder);
        connect(m_frameInput, &QVideoFrameInput::readyToSendVideoFrame,
                this, [this]() { flushPendingFrame(); });
        connect(m_recorder, &QMediaRecorder::recorderStateChanged,
                this, [this](QMediaRecorder::RecorderState state) { onRecorderState(state); });
        connect(m_recorder, &QMediaRecorder::errorOccurred, this,
                [this](QMediaRecorder::Error, const QString &message) { fail(message); });
        if (auto *controller = qobject_cast<MediaController *>(parent)) {
            connect(controller, &MediaController::recordingFrameReady, this,
                    [this](const QImage &image) { appendFrame(image); });
        }
    }

    ~MediaControllerRecordingWriter() override
    {
        m_onStarted = {};
        m_onStopped = {};
        m_onFailed = {};
        m_pendingFrame.reset();
        disconnect(m_recorder, nullptr, this, nullptr);
        if (m_recorder->recorderState() != QMediaRecorder::StoppedState)
            m_recorder->stop();
    }

    void setCallbacks(TextCallback started, TextCallback stopped, TextCallback failed)
    {
        m_onStarted = std::move(started);
        m_onStopped = std::move(stopped);
        m_onFailed = std::move(failed);
    }

    bool start(const QString &requestedPath, QString &code, QString &message)
    {
        QString path = requestedPath;
        if (path.startsWith(QLatin1String("file:"), Qt::CaseInsensitive)) {
            const QUrl url(path);
            if (!url.isValid() || !url.isLocalFile()) {
                code = QStringLiteral("recording_path");
                message = MediaController::tr("THE RECORDING LOCATION MUST BE A LOCAL FILE");
                return false;
            }
            path = url.toLocalFile();
        } else if (path.contains(QLatin1String("://"))) {
            code = QStringLiteral("recording_path");
            message = MediaController::tr("THE RECORDING LOCATION MUST BE A LOCAL FILE");
            return false;
        }

        if (path.isEmpty()) {
            QString directory = QStandardPaths::writableLocation(QStandardPaths::MoviesLocation);
            if (directory.isEmpty())
                directory = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
            if (directory.isEmpty() || !QDir().mkpath(directory)) {
                code = QStringLiteral("recording_path");
                message = MediaController::tr("NO WRITABLE MOVIE FOLDER IS AVAILABLE");
                return false;
            }
            const QString base = QDir(directory).absoluteFilePath(
                QStringLiteral("OmegaMorph-%1").arg(
                    QDateTime::currentDateTimeUtc().toString(QStringLiteral("yyyyMMdd-hhmmss-zzz"))));
            path = base + QStringLiteral(".mp4");
            for (int suffix = 1; QFileInfo::exists(path) && suffix < 1000; ++suffix)
                path = QStringLiteral("%1-%2.mp4").arg(base).arg(suffix);
        }
        if (QFileInfo(path).suffix().compare(QStringLiteral("mp4"), Qt::CaseInsensitive) != 0) {
            code = QStringLiteral("recording_path");
            message = MediaController::tr("THE RECORDING OUTPUT MUST BE AN MP4 FILE");
            return false;
        }

        const QFileInfo outputInfo(path);
        m_finalPath = QDir::cleanPath(outputInfo.absoluteFilePath());
        if ((outputInfo.exists() && outputInfo.isDir()) || !outputInfo.absoluteDir().exists()) {
            code = QStringLiteral("recording_path");
            message = MediaController::tr("THE RECORDING FOLDER IS NOT WRITABLE");
            return false;
        }

        QTemporaryFile reservation(m_finalPath + QStringLiteral(".part-XXXXXX"));
        reservation.setAutoRemove(false);
        if (!reservation.open()) {
            code = QStringLiteral("recording_path");
            message = MediaController::tr("THE RECORDING FOLDER IS NOT WRITABLE");
            return false;
        }
        m_workingPath = reservation.fileName();
        reservation.close();
        if (!QFile::remove(m_workingPath)) {
            code = QStringLiteral("recording_path");
            message = MediaController::tr("THE TEMPORARY RECORDING COULD NOT BE CREATED");
            return false;
        }

        if (!m_recorder->isAvailable()) {
            code = QStringLiteral("recording_unavailable");
            message = MediaController::tr("NO VIDEO RECORDER IS AVAILABLE");
            return false;
        }

        QMediaFormat format(QMediaFormat::MPEG4);
        // MPEG-4 Part 2 encodes without B-frames by default. With H.264/libx264
        // (bframes=3) Qt 6.12 estimates each output packet's duration from the
        // previous output packet's pts, so B-frame-reordered packets carried
        // negative durations and the muxer logged "Packet with invalid
        // duration" warnings; Qt exposes no max_b_frames/encoder-option knob.
        format.setVideoCodec(QMediaFormat::VideoCodec::MPEG4);
        m_recorder->setMediaFormat(format);
        m_recorder->setEncodingMode(QMediaRecorder::ConstantQualityEncoding);
        m_recorder->setQuality(QMediaRecorder::HighQuality);
        m_recorder->setVideoFrameRate(kRecordingFrameRate);
        m_recorder->setOutputLocation(QUrl::fromLocalFile(m_workingPath));
        m_active = true;
        m_acceptingFrames = true;
        m_frameCounter = 0;
        m_recorder->record();
        return true;
    }

    void appendFrame(const QImage &image)
    {
        if (!m_active || !m_acceptingFrames || image.isNull())
            return;

        QVideoFrame frame(image);
        frame.setStreamFrameRate(kRecordingFrameRate);
        const qint64 startUs = m_frameCounter * kRecordingFramePeriodUs;
        frame.setStartTime(startUs);
        frame.setEndTime(startUs + kRecordingFramePeriodUs);
        ++m_frameCounter;
        m_pendingFrame = std::move(frame);
        flushPendingFrame();
    }

    void stop()
    {
        if (!m_active)
            return;
        m_stopRequested = true;
        m_acceptingFrames = false;
        m_pendingFrame.reset();
        QPointer<MediaControllerRecordingWriter> self(this);
        if (m_recorder->error() != QMediaRecorder::NoError) {
            fail(m_recorder->errorString());
            return;
        }
        if (m_recorder->recorderState() == QMediaRecorder::StoppedState)
            finish();
        else
            m_recorder->stop();
        if (self && m_active && m_recorder->error() != QMediaRecorder::NoError)
            fail(m_recorder->errorString());
    }

private:
    void flushPendingFrame()
    {
        if (m_flushingFrame || !m_active || !m_acceptingFrames || !m_pendingFrame)
            return;
        m_flushingFrame = true;
        QVideoFrame candidate = std::move(*m_pendingFrame);
        m_pendingFrame.reset();
        if (m_frameInput->sendVideoFrame(candidate))
            ++m_framesSubmitted;
        else
            m_pendingFrame = std::move(candidate);
        m_flushingFrame = false;
    }

    void onRecorderState(QMediaRecorder::RecorderState state)
    {
        if (!m_active)
            return;
        if (state == QMediaRecorder::RecordingState && !m_stopRequested && !m_failed) {
            if (!m_startedNotified) {
                m_startedNotified = true;
                if (m_onStarted)
                    m_onStarted(m_finalPath);
            }
            return;
        }
        if (state == QMediaRecorder::StoppedState)
            finish();
    }

    void fail(const QString &message)
    {
        if (!m_active || m_failed)
            return;
        m_failed = true;
        m_acceptingFrames = false;
        m_pendingFrame.reset();
        m_failureMessage = message.isEmpty() ? MediaController::tr("THE VIDEO ENCODER FAILED") : message;
        QPointer<MediaControllerRecordingWriter> self(this);
        notifyFailure();
        if (!self)
            return;
        if (m_recorder->recorderState() == QMediaRecorder::StoppedState)
            finish();
        else
            m_recorder->stop();
    }

    void notifyFailure()
    {
        if (m_failureNotified)
            return;
        m_failureNotified = true;
        if (m_onFailed)
            m_onFailed(m_failureMessage);
    }

    void finish()
    {
        if (!m_active)
            return;
        m_active = false;
        m_acceptingFrames = false;
        m_pendingFrame.reset();

        if (!m_failed && m_framesSubmitted == 0) {
            m_failed = true;
            m_failureMessage = MediaController::tr("NO VIDEO FRAMES WERE RECORDED");
        }
        if (!m_failed && (!QFileInfo::exists(m_workingPath) || QFileInfo(m_workingPath).size() == 0)) {
            m_failed = true;
            m_failureMessage = MediaController::tr("THE ENCODER DID NOT CREATE A RECORDING");
        }
        if (!m_failed && QFileInfo::exists(m_finalPath) && !QFile::remove(m_finalPath)) {
            m_failed = true;
            m_failureMessage = MediaController::tr("THE PREVIOUS RECORDING COULD NOT BE REPLACED");
        }
        if (!m_failed && !QFile::rename(m_workingPath, m_finalPath)) {
            m_failed = true;
            m_failureMessage = MediaController::tr("THE RECORDING COULD NOT BE FINALIZED");
        }

        if (m_failed) {
            if (!m_workingPath.isEmpty())
                QFile::remove(m_workingPath);
            notifyFailure();
            return;
        }
        if (m_onStopped)
            m_onStopped(m_finalPath);
    }

    QMediaCaptureSession *m_captureSession = nullptr;
    QVideoFrameInput *m_frameInput = nullptr;
    QMediaRecorder *m_recorder = nullptr;
    std::optional<QVideoFrame> m_pendingFrame;
    TextCallback m_onStarted;
    TextCallback m_onStopped;
    TextCallback m_onFailed;
    QString m_finalPath;
    QString m_workingPath;
    QString m_failureMessage;
    qint64 m_frameCounter = 0;
    quint64 m_framesSubmitted = 0;
    bool m_active = false;
    bool m_acceptingFrames = false;
    bool m_stopRequested = false;
    bool m_startedNotified = false;
    bool m_flushingFrame = false;
    bool m_failed = false;
    bool m_failureNotified = false;
};

namespace {
// Each controller owns a work pool that is intentionally never destroyed:
// deleting a QThreadPool races with its idle worker threads parked on the
// pool's internal wait condition, and the pool must not be shared between
// controllers either, because detached runnables outlive their owner. Workers
// observe the per-controller cancellation state and QPointer guards, then
// park and expire on their own (30 s). One process-lifetime pool: a
// per-controller pool whose worker threads expire while a task is still queued
// strands that task's queue node at process exit, and destroying a pool races
// with its idle workers. Workers stay warm across controllers, so queued work
// is always consumed. Queued work is dropped at shutdown; a running platform
// probe completes on its own and never blocks the GUI thread.
QThreadPool *sharedMediaWorkPool()
{
    static QThreadPool *pool = [] {
        QThreadPool *created = new QThreadPool;
        // At most one device probe and one content copy run concurrently.
        created->setMaxThreadCount(2);
        created->setExpiryTimeout(30000);
        return created;
    }();
    return pool;
}
}

MediaController::MediaController(QObject *parent)
    : QObject(parent)
    , m_workPool(sharedMediaWorkPool(), [](QThreadPool *) { /* pool outlives every controller */ })
{
    m_captureSink = new QVideoSink(this);
    m_stageSink = new QVideoSink(this);
    m_previewSink = new QVideoSink(this);
    m_captureSession = new QMediaCaptureSession(this);
    m_captureSession->setVideoSink(m_captureSink);
    connect(m_captureSink, &QVideoSink::videoFrameChanged,
            this, &MediaController::onInputFrame);
    connect(m_stageSink, &QVideoSink::videoFrameChanged, this,
            [this](const QVideoFrame &frame) {
        if (m_stageOutputSink)
            m_stageOutputSink->setVideoFrame(frame);
    });
    connect(m_previewSink, &QVideoSink::videoFrameChanged, this,
            [this](const QVideoFrame &frame) {
        QPointer<MediaController> self(this);
        QPointer<QVideoSink> pip = m_pipOutputSink;
        if (pip)
            pip->setVideoFrame(frame);
        if (!self)
            return;
        QPointer<QVideoSink> input = m_inputOutputSink;
        if (input)
            input->setVideoFrame(frame);
    });
    m_mediaDevices = new QMediaDevices(this);
    connect(m_mediaDevices, &QMediaDevices::videoInputsChanged,
            this, &MediaController::refreshDevices);
    m_cameraPermission = queryPermission(QCameraPermission{});
    m_microphonePermission = queryPermission(QMicrophonePermission{});
    if (auto *app = qobject_cast<QGuiApplication *>(QCoreApplication::instance())) {
        connect(app, &QGuiApplication::applicationStateChanged, this,
                [this](Qt::ApplicationState state) {
            if (state == Qt::ApplicationActive)
                refreshPermissions();
        });
    }
    refreshDevices();
}

MediaController::~MediaController()
{
    shutdown();
    // shutdown() can return early when a reentrant callback deletes this
    // object, which would strand a queued task's self-reference and leak it.
    // The destructor always has the last word, so release the tasks here too.
    releasePooledTasks();
}

DecartLiveKitSession *MediaController::peer() const
{
    return m_peer;
}

QString MediaController::sourceType() const
{
    switch (m_source) {
    case Source::None:
        return QStringLiteral("none");
    case Source::Camera:
        return QStringLiteral("camera");
    case Source::Upload:
        return QStringLiteral("upload");
    case Source::Example:
        return QStringLiteral("example");
    }
    return QStringLiteral("none");
}

QString MediaController::currentDeviceName() const
{
    const int index = m_deviceIds.indexOf(m_currentDeviceId);
    return index >= 0 ? m_deviceNames.value(index) : QString();
}

Qt::PermissionStatus MediaController::queryPermission(const QPermission &permission) const
{
    auto *app = QCoreApplication::instance();
    return app ? app->checkPermission(permission) : Qt::PermissionStatus::Denied;
}

QString MediaController::permissionStatus() const
{
    switch (m_cameraPermission) {
    case Qt::PermissionStatus::Granted:
        return QStringLiteral("granted");
    case Qt::PermissionStatus::Denied:
        return QStringLiteral("denied");
    case Qt::PermissionStatus::Undetermined:
        return QStringLiteral("undetermined");
    }
    return QStringLiteral("undetermined");
}

QString MediaController::microphonePermissionStatus() const
{
    switch (m_microphonePermission) {
    case Qt::PermissionStatus::Granted:
        return QStringLiteral("granted");
    case Qt::PermissionStatus::Denied:
        return QStringLiteral("denied");
    case Qt::PermissionStatus::Undetermined:
        return QStringLiteral("undetermined");
    }
    return QStringLiteral("undetermined");
}

QString MediaController::deviceIdAt(int index) const
{
    return m_deviceIds.value(index);
}

QString MediaController::deviceNameAt(int index) const
{
    return m_deviceNames.value(index);
}

void MediaController::refreshDevices()
{
    if (m_shuttingDown)
        return;

    // Hotplug signals can arrive in bursts. Keep one probe in flight and one
    // latest-wins request rather than queuing a blocking probe for each signal.
    m_deviceRefreshQueued = true;
    ++m_deviceGeneration;
    if (!m_deviceTaskActive)
        startDeviceRefresh();
}

void MediaController::startDeviceRefresh()
{
    if (m_shuttingDown || m_deviceTaskActive || !m_deviceRefreshQueued)
        return;

    m_deviceRefreshQueued = false;
    m_deviceTaskActive = true;
    const quint64 generation = m_deviceGeneration;
    const auto state = m_asyncWorkState;
    QPointer<MediaController> guard(this);
    startPooledTask([guard, state, generation]() {
        DeviceEnumerationResult result;
        if (!state->stopping.load(std::memory_order_acquire))
            result = enumerateVideoInputs();
        QMetaObject::invokeMethod(guard,
            [guard, generation, result = std::move(result)]() mutable {
                if (!guard)
                    return;
                guard->m_deviceTaskActive = false;
                if (!guard->m_shuttingDown && generation == guard->m_deviceGeneration) {
                    guard->applyDeviceInputs(result.inputs, result.defaultInput, result.formats);
                }
                if (!guard->m_shuttingDown && guard->m_deviceRefreshQueued)
                    guard->startDeviceRefresh();
            }, Qt::QueuedConnection);
    });
}

std::shared_ptr<PooledTask> MediaController::startPooledTask(std::function<void()> work)
{
    auto task = std::make_shared<PooledTask>();
    task->work = std::move(work);
    // Self-own while executing: run() takes the reference out so an early
    // release by the controller (or shutdown) cannot free the task mid-run.
    task->m_running = task;
    PooledTask *raw = task.get();
    raw->setAutoDelete(false);
    m_workPool->start(raw);
    m_pooledTasks.push_back(std::move(task));
    return m_pooledTasks.back();
}

void MediaController::releasePooledTasks()
{
    if (!m_workPool)
        return;
    for (const auto &task : m_pooledTasks) {
        // A task the pool never started keeps its self-reference alive
        // (only run() releases it), so a queued-but-unexecuted task would
        // leak. tryTake() atomically removes only not-yet-started work and
        // guarantees run() will never see it; a started task is left to
        // release itself at the end of run().
        if (task && m_workPool->tryTake(task.get()))
            task->m_running.reset();
    }
    m_workPool->clear();
    // The pool never deletes its tasks; drop our references only after
    // clear() so a queued task is destroyed here and a running one frees
    // itself at the end of run().
    m_pooledTasks.clear();
    m_workPool.reset();
}

void MediaController::applyDeviceInputs(
    const QList<QCameraDevice> &inputs, const QCameraDevice &defaultInput,
    const QHash<QString, QCameraFormat> &formats)
{
    QStringList ids;
    QStringList names;
    QVariantList cameras;
    for (const QCameraDevice &device : inputs) {
        const QString id = QString::fromUtf8(device.id());
        const QString name = device.description().isEmpty()
            ? tr("CAMERA %1").arg(names.size() + 1)
            : device.description();
        ids.append(id);
        names.append(name);
        cameras.append(QVariantMap{
            {QStringLiteral("id"), id},
            {QStringLiteral("name"), name}
        });
    }

    m_videoInputs = inputs;
    m_cameraFormats = formats;
    m_deviceSnapshotReady = true;
    const bool listChanged = ids != m_deviceIds || names != m_deviceNames;
    m_deviceIds = ids;
    m_deviceNames = names;
    m_cameras = cameras;
    if (listChanged)
        emit devicesChanged();

    if (m_deviceIds.isEmpty()) {
        const bool wasRunning = m_cameraActive || m_cameraWanted || m_pendingPermissionStart;
        if (wasRunning)
            stop();
        if (!m_currentDeviceId.isEmpty()) {
            m_currentDeviceId.clear();
            emit currentDeviceChanged();
        }
        if (wasRunning)
            setError(ErrorDomain::Camera, QStringLiteral("camera_unavailable"),
                     tr("NO CAMERA IS AVAILABLE"));
        return;
    }

    if (m_deviceIds.contains(m_currentDeviceId))
        return;

    const QString defaultId = QString::fromUtf8(defaultInput.id());
    const QString nextId = m_deviceIds.contains(defaultId) ? defaultId : m_deviceIds.constFirst();
    setCurrentDeviceId(nextId);
}

bool MediaController::start()
{
    if (m_source == Source::Upload || m_source == Source::Example) {
        if (m_player)
            play();
        // A content:// selection remains accepted while its cache copy is
        // pending; do not fall through and unexpectedly open the camera.
        return m_player || m_pendingSourceResolution.has_value()
            || (m_activeSourceTicket != 0 && m_activeSourceGeneration == m_sourceGeneration);
    }
    return startCamera();
}

void MediaController::stop()
{
    advanceSourceGeneration();
    m_pendingSourceResolution.reset();
    m_pendingPermissionStart = false;
    m_cameraWanted = false;
    destroyCamera();
    if (m_player)
        m_player->stop();
    setPlaying(false);
    setSourceActive(false);
    if (m_position != 0) {
        m_position = 0;
        emit positionChanged();
    }
    clearInputFrames();
}

void MediaController::advanceSourceGeneration()
{
    const quint64 generation = ++m_sourceGeneration;
    m_asyncWorkState->sourceGeneration.store(generation, std::memory_order_release);
}

bool MediaController::startCamera(const QString &deviceId)
{
    if (m_shuttingDown)
        return false;

    // A denied decision may have been changed in OS settings while this
    // process retained its cached value. Every explicit camera retry re-reads
    // both permissions before deciding whether the request is still blocked.
    refreshPermissions();

    if (m_deviceIds.isEmpty()
        && (m_deviceSnapshotReady || (!m_deviceTaskActive && !m_deviceRefreshQueued)))
        refreshDevices();

    if (deviceId.isEmpty() && !m_deviceSnapshotReady
        && (m_deviceTaskActive || m_deviceRefreshQueued)) {
        // The constructor's first probe has not completed yet. Preserve the
        // usual no-argument start request and resolve its target when the
        // snapshot arrives instead of reporting a transient "no camera".
        if (m_source == Source::Camera && m_cameraWanted)
            return true;
        stop();
        destroyPlayer();
        clearError();
        setSource(Source::Camera);
        m_cameraWanted = true;
        return true;
    }

    QString targetId = deviceId.isEmpty() ? m_currentDeviceId : deviceId;
    if (targetId.isEmpty() && !m_deviceIds.isEmpty())
        targetId = m_deviceIds.constFirst();
    if (targetId.isEmpty() || !m_deviceIds.contains(targetId)) {
        setError(ErrorDomain::Camera, QStringLiteral("camera_unavailable"),
                 deviceId.isEmpty() ? tr("NO CAMERA IS AVAILABLE")
                                    : tr("THE SELECTED CAMERA IS NOT AVAILABLE"));
        return false;
    }

    if (m_cameraPermission == Qt::PermissionStatus::Denied) {
        setError(ErrorDomain::Permission, QStringLiteral("camera_permission_denied"),
                 tr("CAMERA PERMISSION WAS DENIED"));
        return false;
    }
    if (requiresMicrophonePermission() && m_microphonePermission == Qt::PermissionStatus::Denied) {
        setError(ErrorDomain::Permission, QStringLiteral("microphone_permission_denied"),
                 tr("MICROPHONE PERMISSION WAS DENIED"));
        return false;
    }

    if (m_source == Source::Camera && m_currentDeviceId == targetId
        && (m_cameraActive || m_cameraWanted || m_pendingPermissionStart))
        return true;

    stop();
    destroyPlayer();
    if (m_currentDeviceId != targetId) {
        m_currentDeviceId = targetId;
        emit currentDeviceChanged();
    }
    setSource(Source::Camera);

    clearError();
    m_cameraWanted = true;
    const quint64 generation = m_sourceGeneration;
    if (m_cameraPermission == Qt::PermissionStatus::Undetermined
        || (requiresMicrophonePermission() && m_microphonePermission == Qt::PermissionStatus::Undetermined)) {
        m_pendingPermissionStart = true;
        requestCameraPermission();
        return true;
    }
    return beginCamera(generation);
}

bool MediaController::useCamera(const QString &deviceId)
{
    return startCamera(deviceId);
}

bool MediaController::switchCamera(const QString &deviceId)
{
    return startCamera(deviceId);
}

void MediaController::stopCamera()
{
    if (m_source == Source::Camera || m_camera || m_cameraWanted || m_pendingPermissionStart)
        stop();
}

void MediaController::setCurrentDeviceId(const QString &deviceId)
{
    if (m_shuttingDown || m_currentDeviceId == deviceId)
        return;
    if (!deviceId.isEmpty() && !m_deviceIds.contains(deviceId)) {
        setError(ErrorDomain::Camera, QStringLiteral("camera_unavailable"),
                 tr("THE SELECTED CAMERA IS NOT AVAILABLE"));
        return;
    }

    const bool restart = m_source == Source::Camera
        && (m_cameraActive || m_cameraWanted || m_pendingPermissionStart);
    if (restart)
        stop();
    else if (m_camera) {
        advanceSourceGeneration();
        destroyCamera();
    }

    m_currentDeviceId = deviceId;
    emit currentDeviceChanged();
    if (restart && !deviceId.isEmpty())
        startCamera();
}

void MediaController::setMirrored(bool mirrored)
{
    if (m_mirrored == mirrored)
        return;
    m_mirrored = mirrored;
    emit mirroredChanged();
    if (m_captureSink && m_previewSink) {
        QVideoFrame frame = m_captureSink->videoFrame();
        if (frame.isValid()) {
            frame.setMirrored(m_source == Source::Camera && m_mirrored);
            m_previewSink->setVideoFrame(frame);
        }
    }
}

void MediaController::requestCameraPermission()
{
    if (m_shuttingDown)
        return;
    auto *app = QCoreApplication::instance();
    if (!app) {
        updatePermission(Qt::PermissionStatus::Denied);
        updateMicrophonePermission(Qt::PermissionStatus::Denied);
        return;
    }

    const Qt::PermissionStatus status = queryPermission(QCameraPermission{});
    updatePermission(status);
    if (status == Qt::PermissionStatus::Undetermined) {
        app->requestPermission(QCameraPermission{}, this, [this](const QPermission &permission) {
            updatePermission(permission.status());
        });
    }
    if (requiresMicrophonePermission())
        requestMicrophonePermission();
}

void MediaController::requestMicrophonePermission()
{
    if (m_shuttingDown)
        return;
    auto *app = QCoreApplication::instance();
    if (!app) {
        updateMicrophonePermission(Qt::PermissionStatus::Denied);
        return;
    }

    const Qt::PermissionStatus status = queryPermission(QMicrophonePermission{});
    updateMicrophonePermission(status);
    if (!requiresMicrophonePermission() || status != Qt::PermissionStatus::Undetermined)
        return;
    app->requestPermission(QMicrophonePermission{}, this, [this](const QPermission &permission) {
        updateMicrophonePermission(permission.status());
    });
}

void MediaController::refreshPermissions()
{
    if (m_shuttingDown)
        return;
    updatePermission(queryPermission(QCameraPermission{}));
    updateMicrophonePermission(queryPermission(QMicrophonePermission{}));
}

bool MediaController::openPermissionSettings()
{
    if (m_shuttingDown)
        return false;

    bool opened = false;
#if defined(Q_OS_ANDROID)
    const QJniObject context = QNativeInterface::QAndroidApplication::context();
    if (context.isValid()) {
        const QJniObject packageName = context.callObjectMethod(
            "getPackageName", "()Ljava/lang/String;");
        if (packageName.isValid() && !packageName.toString().isEmpty()) {
            const QJniObject action = QJniObject::fromString(
                QStringLiteral("android.settings.APPLICATION_DETAILS_SETTINGS"));
            const QJniObject packageUri = QJniObject::fromString(
                QStringLiteral("package:%1").arg(packageName.toString()));
            const QJniObject uri = QJniObject::callStaticObjectMethod(
                "android/net/Uri", "parse", "(Ljava/lang/String;)Landroid/net/Uri;",
                packageUri.object<jstring>());
            QJniObject intent("android/content/Intent",
                              "(Ljava/lang/String;Landroid/net/Uri;)V",
                              action.object<jstring>(), uri.object());
            intent.callObjectMethod("addFlags", "(I)Landroid/content/Intent;", 0x10000000);
            context.callMethod<void>("startActivity", "(Landroid/content/Intent;)V",
                                     intent.object());
            QJniEnvironment environment;
            if (environment->ExceptionCheck())
                environment->ExceptionClear();
            else
                opened = true;
        }
    }
#elif defined(Q_OS_IOS)
    opened = QDesktopServices::openUrl(QUrl(QStringLiteral("app-settings:")));
#elif defined(Q_OS_WIN) || defined(Q_OS_MACOS)
    const bool microphoneOnly = m_cameraPermission == Qt::PermissionStatus::Granted
        && m_microphonePermission == Qt::PermissionStatus::Denied;
#if defined(Q_OS_WIN)
    const QUrl settingsUrl = QUrl(microphoneOnly
        ? QStringLiteral("ms-settings:privacy-microphone")
        : QStringLiteral("ms-settings:privacy-webcam"));
#else
    const QUrl settingsUrl = QUrl(microphoneOnly
        ? QStringLiteral("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        : QStringLiteral("x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"));
#endif
    opened = QDesktopServices::openUrl(settingsUrl);
#endif

    if (!opened) {
        setError(ErrorDomain::Permission, QStringLiteral("permission_settings_unavailable"),
                 tr("SYSTEM PERMISSION SETTINGS COULD NOT BE OPENED"));
    }
    return opened;
}

void MediaController::clearError()
{
    setError(ErrorDomain::None, {}, {});
}

bool MediaController::beginCamera(quint64 generation)
{
    if (m_shuttingDown || generation != m_sourceGeneration
        || m_source != Source::Camera || !m_cameraWanted
        || m_cameraPermission != Qt::PermissionStatus::Granted
        || (requiresMicrophonePermission() && m_microphonePermission != Qt::PermissionStatus::Granted))
        return false;

    QCameraDevice selected;
    for (const QCameraDevice &device : m_videoInputs) {
        if (QString::fromUtf8(device.id()) == m_currentDeviceId) {
            selected = device;
            break;
        }
    }
    if (selected.isNull()) {
        m_cameraWanted = false;
        setError(ErrorDomain::Camera, QStringLiteral("camera_unavailable"),
                 tr("THE SELECTED CAMERA IS NOT AVAILABLE"));
        return false;
    }

    destroyCamera();
    auto *camera = new QCamera(selected, this);
    m_camera = camera;

    // Device capabilities were captured by the same worker probe as the list;
    // do not repeat a potentially blocking enumeration on the GUI thread.
    const QCameraFormat bestFormat = m_cameraFormats.value(m_currentDeviceId);
    if (!bestFormat.resolution().isEmpty())
        camera->setCameraFormat(bestFormat);

    QPointer<QCamera> guarded(camera);
    connect(camera, &QCamera::activeChanged, this,
            [this, guarded, generation](bool active) {
        if (m_shuttingDown || generation != m_sourceGeneration
            || !guarded || m_camera != guarded)
            return;
        setCameraActive(active);
        setSourceActive(active);
        if (active && (m_errorDomain == ErrorDomain::Camera
                       || m_errorDomain == ErrorDomain::Permission))
            clearError();
    });
    connect(camera, &QCamera::errorOccurred, this,
            [this, guarded, generation](QCamera::Error, const QString &description) {
        if (m_shuttingDown || generation != m_sourceGeneration
            || !guarded || m_camera != guarded)
            return;
        m_pendingPermissionStart = false;
        m_cameraWanted = false;
        setCameraActive(false);
        setSourceActive(false);
        guarded->stop();
        clearInputFrames();
        setError(ErrorDomain::Camera, QStringLiteral("camera_error"),
                 description.isEmpty() ? tr("THE CAMERA COULD NOT BE STARTED") : description);
    });

    m_captureSession->setCamera(camera);
    camera->start();
    return true;
}

void MediaController::destroyCamera()
{
    QCamera *camera = m_camera;
    m_camera = nullptr;
    if (m_captureSession)
        m_captureSession->setCamera(nullptr);
    if (camera) {
        camera->disconnect(this);
        camera->stop();
        camera->deleteLater();
    }
    setCameraActive(false);
}

void MediaController::setSourceActive(bool active)
{
    if (m_sourceActive == active)
        return;
    m_sourceActive = active;
    emit sourceActiveChanged();
}

void MediaController::setCameraActive(bool active)
{
    if (m_cameraActive == active)
        return;
    m_cameraActive = active;
    emit cameraActiveChanged();
}

void MediaController::setError(ErrorDomain domain, const QString &code, const QString &message)
{
    if (m_errorDomain == domain && m_errorCode == code && m_lastError == message)
        return;
    QPointer<MediaController> self(this);
    m_errorDomain = domain;
    m_errorCode = code;
    m_lastError = message;
    emit lastErrorChanged();
    if (!self || message.isEmpty())
        return;
    emit error(message);
    if (!self)
        return;
    emit errorOccurred(message, code);
}

void MediaController::updatePermission(Qt::PermissionStatus status)
{
    const bool changed = m_cameraPermission != status;
    m_cameraPermission = status;
    if (changed)
        emit permissionChanged();

    if (status == Qt::PermissionStatus::Granted
        && m_errorCode == QLatin1String("camera_permission_denied")) {
        clearError();
    }

    if (status == Qt::PermissionStatus::Denied) {
        const bool wasRequesting = m_pendingPermissionStart || m_cameraWanted;
        const bool cameraStartAffected = wasRequesting || m_camera
            || m_source == Source::Camera;
        if (!cameraStartAffected)
            return;
        m_pendingPermissionStart = false;
        m_cameraWanted = false;
        advanceSourceGeneration();
        destroyCamera();
        clearInputFrames();
        setSourceActive(false);
        if (wasRequesting || m_errorDomain == ErrorDomain::Permission)
            setError(ErrorDomain::Permission, QStringLiteral("camera_permission_denied"),
                     tr("CAMERA PERMISSION WAS DENIED"));
        return;
    }
    continuePermissionStart();
}

void MediaController::updateMicrophonePermission(Qt::PermissionStatus status)
{
    const bool changed = m_microphonePermission != status;
    m_microphonePermission = status;
    if (changed)
        emit permissionChanged();

    if (status == Qt::PermissionStatus::Granted
        && m_errorCode == QLatin1String("microphone_permission_denied")) {
        clearError();
    }

    if (requiresMicrophonePermission() && status == Qt::PermissionStatus::Denied) {
        const bool wasRequesting = m_pendingPermissionStart || m_cameraWanted;
        const bool cameraStartAffected = wasRequesting || m_camera
            || m_source == Source::Camera;
        if (!cameraStartAffected)
            return;
        m_pendingPermissionStart = false;
        m_cameraWanted = false;
        advanceSourceGeneration();
        destroyCamera();
        clearInputFrames();
        setSourceActive(false);
        if (wasRequesting || m_errorDomain == ErrorDomain::Permission)
            setError(ErrorDomain::Permission, QStringLiteral("microphone_permission_denied"),
                     tr("MICROPHONE PERMISSION WAS DENIED"));
        return;
    }
    continuePermissionStart();
}

void MediaController::continuePermissionStart()
{
    if (!m_pendingPermissionStart || m_cameraPermission == Qt::PermissionStatus::Undetermined)
        return;
    if (requiresMicrophonePermission() && m_microphonePermission == Qt::PermissionStatus::Undetermined)
        return;
    m_pendingPermissionStart = false;
    if (!m_shuttingDown && m_source == Source::Camera && m_cameraWanted
        && m_cameraPermission == Qt::PermissionStatus::Granted
        && (!requiresMicrophonePermission() || m_microphonePermission == Qt::PermissionStatus::Granted))
        beginCamera(m_sourceGeneration);
}

bool MediaController::selectUpload(const QUrl &url)
{
    return selectMediaSource(Source::Upload, url);
}

bool MediaController::selectExample(const QUrl &url)
{
    return selectMediaSource(Source::Example, url);
}

bool MediaController::selectUpload(const QString &pathOrUrl)
{
    return selectUpload(urlFromString(pathOrUrl));
}

bool MediaController::selectExample(const QString &pathOrUrl)
{
    return selectExample(urlFromString(pathOrUrl));
}

QVariantMap MediaController::inspectUpload(const QUrl &url) const
{
#if defined(Q_OS_ANDROID)
    if (url.scheme().toLower() == QLatin1String("content")) {
        auto failure = [](const QString &code, const QString &message) {
            return QVariantMap{
                {QStringLiteral("valid"), false},
                {QStringLiteral("code"), code},
                {QStringLiteral("message"), message},
            };
        };

        // Inspection is synchronous by API contract, so limit it to metadata
        // and a bounded header probe. The full, authoritative copy validation
        // happens off-thread in selectMediaSource().
        QString suffix = QFileInfo(url.path()).suffix().toLower();
        QFile source(url.toString());
        if (!source.open(QIODevice::ReadOnly))
            return failure(QStringLiteral("source_unreadable"),
                           tr("THE SELECTED FILE CANNOT BE READ"));
        if (suffix != QLatin1String("mp4") && suffix != QLatin1String("webm")
            && suffix != QLatin1String("mov")) {
            const QMimeType mime = QMimeDatabase().mimeTypeForFileNameAndData(
                url.path(), source.peek(65536));
            if (mime.inherits(QStringLiteral("video/mp4")))
                suffix = QStringLiteral("mp4");
            else if (mime.inherits(QStringLiteral("video/webm")))
                suffix = QStringLiteral("webm");
            else if (mime.inherits(QStringLiteral("video/quicktime")))
                suffix = QStringLiteral("mov");
            else
                return failure(QStringLiteral("source_type"),
                               tr("CHOOSE AN MP4, WEBM, OR MOV VIDEO"));
        }
        const qint64 declaredSize = source.size();
        if (declaredSize > kMaximumSourceBytes)
            return failure(QStringLiteral("source_too_large"),
                           tr("VIDEOS MUST BE 500 MIB OR SMALLER"));
        if (source.peek(1).isEmpty())
            return failure(QStringLiteral("source_empty_file"),
                           tr("THE SELECTED VIDEO IS EMPTY"));

        QString fileName = QFileInfo(url.path(QUrl::FullyDecoded)).fileName();
        if (fileName.isEmpty())
            fileName = url.toString(QUrl::FullyDecoded);
        return QVariantMap{
            {QStringLiteral("valid"), true},
            {QStringLiteral("code"), QString()},
            {QStringLiteral("message"), QString()},
            {QStringLiteral("url"), url},
            {QStringLiteral("path"), url.toString()},
            {QStringLiteral("fileName"), fileName},
            {QStringLiteral("bytes"), declaredSize > 0 ? declaredSize : 0},
        };
    }
#endif

    ResolvedSource resolved;
    QString code;
    QString message;
    const bool valid = resolveMediaSource(url, resolved, code, message);
    QVariantMap result{
        {QStringLiteral("valid"), valid},
        {QStringLiteral("code"), code},
        {QStringLiteral("message"), message},
    };
    if (valid) {
        const QFileInfo info(resolved.path);
        result.insert(QStringLiteral("url"), resolved.url);
        result.insert(QStringLiteral("path"), resolved.path);
        result.insert(QStringLiteral("fileName"), info.fileName());
        result.insert(QStringLiteral("bytes"), info.size());
    }
    return result;
}

void MediaController::clearSource()
{
    if (m_shuttingDown)
        return;
    stop();
    destroyPlayer();
    setSource(Source::None);
}

void MediaController::play()
{
    if (m_shuttingDown || (m_source != Source::Upload && m_source != Source::Example))
        return;
    if (!m_player) {
        if (m_pendingSourceResolution
            || (m_activeSourceTicket != 0 && m_activeSourceGeneration == m_sourceGeneration))
            return;
        setError(ErrorDomain::Source, QStringLiteral("source_unavailable"),
                 tr("THE SELECTED MEDIA IS NOT AVAILABLE"));
        return;
    }
    if (m_player->mediaStatus() == QMediaPlayer::EndOfMedia)
        m_player->setPosition(0);
    clearError();
    m_player->play();
}

void MediaController::pause()
{
    if (m_player && (m_source == Source::Upload || m_source == Source::Example))
        m_player->pause();
}

void MediaController::seek(qint64 positionMs)
{
    if (!m_player || !m_player->isSeekable()
        || (m_source != Source::Upload && m_source != Source::Example))
        return;
    const qint64 maximum = m_duration > 0 ? m_duration : positionMs;
    m_player->setPosition(qBound<qint64>(0, positionMs, maximum));
}

QVideoFrame MediaController::grabSourceFrame() const
{
    return m_captureSink ? m_captureSink->videoFrame() : QVideoFrame{};
}

QImage MediaController::grabSourceImage() const
{
    const QVideoFrame frame = grabSourceFrame();
    return frame.isValid() ? frame.toImage() : QImage{};
}

bool MediaController::selectMediaSource(Source source, const QUrl &url)
{
    if (m_shuttingDown || (source != Source::Upload && source != Source::Example))
        return false;

#if defined(Q_OS_ANDROID)
    if (url.scheme().toLower() == QLatin1String("content")) {
        // Preserve immediate scheme/type/readability/size/empty-file failures.
        // Only the bounded inspection probe runs here; the unbounded copy does
        // not. Late provider, disk, and size-stream failures arrive via lastError.
        const QVariantMap inspection = inspectUpload(url);
        if (!inspection.value(QStringLiteral("valid")).toBool()) {
            setError(ErrorDomain::Source,
                     inspection.value(QStringLiteral("code")).toString(),
                     inspection.value(QStringLiteral("message")).toString());
            return false;
        }

        stop();
        destroyPlayer();
        clearError();
        setSource(source, url);

        PendingSourceResolution request;
        request.source = source;
        request.url = url;
        request.generation = m_sourceGeneration;
        request.ticket = ++m_nextSourceTicket;
        if (m_activeSourceTicket != 0)
            m_pendingSourceResolution = request;
        else
            startSourceResolution(request);
        return true;
    }
#endif

    ResolvedSource resolved;
    QString code;
    QString message;
    if (!resolveMediaSource(url, resolved, code, message)) {
        setError(ErrorDomain::Source, code, message);
        return false;
    }

    stop();
    destroyPlayer();
    clearError();
    setSource(source, resolved.url, resolved.path);
    startPlayer(resolved);
    return true;
}

void MediaController::startSourceResolution(PendingSourceResolution request)
{
    if (m_shuttingDown)
        return;

    m_activeSourceTicket = request.ticket;
    m_activeSourceGeneration = request.generation;
    const auto state = m_asyncWorkState;
    auto result = std::make_shared<SourceResolutionResult>();
    QPointer<MediaController> guard(this);
    startPooledTask([guard, state, request, result]() {
        auto cancelled = [state, request]() {
            return state->stopping.load(std::memory_order_acquire)
                || state->sourceGeneration.load(std::memory_order_acquire) != request.generation;
        };
        ResolvedSource resolved;
        result->valid = !cancelled()
            && MediaController::resolveMediaSource(request.url, resolved, result->code,
                                                   result->message, cancelled);
        if (result->valid) {
            result->url = resolved.url;
            result->path = resolved.path;
            if (request.url.scheme().toLower() == QLatin1String("content"))
                result->cacheFile = std::make_shared<MediaControllerCacheFile>(resolved.path);
        }

        // The cache-file guard travels with the queued result. If this
        // controller or this generation goes away before delivery, the copied
        // file is removed instead of being leaked or activating a stale source.
        QMetaObject::invokeMethod(guard,
            [guard, request, result]() {
                if (!guard || guard->m_activeSourceTicket != request.ticket)
                    return;

                guard->m_activeSourceTicket = 0;
                guard->m_activeSourceGeneration = 0;
                if (guard->m_pendingSourceResolution) {
                    const PendingSourceResolution next =
                        std::move(*guard->m_pendingSourceResolution);
                    guard->m_pendingSourceResolution.reset();
                    if (!guard->m_shuttingDown && next.generation == guard->m_sourceGeneration)
                        guard->startSourceResolution(next);
                }

                if (guard->m_shuttingDown || request.generation != guard->m_sourceGeneration
                    || guard->m_source != request.source || guard->m_sourceUrl != request.url)
                    return;
                if (!result->valid) {
                    if (!result->code.isEmpty())
                        guard->setError(ErrorDomain::Source, result->code, result->message);
                    return;
                }

                const ResolvedSource resolvedSource{result->url, result->path};
                guard->destroyPlayer();
                // Keep an accepted content:// copy alive for exactly as long as
                // its player. Cancellation still destroys the queued guard.
                guard->m_sourceCacheFile = result->cacheFile;
                // Errors were cleared when the selection was accepted. Do not
                // erase a newer peer/permission error raised during the copy.
                guard->setSource(request.source, resolvedSource.url, resolvedSource.path);
                guard->startPlayer(resolvedSource);
            }, Qt::QueuedConnection);
    });
}

void MediaController::startPlayer(const ResolvedSource &resolved)
{
    auto *player = new QMediaPlayer(this);
    m_player = player;
    const quint64 generation = m_sourceGeneration;
    QPointer<QMediaPlayer> guarded(player);

    connect(player, &QMediaPlayer::positionChanged, this,
            [this, guarded, generation](qint64 value) {
        if (generation != m_sourceGeneration || !guarded || m_player != guarded)
            return;
        if (m_position != value) {
            m_position = value;
            emit positionChanged();
        }
    });
    connect(player, &QMediaPlayer::durationChanged, this,
            [this, guarded, generation](qint64 value) {
        if (generation != m_sourceGeneration || !guarded || m_player != guarded)
            return;
        if (m_duration != value) {
            m_duration = value;
            emit durationChanged();
        }
    });
    connect(player, &QMediaPlayer::playingChanged, this,
            [this, guarded, generation](bool playing) {
        if (m_shuttingDown || generation != m_sourceGeneration
            || !guarded || m_player != guarded)
            return;
        setPlaying(playing);
        setSourceActive(playing);
    });
    connect(player, &QMediaPlayer::mediaStatusChanged, this,
            [this, guarded, generation](QMediaPlayer::MediaStatus status) {
        if (m_shuttingDown || generation != m_sourceGeneration
            || !guarded || m_player != guarded)
            return;
        if (status == QMediaPlayer::EndOfMedia) {
            setPlaying(false);
            setSourceActive(false);
        } else if (status == QMediaPlayer::InvalidMedia) {
            setError(ErrorDomain::Source, QStringLiteral("invalid_media"),
                     guarded->errorString().isEmpty()
                         ? tr("THE SELECTED FILE IS NOT A SUPPORTED VIDEO")
                         : guarded->errorString());
            stop();
        }
    });
    connect(player, &QMediaPlayer::errorOccurred, this,
            [this, guarded, generation](QMediaPlayer::Error, const QString &description) {
        if (m_shuttingDown || generation != m_sourceGeneration
            || !guarded || m_player != guarded)
            return;
        setError(ErrorDomain::Source, QStringLiteral("media_player_error"),
                 description.isEmpty() ? tr("THE SELECTED VIDEO COULD NOT BE PLAYED") : description);
        stop();
    });

    player->setVideoSink(m_captureSink);
    player->setLoops(QMediaPlayer::Infinite);
    player->setSource(resolved.url);
    player->play();
}

bool MediaController::resolveMediaSource(const QUrl &url, ResolvedSource &resolved,
                                         QString &code, QString &message,
                                         std::function<bool()> cancelled)
{
    auto reject = [&code, &message](const QString &reasonCode, const QString &reason) {
        code = reasonCode;
        message = reason;
        return false;
    };
    if (cancelled && cancelled())
        return reject(QString(), QString());
    if (url.isEmpty())
        return reject(QStringLiteral("source_empty"), tr("CHOOSE A VIDEO FILE"));

    ResolvedSource candidate;
    std::unique_ptr<MediaControllerCacheFile> copiedCacheFile;
    const QString scheme = url.scheme().toLower();
    bool resource = false;
    if (scheme == QLatin1String("qrc")) {
        if (!url.host().isEmpty())
            return reject(QStringLiteral("source_scheme"), tr("ONLY LOCAL VIDEOS ARE SUPPORTED"));
        QString path = url.path(QUrl::FullyDecoded);
        if (!path.startsWith(QLatin1Char('/')))
            path.prepend(QLatin1Char('/'));
        candidate.path = QLatin1Char(':') + path;
        resource = true;
    } else if (scheme.isEmpty() && url.toString().startsWith(QLatin1String(":/"))) {
        candidate.path = url.toString(QUrl::FullyDecoded);
        resource = true;
    } else if (scheme.isEmpty() || scheme == QLatin1String("file")) {
        const QString localPath = scheme == QLatin1String("file")
            ? url.toLocalFile()
            : url.path(QUrl::FullyDecoded);
        const QString canonical = QFileInfo(localPath).canonicalFilePath();
        if (canonical.isEmpty())
            return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
        candidate.path = canonical;
        candidate.url = QUrl::fromLocalFile(canonical);
    } else if (scheme == QLatin1String("content")) {
#if defined(Q_OS_ANDROID)
        auto cancellationRequested = [&cancelled]() {
            return cancelled && cancelled();
        };
        if (cancellationRequested())
            return reject(QString(), QString());
        QString suffix = QFileInfo(url.path()).suffix().toLower();
        if (suffix != QLatin1String("mp4") && suffix != QLatin1String("webm")
            && suffix != QLatin1String("mov")) {
            QFile probe(url.toString());
            if (!probe.open(QIODevice::ReadOnly))
                return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
            const QMimeType mime = QMimeDatabase().mimeTypeForFileNameAndData(url.path(), probe.peek(65536));
            if (mime.inherits(QStringLiteral("video/mp4")))
                suffix = QStringLiteral("mp4");
            else if (mime.inherits(QStringLiteral("video/webm")))
                suffix = QStringLiteral("webm");
            else if (mime.inherits(QStringLiteral("video/quicktime")))
                suffix = QStringLiteral("mov");
            else
                return reject(QStringLiteral("source_type"), tr("CHOOSE AN MP4, WEBM, OR MOV VIDEO"));
        }
        if (cancellationRequested())
            return reject(QString(), QString());
        QFile source(url.toString());
        if (!source.open(QIODevice::ReadOnly))
            return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
        if (source.size() > kMaximumSourceBytes)
            return reject(QStringLiteral("source_too_large"), tr("VIDEOS MUST BE 500 MIB OR SMALLER"));
        const QString cacheDirectory = QStandardPaths::writableLocation(QStandardPaths::CacheLocation)
            + QStringLiteral("/picked-media");
        if (!QDir().mkpath(cacheDirectory))
            return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
        QTemporaryFile destination(cacheDirectory + QStringLiteral("/upload-XXXXXX.") + suffix);
        if (!destination.open())
            return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
        QByteArray buffer(1024 * 1024, Qt::Uninitialized);
        qint64 total = 0;
        for (;;) {
            if (cancellationRequested())
                return reject(QString(), QString());
            const qint64 bytesRead = source.read(buffer.data(), buffer.size());
            if (bytesRead < 0)
                return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
            if (bytesRead == 0)
                break;
            total += bytesRead;
            if (total > kMaximumSourceBytes)
                return reject(QStringLiteral("source_too_large"), tr("VIDEOS MUST BE 500 MIB OR SMALLER"));
            if (destination.write(buffer.constData(), bytesRead) != bytesRead)
                return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
        }
        if (total <= 0)
            return reject(QStringLiteral("source_empty_file"), tr("THE SELECTED VIDEO IS EMPTY"));
        if (cancellationRequested())
            return reject(QString(), QString());
        if (!destination.flush())
            return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
        if (cancellationRequested())
            return reject(QString(), QString());
        candidate.path = destination.fileName();
        copiedCacheFile = std::make_unique<MediaControllerCacheFile>(candidate.path);
        destination.setAutoRemove(false);
        destination.close();
        candidate.url = QUrl::fromLocalFile(candidate.path);
#else
        return reject(QStringLiteral("source_scheme"), tr("ONLY LOCAL VIDEOS ARE SUPPORTED"));
#endif
    } else {
        return reject(QStringLiteral("source_scheme"), tr("ONLY LOCAL VIDEOS ARE SUPPORTED"));
    }

    if (resource) {
        if (candidate.path.split(QLatin1Char('/'), Qt::SkipEmptyParts).contains(QStringLiteral("..")))
            return reject(QStringLiteral("source_path"), tr("THE MEDIA RESOURCE PATH IS INVALID"));
        candidate.path = QDir::cleanPath(candidate.path);
        candidate.url = QUrl(QStringLiteral("qrc") + candidate.path);
    }

    const QFileInfo info(candidate.path);
    if (!info.exists() || !info.isFile())
        return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
    const qint64 size = info.size();
    if (size <= 0)
        return reject(QStringLiteral("source_empty_file"), tr("THE SELECTED VIDEO IS EMPTY"));
    if (size > kMaximumSourceBytes)
        return reject(QStringLiteral("source_too_large"), tr("VIDEOS MUST BE 500 MIB OR SMALLER"));

    const QString suffix = info.suffix().toLower();
    if (suffix != QLatin1String("mp4") && suffix != QLatin1String("webm")
        && suffix != QLatin1String("mov"))
        return reject(QStringLiteral("source_type"), tr("CHOOSE AN MP4, WEBM, OR MOV VIDEO"));

    QFile file(candidate.path);
    if (!file.open(QIODevice::ReadOnly))
        return reject(QStringLiteral("source_unreadable"), tr("THE SELECTED FILE CANNOT BE READ"));
    const qint64 actualSize = file.size();
    file.close();
    if (actualSize <= 0 || actualSize > kMaximumSourceBytes)
        return reject(QStringLiteral("source_too_large"), tr("VIDEOS MUST BE 500 MIB OR SMALLER"));

    resolved = candidate;
    if (copiedCacheFile)
        copiedCacheFile->release();
    return true;
}

void MediaController::destroyPlayer()
{
    QMediaPlayer *player = m_player;
    m_player = nullptr;
    if (player) {
        player->disconnect(this);
        player->stop();
        player->setSource(QUrl{});
        player->setVideoSink(nullptr);
        player->deleteLater();
    }
    m_sourceCacheFile.reset();
    setPlaying(false);
    if (m_position != 0) {
        m_position = 0;
        emit positionChanged();
    }
    if (m_duration != 0) {
        m_duration = 0;
        emit durationChanged();
    }
}

void MediaController::setSource(Source source, const QUrl &url, const QString &path)
{
    if (m_source == source && m_sourceUrl == url && m_sourcePath == path)
        return;
    m_source = source;
    m_sourceUrl = url;
    m_sourcePath = path;
    emit sourceChanged();
}

void MediaController::setPlaying(bool playing)
{
    if (m_playing == playing)
        return;
    m_playing = playing;
    emit playingChanged();
}

QUrl MediaController::urlFromString(const QString &pathOrUrl)
{
    const QString value = pathOrUrl.trimmed();
    if (value.isEmpty())
        return {};
    if (value.startsWith(QLatin1String(":/")))
        return QUrl(QStringLiteral("qrc") + value);
    QString localPath = value;
    if (localPath == QLatin1String("~") || localPath.startsWith(QLatin1String("~/"))) {
        localPath = QDir::homePath() + localPath.mid(1);
        return QUrl::fromLocalFile(localPath);
    }
    if (QDir::isAbsolutePath(localPath)
        || (localPath.size() > 2 && localPath.at(1) == QLatin1Char(':')
            && localPath.at(0).isLetter()))
        return QUrl::fromLocalFile(localPath);
    const QUrl url(value);
    return url.scheme().isEmpty() ? QUrl::fromLocalFile(value) : url;
}

bool MediaController::bindStageVideoOutput(QObject *videoOutput)
{
    if (!bindOutput(videoOutput, m_stageOutputSink, m_pipOutputSink, m_inputOutputSink))
        return false;
    if (m_stageOutputSink)
        m_stageOutputSink->setVideoFrame(m_stageSink->videoFrame());
    return true;
}

bool MediaController::bindPipVideoOutput(QObject *videoOutput)
{
    if (!bindOutput(videoOutput, m_pipOutputSink, m_stageOutputSink, m_inputOutputSink))
        return false;
    if (m_pipOutputSink)
        m_pipOutputSink->setVideoFrame(m_previewSink->videoFrame());
    return true;
}

bool MediaController::bindPiPVideoOutput(QObject *videoOutput)
{
    return bindPipVideoOutput(videoOutput);
}

bool MediaController::bindInputVideoOutput(QObject *videoOutput)
{
    if (!bindOutput(videoOutput, m_inputOutputSink, m_stageOutputSink, m_pipOutputSink))
        return false;
    if (m_inputOutputSink)
        m_inputOutputSink->setVideoFrame(m_previewSink->videoFrame());
    return true;
}

void MediaController::unbindStageVideoOutput()
{
    bindOutput(nullptr, m_stageOutputSink, m_pipOutputSink, m_inputOutputSink);
}

void MediaController::unbindPipVideoOutput()
{
    bindOutput(nullptr, m_pipOutputSink, m_stageOutputSink, m_inputOutputSink);
}

void MediaController::unbindPiPVideoOutput()
{
    unbindPipVideoOutput();
}

void MediaController::unbindInputVideoOutput()
{
    bindOutput(nullptr, m_inputOutputSink, m_stageOutputSink, m_pipOutputSink);
}

void MediaController::addFrameConsumer()
{
    m_frameConsumers.fetch_add(1, std::memory_order_relaxed);
}

void MediaController::removeFrameConsumer()
{
    int consumers = m_frameConsumers.load(std::memory_order_relaxed);
    while (consumers > 0
           && !m_frameConsumers.compare_exchange_weak(consumers, consumers - 1,
                                                       std::memory_order_relaxed)) {
    }
}

void MediaController::clearInputFrames()
{
    if (m_captureSink)
        m_captureSink->setVideoFrame(QVideoFrame{});
    else if (m_previewSink)
        m_previewSink->setVideoFrame(QVideoFrame{});
}

void MediaController::onInputFrame(const QVideoFrame &frame)
{
    QPointer<MediaController> self(this);
    QPointer<DecartLiveKitSession> peer = m_peer;
    const quint64 peerGeneration = m_peerGeneration;
    const quint64 sourceGeneration = m_sourceGeneration;
    const bool peerCaptureEnabled = m_peerCaptureEnabled;

    // Invalid frames are meaningful teardown barriers: clear both the visible
    // preview and, when attached, the session's repeating capture mailbox.
    QPointer<QVideoSink> previewSink = m_previewSink;
    if (!frame.isValid()) {
        if (previewSink)
            previewSink->setVideoFrame(QVideoFrame{});
    } else {
        if (m_shuttingDown || m_source == Source::None || !previewSink)
            return;
        QVideoFrame preview = frame;
        preview.setMirrored(m_source == Source::Camera && m_mirrored);
        previewSink->setVideoFrame(preview);
    }

    // Sink notifications are external code and may destroy the controller or
    // stop/replace either source or session. Never route the old frame into
    // that newer lifecycle, and never dereference a destroyed controller.
    if (!self || m_shuttingDown || m_source == Source::None
        || sourceGeneration != m_sourceGeneration)
        return;
    if (peerCaptureEnabled && m_peerCaptureEnabled
        && peerGeneration == m_peerGeneration && peer && m_peer == peer
        && peer->isRunning()) {
        peer->pushFrame(frame);
        if (!self)
            return;
    }
    if (frame.isValid() && m_frameConsumers.load(std::memory_order_relaxed) > 0)
        emit sourceFrameReady(frame);
}

bool MediaController::bindOutput(QObject *videoOutput, QPointer<QVideoSink> &target,
                                 const QPointer<QVideoSink> &otherA,
                                 const QPointer<QVideoSink> &otherB)
{
    if (!videoOutput) {
        if (target)
            target->setVideoFrame(QVideoFrame{});
        target = nullptr;
        return true;
    }

    QVideoSink *sink = outputVideoSink(videoOutput);
    if (!sink) {
        setError(ErrorDomain::Sink, QStringLiteral("invalid_video_output"),
                 tr("THE SELECTED ITEM IS NOT A VIDEO OUTPUT"));
        return false;
    }
    if (sink == target)
        return true;
    if (sink == otherA || sink == otherB || sink == m_captureSink
        || sink == m_stageSink || sink == m_previewSink) {
        setError(ErrorDomain::Sink, QStringLiteral("sink_in_use"),
                 tr("STAGE AND INPUT PREVIEWS REQUIRE DIFFERENT VIDEO OUTPUTS"));
        return false;
    }
    if (target)
        target->setVideoFrame(QVideoFrame{});
    target = sink;
    return true;
}

void MediaController::setRealtimeSession(DecartLiveKitSession *session)
{
    if (m_shuttingDown || m_peer == session)
        return;

    QPointer<MediaController> self(this);
    const bool hasRequestedSession = session != nullptr;
    QPointer<DecartLiveKitSession> requested(session);
    QPointer<DecartLiveKitSession> previous = m_peer;
    if (m_recording || m_recordingStartPending)
        stopRecording(QStringLiteral("peer_changed"));
    if (!self || (hasRequestedSession && !requested) || m_peer != previous)
        return;
    if (previous && !detachSession())
        return;
    if (!self || (hasRequestedSession && !requested) || m_peer != previous)
        return;

    m_peer = requested;
    m_peerCaptureEnabled = false;
    if (m_peer) {
        connect(m_peer, &QObject::destroyed,
                this, &MediaController::onPeerDestroyed, Qt::UniqueConnection);
        const quint64 generation = m_peerGeneration;
        syncPeerState();
        if (!self || (hasRequestedSession && !requested)
            || generation != m_peerGeneration || m_peer != requested)
            return;
    }
    if (m_peer == requested)
        emit peerChanged();
}

bool MediaController::startPeer(const QString &qualityPreset)
{
    if (m_shuttingDown)
        return false;
    QPointer<MediaController> self(this);
    const QString quality = qualityPreset.trimmed().toLower();
    if (!quality.isEmpty())
        m_qualityPreset = quality;
    if (m_qualityPreset.isEmpty())
        m_qualityPreset = QStringLiteral("high");
    if (m_errorDomain == ErrorDomain::Peer)
        clearError();
    if (!self || m_shuttingDown)
        return false;

    // The shared session is owned by SessionController and was already started
    // through connectToProxy; this only attaches our stage sink, applies the
    // quality preset, and wires the session signals. Never call start() here.
    QPointer<DecartLiveKitSession> peer = m_peer;
    if (!peer)
        return false;
    peer->addAuxSink(m_stageSink);
    peer->setQualityPreset(m_qualityPreset);
    const quint64 generation = ++m_peerGeneration;
    m_peerCaptureEnabled = true;
    wirePeer(peer, generation);
    syncPeerState();
    if (!self || generation != m_peerGeneration || !peer || m_peer != peer)
        return false;
    emit peerChanged();
    return true;
}

bool MediaController::restartPeer()
{
    if (m_shuttingDown)
        return false;
    stopPeer();
    return startPeer(m_qualityPreset);
}

void MediaController::stopPeer()
{
    QPointer<MediaController> self(this);
    QPointer<DecartLiveKitSession> previous = m_peer;
    if (m_recording || m_recordingStartPending)
        stopRecording(m_shuttingDown ? QStringLiteral("shutdown") : QStringLiteral("peer_stopped"));
    if (!self || !previous || m_peer != previous)
        return;
    detachSession(true);
}

void MediaController::destroyPeer()
{
    QPointer<MediaController> self(this);
    QPointer<DecartLiveKitSession> previous = m_peer;
    if (m_recording || m_recordingStartPending)
        stopRecording(m_shuttingDown ? QStringLiteral("shutdown") : QStringLiteral("peer_destroyed"));
    if (!self || !previous || m_peer != previous || !detachSession())
        return;
    if (!self || !previous || m_peer != previous)
        return;
    m_peer = nullptr; // non-owning: the shared session is never deleted here
    m_peerCaptureEnabled = false;
    emit peerChanged();
}

bool MediaController::createNativePeer(const QString &qualityPreset)
{
    return startPeer(qualityPreset);
}

void MediaController::destroyNativePeer()
{
    destroyPeer();
}

bool MediaController::detachSession(bool keepDestroyedMonitor)
{
    QPointer<MediaController> self(this);
    QPointer<DecartLiveKitSession> peer = m_peer;
    if (!peer)
        return false;
    const quint64 generation = ++m_peerGeneration; // invalidate in-flight deliveries
    m_peerCaptureEnabled = false;
    const auto invalidated = [&]() {
        return !self || generation != self->m_peerGeneration
            || !peer || self->m_peer != peer;
    };

    // The shared transport remains owned and running elsewhere. Clearing its
    // one-frame mailbox is therefore required to stop repeating our last input.
    peer->pushFrame(QVideoFrame{});
    if (invalidated())
        return false;
    peer->removeAuxSink(m_stageSink);
    if (invalidated())
        return false;
    peer->disconnect(this);
    if (invalidated())
        return false;
    connect(peer, &QObject::destroyed,
            this, &MediaController::onPeerDestroyed, Qt::UniqueConnection);

    if (m_stageSink)
        m_stageSink->setVideoFrame(QVideoFrame{});
    if (invalidated())
        return false;
    setPeerRunning(false);
    if (invalidated())
        return false;
    setConnectionState(QStringLiteral("new"));
    if (invalidated())
        return false;
    setIceState(QStringLiteral("new"));
    if (invalidated())
        return false;
    if (!m_peerStats.isEmpty()) {
        m_peerStats.clear();
        emit statsChanged();
        if (invalidated())
            return false;
    }
    if (!keepDestroyedMonitor) {
        QObject::disconnect(peer, &QObject::destroyed,
                            this, &MediaController::onPeerDestroyed);
    }
    return true;
}

void MediaController::onPeerDestroyed()
{
    // QObject::destroyed() is the last safe notification for a non-owned
    // session. Do not call removeAuxSink(), disconnect(), or any other method
    // on the dying object; QObject and QPointer handle its connections.
    QPointer<MediaController> self(this);
    const quint64 generation = ++m_peerGeneration;
    m_peer = nullptr;
    m_peerCaptureEnabled = false;
    if (m_recording || m_recordingStartPending)
        stopRecording(m_shuttingDown ? QStringLiteral("shutdown")
                                     : QStringLiteral("peer_destroyed"));
    if (!self || generation != m_peerGeneration || m_peer)
        return;
    if (m_stageSink)
        m_stageSink->setVideoFrame(QVideoFrame{});
    if (!self || generation != m_peerGeneration || m_peer)
        return;
    setPeerRunning(false);
    if (!self || generation != m_peerGeneration || m_peer)
        return;
    setConnectionState(QStringLiteral("new"));
    if (!self || generation != m_peerGeneration || m_peer)
        return;
    setIceState(QStringLiteral("new"));
    if (!self || generation != m_peerGeneration || m_peer)
        return;
    if (!m_peerStats.isEmpty()) {
        m_peerStats.clear();
        emit statsChanged();
        if (!self || generation != m_peerGeneration || m_peer)
            return;
    }
    emit peerChanged();
}

void MediaController::syncPeerState()
{
    QPointer<MediaController> self(this);
    QPointer<DecartLiveKitSession> peer = m_peer;
    if (!peer) {
        setPeerRunning(false);
        if (!self)
            return;
        setConnectionState(QStringLiteral("new"));
        if (!self)
            return;
        setIceState(QStringLiteral("new"));
        return;
    }
    const quint64 generation = m_peerGeneration;
    setPeerRunning(peer->isRunning());
    if (!self || generation != m_peerGeneration || !peer || m_peer != peer)
        return;
    setConnectionState(peer->connectionState());
    if (!self || generation != m_peerGeneration || !peer || m_peer != peer)
        return;
    setIceState(peer->iceState());
}

void MediaController::setPeerRunning(bool running)
{
    if (m_peerRunning == running)
        return;
    m_peerRunning = running;
    emit peerRunningChanged();
}

void MediaController::setConnectionState(const QString &state)
{
    if (m_connectionState == state)
        return;
    m_connectionState = state;
    emit connectionStateChanged();
}

void MediaController::setIceState(const QString &state)
{
    if (m_iceState == state)
        return;
    m_iceState = state;
    emit iceStateChanged();
}

void MediaController::wirePeer(DecartLiveKitSession *peer, quint64 generation)
{
    peer->disconnect(this); // idempotent re-wiring on restart
    connect(peer, &QObject::destroyed,
            this, &MediaController::onPeerDestroyed, Qt::UniqueConnection);
    QPointer<DecartLiveKitSession> guarded(peer);
    connect(peer, &DecartLiveKitSession::runningChanged, this, [this, guarded, generation]() {
        if (generation != m_peerGeneration || !guarded || m_peer != guarded)
            return;
        setPeerRunning(guarded->isRunning());
    });
    connect(peer, &DecartLiveKitSession::connectionStateChanged, this,
            [this, guarded, generation]() {
        if (generation != m_peerGeneration || !guarded || m_peer != guarded)
            return;
        setConnectionState(guarded->connectionState());
    });
    connect(peer, &DecartLiveKitSession::iceStateChanged, this, [this, guarded, generation]() {
        if (generation != m_peerGeneration || !guarded || m_peer != guarded)
            return;
        setIceState(guarded->iceState());
    });
    connect(peer, &DecartLiveKitSession::statsUpdated, this,
            [this, guarded, generation](const QVariantMap &stats) {
        if (generation != m_peerGeneration || !guarded || m_peer != guarded)
            return;
        m_peerStats = stats;
        QPointer<MediaController> self(this);
        emit statsChanged();
        if (!self || generation != m_peerGeneration || !guarded || m_peer != guarded)
            return;
        emit statsUpdated(stats);
    });
    connect(peer, &DecartLiveKitSession::errorOccurred, this,
            [this, guarded, generation](const QString &message, const QString &code) {
        if (generation != m_peerGeneration || !guarded || m_peer != guarded)
            return;
        QPointer<MediaController> self(this);
        setError(ErrorDomain::Peer, code.isEmpty() ? QStringLiteral("peer_error") : code,
                 message);
        if (!self || generation != m_peerGeneration || !guarded || m_peer != guarded)
            return;
        emit peerErrorOccurred(message);
    });
    connect(peer, &DecartLiveKitSession::frameReady, this,
            [this, guarded, generation](const QImage &frame) {
        if (generation != m_peerGeneration || !guarded || m_peer != guarded
            || !m_peerCaptureEnabled || frame.isNull())
            return;
        QPointer<MediaController> self(this);
        emit remoteFrameReady(frame);
        if (!self || generation != m_peerGeneration || !guarded || m_peer != guarded
            || !m_peerCaptureEnabled || m_shuttingDown || !m_recording
            || m_recordingStopPending || !m_recordingPeer
            || m_recordingPeer != guarded)
            return;
        emit recordingFrameReady(frame);
    });
    connect(peer, &DecartLiveKitSession::stallDetected, this, [this, guarded, generation]() {
        if (generation == m_peerGeneration && guarded && m_peer == guarded)
            emit stallDetected();
    });
}

void MediaController::shutdown()
{
    if (m_shuttingDown)
        return;
    QPointer<MediaController> self(this);
    m_shuttingDown = true;
    m_asyncWorkState->stopping.store(true, std::memory_order_release);
    m_deviceRefreshQueued = false;
    ++m_deviceGeneration;
    stop();
    if (!self)
        return;
    m_activeSourceGeneration = 0;

    destroyPlayer();
    if (!self)
        return;
    destroyPeer(); // also cancels any in-flight recording with reason "shutdown"
    if (!self)
        return;
    m_frameConsumers.store(0, std::memory_order_relaxed);
    if (m_stageSink)
        m_stageSink->setVideoFrame(QVideoFrame{});
    if (!self)
        return;

    // Active work observes the shared cancellation state and queued
    // completions use QPointer guards. Releasing the pooled tasks stops queued
    // probes promptly; the shared process-lifetime pool is never destroyed, so
    // a blocked platform probe cannot stall controller destruction.
    releasePooledTasks();
}

bool MediaController::startRecording(const QString &outputPath)
{
    QPointer<MediaController> self(this);
    auto fail = [this, self](const QString &code, const QString &message) {
        setError(ErrorDomain::Recording, code, message);
        if (!self)
            return false;
        emit recordingFailed(message);
        return false;
    };
    if (m_shuttingDown)
        return fail(QStringLiteral("shutdown"), tr("MEDIA CAPTURE IS SHUTTING DOWN"));
    if (m_recording)
        return fail(QStringLiteral("recording_active"), tr("RECORDING IS ALREADY ACTIVE"));
    if (m_recordingStartPending)
        return fail(QStringLiteral("recording_start_pending"), tr("RECORDING IS ALREADY STARTING"));
    if (m_recordingStopPending)
        return fail(QStringLiteral("recording_stop_pending"), tr("THE PREVIOUS RECORDING IS STILL STOPPING"));
    if (!m_peer || !m_peer->isRunning())
        return fail(QStringLiteral("remote_unavailable"), tr("START A REALTIME SESSION BEFORE RECORDING"));
    if (outputPath.size() > 4096)
        return fail(QStringLiteral("recording_path"), tr("THE RECORDING PATH IS TOO LONG"));

    // Preserve the existing external recorder seam for embedders and deterministic
    // state-machine tests. With no external recorder attached, use the production
    // Qt writer rather than reporting a permanently unavailable feature.
    const bool hasExternalStart = receivers(SIGNAL(recordingStartRequested(QString))) != 0;
    const bool hasExternalStop = receivers(SIGNAL(recordingStopRequested(QString))) != 0;
    const bool useNativeWriter = !hasExternalStart && !hasExternalStop;
    if (!useNativeWriter && (!hasExternalStart || !hasExternalStop))
        return fail(QStringLiteral("recording_unavailable"), tr("RECORDING IS UNAVAILABLE"));

    if (m_errorDomain == ErrorDomain::Recording) {
        clearError();
        if (!self)
            return false;
    }
    ++m_recordingGeneration;
    m_recordingPeer = m_peer;
    m_recordingStartPending = true;
    m_nativeRecording = useNativeWriter;
    m_recordingWriter.reset();
    if (!useNativeWriter) {
        emit recordingStartRequested(outputPath);
        return self && (m_recording || m_recordingStartPending);
    }

    auto writer = std::make_unique<MediaControllerRecordingWriter>(this);
    writer->setCallbacks(
        [self](const QString &path) {
            if (self)
                self->recordingDidStart(path);
        },
        [self](const QString &path) {
            if (self)
                self->recordingDidStop(path);
        },
        [self](const QString &message) {
            if (self)
                self->recordingDidFail(message);
        });
    m_recordingWriter = std::move(writer);
    QString code;
    QString message;
    if (!m_recordingWriter->start(outputPath, code, message)) {
        m_recordingStartPending = false;
        m_recordingPeer = nullptr;
        m_nativeRecording = false;
        m_recordingWriter.reset();
        return fail(code, message);
    }
    return self && (m_recording || m_recordingStartPending);
}

bool MediaController::stopRecording(const QString &reason)
{
    QPointer<MediaController> self(this);
    if (m_recordingStopPending)
        return true;
    if (!m_recording && !m_recordingStartPending)
        return false;
    if (!m_nativeRecording && receivers(SIGNAL(recordingStopRequested(QString))) == 0) {
        const QString message = tr("THE ACTIVE RECORDING CANNOT BE STOPPED");
        setError(ErrorDomain::Recording, QStringLiteral("recording_unavailable"), message);
        if (!self)
            return false;
        emit recordingFailed(message);
        return false;
    }

    ++m_recordingGeneration;
    m_recordingStopPending = true;
    if (m_nativeRecording) {
        if (!m_recordingWriter) {
            recordingDidFail(tr("THE ACTIVE RECORDING CANNOT BE STOPPED"));
            return false;
        }
        m_recordingWriter->stop();
    } else {
        emit recordingStopRequested(reason.isEmpty() ? QStringLiteral("user") : reason);
    }
    return true;
}

void MediaController::recordingDidStart(const QString &path)
{
    if (!m_recording && !m_recordingStartPending && !m_recordingStopPending)
        return;
    if (m_shuttingDown || m_recordingStopPending) {
        m_recordingStartPending = false;
        m_recordingStopPending = true;
        ++m_recordingGeneration;
        if (m_nativeRecording) {
            if (m_recordingWriter)
                m_recordingWriter->stop();
        } else {
            emit recordingStopRequested(m_shuttingDown ? QStringLiteral("shutdown")
                                                       : QStringLiteral("superseded"));
        }
        return;
    }
    if (!m_recordingStartPending || m_recording)
        return;
    if (path.isEmpty()) {
        recordingDidFail(tr("THE RECORDER DID NOT PROVIDE AN OUTPUT PATH"));
        return;
    }

    m_recordingStartPending = false;
    if (m_recordingPath != path) {
        m_recordingPath = path;
        emit recordingPathChanged();
    }
    m_recording = true;
    emit recordingChanged();
    emit recordingStarted(path);

    const quint64 generation = m_recordingGeneration;
    QTimer::singleShot(std::chrono::milliseconds{m_recordingCapMs}, this, [this, generation]() {
        if (m_recording && generation == m_recordingGeneration)
            stopRecording(QStringLiteral("max_duration"));
    });
}

void MediaController::recordingDidStop(const QString &path)
{
    if (!m_recording && !m_recordingStartPending && !m_recordingStopPending)
        return;
    const bool emitStopped = m_recording || m_recordingStopPending;
    const bool wasRecording = m_recording;
    ++m_recordingGeneration;
    m_recordingStartPending = false;
    m_recordingStopPending = false;
    m_recording = false;
    m_recordingPeer = nullptr;
    m_nativeRecording = false;
    if (wasRecording)
        emit recordingChanged();

    const QString finalPath = path.isEmpty() ? m_recordingPath : path;
    if (!finalPath.isEmpty() && m_recordingPath != finalPath) {
        m_recordingPath = finalPath;
        emit recordingPathChanged();
    }
    if (emitStopped)
        emit recordingStopped(finalPath);
}

void MediaController::recordingDidFail(const QString &message)
{
    if (!m_recording && !m_recordingStartPending && !m_recordingStopPending)
        return;
    const bool emitStopped = m_recording || m_recordingStopPending;
    const bool wasRecording = m_recording;
    const bool discardNativeOutput = m_nativeRecording && emitStopped;
    ++m_recordingGeneration;
    m_recordingStartPending = false;
    m_recordingStopPending = false;
    m_recording = false;
    m_recordingPeer = nullptr;
    m_nativeRecording = false;
    if (wasRecording)
        emit recordingChanged();
    if (discardNativeOutput && !m_recordingPath.isEmpty()) {
        m_recordingPath.clear();
        emit recordingPathChanged();
    }

    const QString reason = message.isEmpty() ? tr("RECORDING FAILED") : message;
    setError(ErrorDomain::Recording, QStringLiteral("recording_failed"), reason);
    if (emitStopped)
        emit recordingStopped(m_recordingPath);
    emit recordingFailed(reason);
}
