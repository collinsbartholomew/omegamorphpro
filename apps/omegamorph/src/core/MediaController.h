#pragma once

#include <QObject>
#include <QCameraDevice>
#include <QCameraFormat>
#include <QHash>
#include <QImage>
#include <QList>
#include <QPointer>
#include <QString>
#include <QStringList>
#include <QRunnable>
#include <QThreadPool>
#include <QUrl>
#include <QVariantList>
#include <QVariantMap>
#include <QVideoFrame>
#include <QVideoSink>
#include <QtGlobal>

#include <atomic>
#include <functional>
#include <memory>
#include <optional>
#include <vector>

class DecartLiveKitSession;
class MediaControllerCacheFile;
class MediaControllerRecordingWriter;
class QPermission;
class QCamera;
class QMediaCaptureSession;
class QMediaDevices;
class QMediaPlayer;
class QVideoSink;

// A pool task that owns itself for as long as it is relevant: the pool never
// destroys it (autoDelete off), the work pool is process-lifetime, and the
// controller releases its reference at shutdown. The run keeps a local
// reference so an early release by the controller cannot free the object while
// run() is still executing.
class PooledTask final : public QRunnable
{
public:
    void run() override
    {
        const auto running = m_running;
        m_running.reset();
        if (work)
            work();
    }

    std::function<void()> work;

private:
    std::shared_ptr<PooledTask> m_running;
    friend class MediaController;
};

class MediaController : public QObject
{
    Q_OBJECT

public:
    enum class Source { None, Camera, Upload, Example };
    Q_ENUM(Source)

    enum class ErrorDomain { None, Permission, Camera, Source, Peer, Recording, Sink };
    Q_ENUM(ErrorDomain)

    Q_PROPERTY(Source source READ source NOTIFY sourceChanged)
    Q_PROPERTY(QString sourceType READ sourceType NOTIFY sourceChanged)
    Q_PROPERTY(QUrl sourceUrl READ sourceUrl NOTIFY sourceChanged)
    Q_PROPERTY(bool sourceActive READ isSourceActive NOTIFY sourceActiveChanged)
    Q_PROPERTY(bool active READ isSourceActive NOTIFY sourceActiveChanged)
    Q_PROPERTY(bool cameraActive READ isCameraActive NOTIFY cameraActiveChanged)
    Q_PROPERTY(bool playing READ isPlaying NOTIFY playingChanged)
    Q_PROPERTY(qint64 position READ position NOTIFY positionChanged)
    Q_PROPERTY(qint64 duration READ duration NOTIFY durationChanged)
    Q_PROPERTY(QVariantList cameras READ cameras NOTIFY devicesChanged)
    Q_PROPERTY(QStringList availableDevices READ availableDevices NOTIFY devicesChanged)
    Q_PROPERTY(QStringList deviceIds READ deviceIds NOTIFY devicesChanged)
    Q_PROPERTY(int deviceCount READ deviceCount NOTIFY devicesChanged)
    Q_PROPERTY(QString currentDeviceId READ currentDeviceId WRITE setCurrentDeviceId NOTIFY currentDeviceChanged)
    Q_PROPERTY(QString currentDeviceName READ currentDeviceName NOTIFY currentDeviceChanged)
    Q_PROPERTY(bool mirrored READ mirrored WRITE setMirrored NOTIFY mirroredChanged)
    Q_PROPERTY(Qt::PermissionStatus cameraPermission READ cameraPermission NOTIFY permissionChanged)
    Q_PROPERTY(QString permissionStatus READ permissionStatus NOTIFY permissionChanged)
    Q_PROPERTY(bool cameraPermissionGranted READ isCameraPermissionGranted NOTIFY permissionChanged)
    Q_PROPERTY(Qt::PermissionStatus microphonePermission READ microphonePermission NOTIFY permissionChanged)
    Q_PROPERTY(QString microphonePermissionStatus READ microphonePermissionStatus NOTIFY permissionChanged)
    Q_PROPERTY(bool microphonePermissionGranted READ isMicrophonePermissionGranted NOTIFY permissionChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY lastErrorChanged)
    Q_PROPERTY(QString errorCode READ errorCode NOTIFY lastErrorChanged)
    Q_PROPERTY(ErrorDomain errorDomain READ errorDomain NOTIFY lastErrorChanged)
    Q_PROPERTY(QVideoSink *stageVideoSink READ stageVideoSink CONSTANT)
    Q_PROPERTY(QVideoSink *pipVideoSink READ pipVideoSink CONSTANT)
    Q_PROPERTY(bool peerRunning READ isPeerRunning NOTIFY peerRunningChanged)
    Q_PROPERTY(QString connectionState READ connectionState NOTIFY connectionStateChanged)
    Q_PROPERTY(QString iceState READ iceState NOTIFY iceStateChanged)
    Q_PROPERTY(QVariantMap peerStats READ peerStats NOTIFY statsChanged)
    Q_PROPERTY(bool recording READ isRecording NOTIFY recordingChanged)
    Q_PROPERTY(QString recordingPath READ recordingPath NOTIFY recordingPathChanged)

