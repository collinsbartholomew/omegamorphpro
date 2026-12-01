#pragma once

#include <QImage>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QTimer>
#include <QVideoFrame>
#include <QVideoSink>
#include <QVariantMap>

#include <atomic>
#include <chrono>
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
    bool isConnected() const { return m_connected.load(); }
    bool isRunning() const { return m_running.load(); }
    bool isGenerating() const { return m_generating.load(); }
    double generationSeconds() const { return m_generationSeconds.load(); }
    QString sessionId() const { return m_sessionId; }
    QString lastError() const { return m_lastError; }
    QVideoSink *videoSink() const { return m_sink; }
    QString connectionState() const { return m_state; }
    QString iceState() const { return m_state; }

    void addAuxSink(QVideoSink *sink);
    void removeAuxSink(QVideoSink *sink);
    void setQualityPreset(const QString &preset);
    void beginShutdown() { m_shuttingDown = true; }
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
    void iceStateChanged();
    void statsUpdated(const QVariantMap &stats);
    void stallDetected();
    void frameReady(const QImage &image);

private:
    using Job = std::function<void()>;
    struct QueuedJob {
        Job callback;
        quint64 generation = 0;
        QString credential;
    };

    void post(Job job);
    void workerMain();
    void connectDriver(const DecartConnectConfig &config, quint64 generation);
    void startCapture(const std::shared_ptr<DecartDriver> &driver, quint64 generation,
                      const QString &credential);
    void captureMain(std::shared_ptr<DecartDriver> driver, quint64 generation, QString credential);
    void requestCaptureStop();
    void stopCapture();
    void reportError(const QString &message, const QString &code, quint64 generation,
                     const QString &credential);
    bool isCurrentTarget(quint64 generation, quint64 targetRevision) const;
    void queueTargetAck(bool setImage, bool success, const QString &error,
                        quint64 generation, quint64 targetRevision);
    void deliverFrame(const QImage &image, quint64 generation);
    void flushRemoteFrame();
    void resetRemoteActivity();
    void monitorRemoteFrames();
    void setState(const QString &state);
    void setError(const QString &message, const QString &code);
    static std::shared_ptr<DecartDriver> defaultDriver();

    DriverFactory m_factory;
    std::shared_ptr<DecartDriver> m_driver;
    std::thread m_worker;
    bool m_workerStop = false;
    std::mutex m_jobMutex;
    std::condition_variable m_jobCondition;
    std::deque<QueuedJob> m_jobs;

    std::atomic<bool> m_connected{false};
    std::atomic<bool> m_running{false};
    std::atomic<bool> m_generating{false};
    std::atomic<double> m_generationSeconds{0.0};
    std::atomic<quint64> m_generation{0};
    QString m_sessionId;
    QString m_lastError;
    QString m_state = QStringLiteral("disconnected");
    QString m_qualityPreset;
    bool m_shuttingDown = false;
    DecartConnectConfig m_config;
    std::function<QString()> m_tokenProvider;

    QVideoSink *m_sink = nullptr;
    QList<QPointer<QVideoSink>> m_auxSinks;
    mutable std::mutex m_sinkMutex;

    // GUI requests and worker completions share this target state. The mutex is
    // only held for short snapshots/updates, never across a driver call or ack.
    // The revision makes an older blocked operation stale as soon as a newer
    // target is accepted, even when the transport generation is unchanged.
    mutable std::mutex m_targetMutex;
    quint64 m_targetRevision = 0;
    QString m_pendingPrompt;
    bool m_pendingEnhance = true;
    QString m_pendingImage;
    bool m_pendingImageEnhance = true;
    QString m_lastPrompt;
    QString m_lastImage;

    std::thread m_captureThread;
    bool m_captureStop = false;
    QVideoFrame m_captureFrame;
    std::chrono::steady_clock::time_point m_captureFrameUpdated{};
    std::mutex m_captureMutex;
    std::condition_variable m_captureCondition;

    QImage m_remoteFrame;
    quint64 m_remoteFrameGeneration = 0;
    bool m_remoteFramePending = false;
    bool m_remoteFrameQueued = false;
    std::mutex m_remoteFrameMutex;

    QTimer m_remoteMonitorTimer;
    quint64 m_remoteFramesTotal = 0;
    quint64 m_remoteStatsFrames = 0;
    std::chrono::steady_clock::time_point m_lastRemoteFrameAt{};
    std::chrono::steady_clock::time_point m_remoteStatsAt{};
    bool m_remoteStallEmitted = false;
};
