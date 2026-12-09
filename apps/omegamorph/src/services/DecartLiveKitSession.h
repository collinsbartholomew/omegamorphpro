#pragma once

#include <QImage>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QVideoFrame>
#include <QVideoSink>
#include <QVariantMap>

#include <atomic>
#include <condition_variable>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>

struct DecartConnectConfig {
    QString baseUrl;
    QString credential;
    QString model;
    QString tier;
    QString intentId;
    QString prompt;
    QString image;
    bool enhance = true;
    int width = 1280;
    int height = 720;
    int fps = 30;
};

struct DecartDriverCallbacks {
    std::function<void(const QString &)> onState;
    std::function<void(const QString &, const QString &)> onError;
    std::function<void(const QString &)> onSessionId;
    std::function<void(const QImage &)> onFrame;
    std::function<void(int, int)> onQueuePosition;
    std::function<void()> onGenerationStarted;
    std::function<void(double)> onGenerationTick;
    std::function<void(double, const QString &)> onGenerationEnded;
};

class DecartDriver {
public:
    virtual ~DecartDriver() = default;
    virtual void connect(const DecartConnectConfig &config, const DecartDriverCallbacks &callbacks) = 0;
    virtual void disconnect() = 0;
    virtual void setPrompt(const QString &prompt, bool enhance) = 0;
    virtual void setImage(const QString &base64Image, const QString &prompt, bool enhance) = 0;
    virtual void clearImage() = 0;
    virtual void captureFrame(const QImage &image) = 0;
};

class DecartLiveKitSession : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool connected READ isConnected NOTIFY connectedChanged)
    Q_PROPERTY(QString sessionId READ sessionId NOTIFY sessionIdChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY errorOccurred)
    Q_PROPERTY(bool generating READ isGenerating NOTIFY generatingChanged)
    Q_PROPERTY(double generationSeconds READ generationSeconds NOTIFY generationSecondsChanged)
    Q_PROPERTY(bool running READ isRunning NOTIFY runningChanged)

public:
    using DriverFactory = std::function<std::shared_ptr<DecartDriver>()>;

    explicit DecartLiveKitSession(QObject *parent = nullptr);
    ~DecartLiveKitSession() override;

    void setDriverFactory(DriverFactory factory);
    bool isConnected() const;
    bool isRunning() const;
    bool isGenerating() const;
    double generationSeconds() const;
    QString sessionId() const { return m_sessionId; }
    QString lastError() const { return m_lastError; }
    QVideoSink *videoSink() const { return m_sink; }
    QString connectionState() const { return m_state; }
    // Legacy API compatibility only: Decart/LiveKit owns ICE internally and
    // exposes no ICE state machine. Use connectionState() for real telemetry.
    QString iceState() const { return QStringLiteral("unavailable"); }

    void addAuxSink(QVideoSink *sink);
    void removeAuxSink(QVideoSink *sink);
    void setQualityPreset(const QString &preset);
    void beginShutdown();
    void start();
    void stop();
    void pushFrame(const QVideoFrame &frame);

public slots:
    void connectToProxy(const QString &wsBaseUrl, const QString &token, const QString &model,
                        const QString &tier = {}, const QString &intentSessionId = {});
    void disconnectFromProxy();
    void setAutoReconnect(bool enabled);
    void setTokenProvider(std::function<QString()> provider);
    void sendPrompt(const QString &prompt, bool enhancePrompt = true);
    void sendSetImage(const QString &base64Image, const QString &prompt = {}, bool enhancePrompt = true);
    void sendClearImage();

signals:
    void connectedChanged();
    void sessionIdChanged();
    void runningChanged();
    void videoSinkChanged();
    void errorOccurred(const QString &message, const QString &code);
    void reconnecting(int delayMs);
    void generatingChanged();
    void generationSecondsChanged();
    void generationStarted();
    void generationTick(double seconds);
    void generationEnded(double seconds, const QString &reason);
    void queuePositionChanged(int position, int queueSize);
    void promptAck(bool success, const QString &error);
    void setImageAck(bool success, const QString &error);
    void connectionStateChanged();
    // Retained for source compatibility; never emitted without ICE telemetry.
    void iceStateChanged();
    void statsUpdated(const QVariantMap &stats);
    void stallDetected();
    void frameReady(const QImage &image);

private:
    using Job = std::function<void()>;
    struct CallbackLifetime;
    struct DriverHolder;
    struct ThreadState;
    struct QueuedJob {
        Job callback;
        quint64 generation = 0;
    };
    enum class OutboundKind { Prompt, SetImage, ClearImage };
    struct OutboundJob {
        OutboundKind kind;
        QueuedJob queued;
    };

    void postLifecycle(quint64 generation, Job job);
    void postOutbound(OutboundKind kind, quint64 generation, Job job);
    static void workerMain(std::shared_ptr<ThreadState> state);
    static void connectDriver(const std::shared_ptr<ThreadState> &state,
                              const DecartConnectConfig &config, quint64 generation,
                              const DriverFactory &factory);
    static void startCapture(const std::shared_ptr<ThreadState> &state,
                             const std::shared_ptr<DriverHolder> &driver, quint64 generation);
    static void captureMain(std::shared_ptr<ThreadState> state,
                            std::shared_ptr<DriverHolder> driver, quint64 generation);
    void requestCaptureStop(quint64 generation = 0);
    static void requestCaptureStop(const std::shared_ptr<ThreadState> &state, quint64 generation);
    static void stopCapture(const std::shared_ptr<ThreadState> &state);
    static std::shared_ptr<DriverHolder> currentDriver(const std::shared_ptr<ThreadState> &state,
                                                       quint64 generation = 0);
    static void disconnectDriver(const std::shared_ptr<DriverHolder> &driver, bool asynchronous);
    static std::shared_ptr<DriverHolder> takeDriver(const std::shared_ptr<ThreadState> &state);
    static void reportError(const std::shared_ptr<ThreadState> &state, const QString &message,
                            const QString &code, quint64 generation);
    void deliverFrame(const QImage &image, quint64 generation);
    void flushRemoteFrame();
    void clearPendingFrames(quint64 generation);
    void setState(const QString &state, quint64 generation = 0);
    void setError(const QString &message, const QString &code, quint64 generation = 0,
                  bool terminal = true);

    std::shared_ptr<CallbackLifetime> m_callbackLifetime;
    std::shared_ptr<ThreadState> m_threadState;
    DriverFactory m_factory;
    mutable std::mutex m_factoryMutex;
    QString m_sessionId;
    QString m_lastError;
    QString m_state = QStringLiteral("disconnected");
    QString m_qualityPreset;
    DecartConnectConfig m_config;
    std::function<QString()> m_tokenProvider;

    QPointer<QVideoSink> m_sink;
    QList<QPointer<QVideoSink>> m_auxSinks;
    mutable std::mutex m_sinkMutex;

    QString m_pendingPrompt;
    bool m_pendingEnhance = true;
    QString m_pendingImage;
    bool m_pendingImageEnhance = true;
    quint64 m_revision = 0;
    quint64 m_promptRevision = 0;
    quint64 m_imageRevision = 0;

    QImage m_remoteFrame;
    QByteArray m_remoteFrameDigest;
    QByteArray m_pendingRemoteFrameDigest;
    quint64 m_remoteFrameGeneration = 0;
    bool m_remoteFramePending = false;
    bool m_remoteFrameQueued = false;
    std::mutex m_remoteFrameMutex;
};