    explicit MediaController(QObject *parent = nullptr);
    ~MediaController() override;

    Source source() const { return m_source; }
    QString sourceType() const;
    QUrl sourceUrl() const { return m_sourceUrl; }
    bool isSourceActive() const { return m_sourceActive; }
    bool isCameraActive() const { return m_cameraActive; }
    bool isPlaying() const { return m_playing; }
    qint64 position() const { return m_position; }
    qint64 duration() const { return m_duration; }
    QVariantList cameras() const { return m_cameras; }
    QStringList availableDevices() const { return m_deviceNames; }
    QStringList deviceIds() const { return m_deviceIds; }
    int deviceCount() const { return m_deviceIds.size(); }
    QString currentDeviceId() const { return m_currentDeviceId; }
    QString currentDeviceName() const;
    bool mirrored() const { return m_mirrored; }
    Qt::PermissionStatus cameraPermission() const { return m_cameraPermission; }
    QString permissionStatus() const;
    bool isCameraPermissionGranted() const { return m_cameraPermission == Qt::PermissionStatus::Granted; }
    Qt::PermissionStatus microphonePermission() const { return m_microphonePermission; }
    QString microphonePermissionStatus() const;
    bool isMicrophonePermissionGranted() const { return m_microphonePermission == Qt::PermissionStatus::Granted; }
    QString lastError() const { return m_lastError; }
    QString errorCode() const { return m_errorCode; }
    ErrorDomain errorDomain() const { return m_errorDomain; }
    QVideoSink *stageVideoSink() const { return m_stageSink; }
    QVideoSink *pipVideoSink() const { return m_previewSink; }
    bool isPeerRunning() const { return m_peerRunning; }
    QString connectionState() const { return m_connectionState; }
    QString iceState() const { return m_iceState; }
    QVariantMap peerStats() const { return m_peerStats; }
    bool isRecording() const { return m_recording; }
    QString recordingPath() const { return m_recordingPath; }
    DecartLiveKitSession *peer() const;

    Q_INVOKABLE QString deviceIdAt(int index) const;
    Q_INVOKABLE QString deviceNameAt(int index) const;
    Q_INVOKABLE void refreshDevices();
    Q_INVOKABLE bool start();
    Q_INVOKABLE void stop();
    Q_INVOKABLE bool startCamera(const QString &deviceId = {});
    Q_INVOKABLE bool useCamera(const QString &deviceId = {});
    Q_INVOKABLE bool switchCamera(const QString &deviceId);
    Q_INVOKABLE void stopCamera();
    Q_INVOKABLE bool selectUpload(const QUrl &url);
    Q_INVOKABLE bool selectExample(const QUrl &url);
    Q_INVOKABLE QVariantMap inspectUpload(const QUrl &url) const;
    Q_INVOKABLE void clearSource();
    Q_INVOKABLE void play();
    Q_INVOKABLE void pause();
    Q_INVOKABLE void seek(qint64 positionMs);
    Q_INVOKABLE void requestCameraPermission();
    Q_INVOKABLE void requestMicrophonePermission();
    Q_INVOKABLE void refreshPermissions();
    Q_INVOKABLE bool openPermissionSettings();
    Q_INVOKABLE void clearError();

    bool selectUpload(const QString &pathOrUrl);
    bool selectExample(const QString &pathOrUrl);
    void setCurrentDeviceId(const QString &deviceId);
    void setMirrored(bool mirrored);
    QVideoFrame grabSourceFrame() const;
    QImage grabSourceImage() const;

