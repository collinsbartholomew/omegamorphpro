#pragma once

#include <QObject>
#include <QTemporaryDir>
#include <QVideoSink>

#include <atomic>
#include <memory>

#include "services/DecartLiveKitSession.h"

// Stand-in for a QML VideoOutput: MediaController binds outputs by reading
// their "videoSink" property, exactly like qml/components/VideoSurface.qml.
class FakeVideoOutput : public QObject
{
    Q_OBJECT
public:
    explicit FakeVideoOutput(QObject *parent = nullptr)
        : QObject(parent), m_sink(new QVideoSink(this))
    {
    }

    Q_PROPERTY(QVideoSink *videoSink READ videoSink CONSTANT)
    QVideoSink *videoSink() const { return m_sink; }

private:
    QVideoSink *m_sink = nullptr;
};

// Loopback DecartDriver: no network, no LiveKit SDK. Records transport calls
// and lets the test inject remote state/frames through the driver callbacks.
class FakeDecartDriver : public DecartDriver
{
public:
    void connect(const DecartConnectConfig &config, const DecartDriverCallbacks &callbacks) override
    {
        lastConfig = config;
        m_callbacks = callbacks;
        connectCount.fetch_add(1, std::memory_order_release);
    }
    void disconnect() override { disconnectCount.fetch_add(1, std::memory_order_relaxed); }
    void setPrompt(const QString &, bool) override
    {
        promptCount.fetch_add(1, std::memory_order_relaxed);
    }
    void setImage(const QString &, const QString &, bool) override {}
    void clearImage() override {}
    void captureFrame(const QImage &image) override
    {
        captureCount.fetch_add(1, std::memory_order_relaxed);
        lastCaptured = image;
    }

    void emitState(const QString &state)
    {
        if (m_callbacks.onState)
            m_callbacks.onState(state);
    }
    void emitFrame(const QImage &image)
    {
        if (m_callbacks.onFrame)
            m_callbacks.onFrame(image);
    }
    void emitError(const QString &message, const QString &code)
    {
        if (m_callbacks.onError)
            m_callbacks.onError(message, code);
    }

    std::atomic<int> connectCount{0};
    std::atomic<int> disconnectCount{0};
    std::atomic<int> captureCount{0};
    std::atomic<int> promptCount{0};
    DecartConnectConfig lastConfig;
    QImage lastCaptured;

private:
    DecartDriverCallbacks m_callbacks;
};

// Deterministic, offscreen integration coverage for MediaController. No live
// camera and no real WebRTC: the shared DecartLiveKitSession is driven through
// a fake DecartDriver, and camera coverage is limited to selection error
// paths. The recording state machine is exercised through the public recorder
// slots; native-writer tests instead use the public controller API and inspect
// encoded MP4 output with FFmpeg. The test is a friend of MediaController and
// may accelerate the production duration cap (same pattern as RealtimeSignaling's test seam;
// production defaults and the public API are unchanged).
class MediaControllerIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase();
    void cameraSelectionErrors();
    void microphonePermissionContract();
    void uploadExampleSelectionAndErrors();
    void inspectionIsSideEffectFreeAndCapped();
    void playbackState();
    void sinkOwnershipAndLifecycle();
    void mirrorBehavior();
    void sharedSessionAttachment();
    void remoteFrameFanoutAndRecordingPath();
    void inputFramesReachAttachedSession();
    void noDuplicateOwnershipAndRestart();
    void recordingStateMachine();
    void nativeRecordingWritesEncodedOutput();
    void nativeRecordingDurationCap();
    void nativeRecordingFailureCleansOutput();
    void nativeRecordingExternalSessionIsolation();
    void externalSessionDestructionIsSafe();
    void shutdownIsIdempotent();

private:
    bool ensurePlayableClip();
    // Connects the session's worker to the fake driver and reports the
    // "connected" state so the session is running without any network.
    bool startFakeSession(DecartLiveKitSession &session,
                          const std::shared_ptr<FakeDecartDriver> &driver);

    QTemporaryDir m_dir;
    QString m_fakePath;   // small valid-suffix file; enough for selection tests
    QString m_clipPath;   // gst-launch generated 1 s WebM; empty if unavailable
};
