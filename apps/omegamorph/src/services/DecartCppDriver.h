#pragma once

#include "DecartLiveKitSession.h"

#ifdef OMEGAMORPH_WITH_DECART
#include <atomic>
#include <memory>
#include <mutex>

std::shared_ptr<DecartDriver> makeDecartCppDriver();

namespace decart {
class Client;
class RealtimeSession;
}
namespace livekit {
class VideoFrame;
class VideoSource;
}

class DecartCppDriver final : public DecartDriver
{
public:
    DecartCppDriver() = default;
    ~DecartCppDriver() override;

    void connect(const DecartConnectConfig &config, const DecartDriverCallbacks &callbacks) override;
    void disconnect() override;
    void setPrompt(const QString &prompt, bool enhance) override;
    void setImage(const QString &base64Image, const QString &prompt, bool enhance) override;
    void clearImage() override;
    void captureFrame(const QImage &image) override;

    static QImage normalizeFrame(const QImage &image, int width, int height);
    static QImage copyRemoteFrame(const livekit::VideoFrame &frame);

private:
    struct CallbackState {
        explicit CallbackState(const DecartDriverCallbacks &callbacks)
            : m_callbacks(callbacks)
        {
        }

        const DecartDriverCallbacks m_callbacks;
        std::atomic<bool> m_active{true};
        std::atomic<bool> m_generationStartedSignaled{false};
        std::atomic<bool> m_captureResetRequested{true};
    };

    static bool normalizeFrameInto(const QImage &image, int width, int height, QImage &normalized);

    // SDK callbacks share only CallbackState, never the driver address. m_mutex
    // protects every remaining member, including scratch storage and SDK control
    // objects, against capture/control-thread overlap.
    mutable std::mutex m_mutex;
    std::unique_ptr<decart::Client> m_client;
    std::shared_ptr<decart::RealtimeSession> m_session;
    std::shared_ptr<livekit::VideoSource> m_source;
    std::shared_ptr<CallbackState> m_callbackState;
    int m_width = 1280;
    int m_height = 720;
    QImage m_normalizedFrame;
    std::unique_ptr<livekit::VideoFrame> m_videoFrame;
    bool m_hasCapturedFrame = false;
};
#endif // OMEGAMORPH_WITH_DECART