    Q_INVOKABLE bool bindStageVideoOutput(QObject *videoOutput);
    Q_INVOKABLE bool bindPipVideoOutput(QObject *videoOutput);
    Q_INVOKABLE bool bindPiPVideoOutput(QObject *videoOutput);
    Q_INVOKABLE bool bindInputVideoOutput(QObject *videoOutput);
    Q_INVOKABLE void unbindStageVideoOutput();
    Q_INVOKABLE void unbindPipVideoOutput();
    Q_INVOKABLE void unbindPiPVideoOutput();
    Q_INVOKABLE void unbindInputVideoOutput();

    // Attaches the shared realtime session owned by SessionController. The
    // pointer is non-owning: MediaController never creates, starts, or deletes
    // the transport; connectToProxy on the session already started it.
    void setRealtimeSession(DecartLiveKitSession *session);
    Q_INVOKABLE bool startPeer(const QString &qualityPreset = QStringLiteral("high"));
    Q_INVOKABLE bool restartPeer();
    Q_INVOKABLE void stopPeer();
    Q_INVOKABLE void destroyPeer();
    bool createNativePeer(const QString &qualityPreset = QStringLiteral("high"));
    void destroyNativePeer();

    Q_INVOKABLE void addFrameConsumer();
    Q_INVOKABLE void removeFrameConsumer();

    Q_INVOKABLE bool startRecording(const QString &outputPath = {});
    Q_INVOKABLE bool stopRecording(const QString &reason = QStringLiteral("user"));
    Q_INVOKABLE void shutdown();

public slots:
    void recordingDidStart(const QString &path);
    void recordingDidStop(const QString &path = {});
    void recordingDidFail(const QString &message);

signals:
    void sourceChanged();
    void sourceActiveChanged();
    void cameraActiveChanged();
    void playingChanged();
    void positionChanged();
    void durationChanged();
    void devicesChanged();
    void currentDeviceChanged();
    void mirroredChanged();
    void permissionChanged();
    void lastErrorChanged();
    void error(const QString &message);
    void errorOccurred(const QString &message, const QString &code);
    void sourceFrameReady(const QVideoFrame &frame);
    void remoteFrameReady(const QImage &frame);
    void recordingFrameReady(const QImage &frame);
    void peerChanged();
    void peerRunningChanged();
    void connectionStateChanged();
    void iceStateChanged();
    void statsChanged();
    void statsUpdated(const QVariantMap &stats);
    void stallDetected();
    void peerErrorOccurred(const QString &message);
    void recordingChanged();
    void recordingPathChanged();
    void recordingStartRequested(const QString &outputPath);
    void recordingStopRequested(const QString &reason);
    void recordingStarted(const QString &path);
    void recordingStopped(const QString &path);
    void recordingFailed(const QString &message);

private:
    struct ResolvedSource {
        QUrl url;
        QString path;
    };

    struct PendingSourceResolution {
        Source source = Source::None;
        QUrl url;
        quint64 generation = 0;
        quint64 ticket = 0;
    };

    struct AsyncWorkState {
        std::atomic<bool> stopping{false};
        std::atomic<quint64> sourceGeneration{0};
    };

    bool selectMediaSource(Source source, const QUrl &url);
    static bool resolveMediaSource(const QUrl &url, ResolvedSource &resolved,
                                   QString &code, QString &message,
                                   std::function<bool()> cancelled = {});
    void startSourceResolution(PendingSourceResolution request);
    std::shared_ptr<PooledTask> startPooledTask(std::function<void()> work);
    void releasePooledTasks();
    void startPlayer(const ResolvedSource &resolved);
    void startDeviceRefresh();
    void applyDeviceInputs(const QList<QCameraDevice> &inputs,
                           const QCameraDevice &defaultInput,
                           const QHash<QString, QCameraFormat> &formats);
    void advanceSourceGeneration();
    bool beginCamera(quint64 generation);
    void destroyCamera();
    void destroyPlayer();
    void setSource(Source source, const QUrl &url = {}, const QString &path = {});
    void setSourceActive(bool active);
    void setCameraActive(bool active);
    void setPlaying(bool playing);
    void setError(ErrorDomain domain, const QString &code, const QString &message);
    virtual Qt::PermissionStatus queryPermission(const QPermission &permission) const;
    void updatePermission(Qt::PermissionStatus status);
    void updateMicrophonePermission(Qt::PermissionStatus status);
    void continuePermissionStart();
    void onInputFrame(const QVideoFrame &frame);
    void clearInputFrames();
    void wirePeer(DecartLiveKitSession *peer, quint64 generation);
    bool detachSession(bool keepDestroyedMonitor = false);
    void onPeerDestroyed();
    void syncPeerState();
    void setPeerRunning(bool running);
    void setConnectionState(const QString &state);
    void setIceState(const QString &state);
    bool bindOutput(QObject *videoOutput, QPointer<QVideoSink> &target,
                    const QPointer<QVideoSink> &otherA, const QPointer<QVideoSink> &otherB);
    static QUrl urlFromString(const QString &pathOrUrl);

    QMediaDevices *m_mediaDevices = nullptr;
    QMediaCaptureSession *m_captureSession = nullptr;
    QCamera *m_camera = nullptr;
    QMediaPlayer *m_player = nullptr;
    QVideoSink *m_captureSink = nullptr;
    QVideoSink *m_stageSink = nullptr;
    QVideoSink *m_previewSink = nullptr;
    QPointer<QVideoSink> m_stageOutputSink;
    QPointer<QVideoSink> m_pipOutputSink;
    QPointer<QVideoSink> m_inputOutputSink;

    Source m_source = Source::None;
    QUrl m_sourceUrl;
    QString m_sourcePath;
    std::shared_ptr<MediaControllerCacheFile> m_sourceCacheFile;
    QStringList m_deviceIds;
    QStringList m_deviceNames;
    QVariantList m_cameras;
    QList<QCameraDevice> m_videoInputs;
    QHash<QString, QCameraFormat> m_cameraFormats;
    QString m_currentDeviceId;
    quint64 m_deviceGeneration = 0;
    bool m_deviceTaskActive = false;
    bool m_deviceRefreshQueued = false;
    bool m_deviceSnapshotReady = false;
    bool m_sourceActive = false;
    bool m_cameraActive = false;
    bool m_cameraWanted = false;
    bool m_pendingPermissionStart = false;
    bool m_playing = false;
    bool m_mirrored = true;
    bool m_shuttingDown = false;
    qint64 m_position = 0;
    qint64 m_duration = 0;
    quint64 m_sourceGeneration = 0;
    std::optional<PendingSourceResolution> m_pendingSourceResolution;
    quint64 m_activeSourceTicket = 0;
    quint64 m_activeSourceGeneration = 0;
    quint64 m_nextSourceTicket = 0;
    std::shared_ptr<AsyncWorkState> m_asyncWorkState = std::make_shared<AsyncWorkState>();
    std::shared_ptr<QThreadPool> m_workPool;
    std::vector<std::shared_ptr<PooledTask>> m_pooledTasks;
    Qt::PermissionStatus m_cameraPermission = Qt::PermissionStatus::Undetermined;
    Qt::PermissionStatus m_microphonePermission = Qt::PermissionStatus::Undetermined;

    QString m_lastError;
    QString m_errorCode;
    ErrorDomain m_errorDomain = ErrorDomain::None;

    QPointer<DecartLiveKitSession> m_peer;
    QString m_qualityPreset = QStringLiteral("high");
    bool m_peerRunning = false;
    QString m_connectionState = QStringLiteral("new");
    QString m_iceState = QStringLiteral("new");
    QVariantMap m_peerStats;
    quint64 m_peerGeneration = 0;
    bool m_peerCaptureEnabled = false;

    std::atomic<int> m_frameConsumers{0};
    bool m_recording = false;
    bool m_recordingStartPending = false;
    bool m_recordingStopPending = false;
    QString m_recordingPath;
    quint64 m_recordingGeneration = 0;
    QPointer<DecartLiveKitSession> m_recordingPeer;
    std::unique_ptr<MediaControllerRecordingWriter> m_recordingWriter;
    bool m_nativeRecording = false;
    qint64 m_recordingCapMs = kMaximumRecordingDurationMs;

    static constexpr qint64 kMaximumSourceBytes = 500LL * 1024LL * 1024LL;
    static constexpr qint64 kMaximumRecordingDurationMs = 5LL * 60 * 1000;

    // The integration test drives the recording state machine and accelerates the
    // duration cap; production defaults and the public API remain unchanged.
    friend class MediaControllerIntegrationTest;
    friend class RecoveryRemediationTest;
};
