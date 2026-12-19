#pragma once

#include "DecartLiveKitSession.h"

std::shared_ptr<DecartDriver> makeDecartCppDriver();

#ifdef LIVEMORPH_WITH_DECART
namespace decart {
class Client;
class RealtimeSession;
}
#include <livekit/video_frame.h>
namespace livekit {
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

private:
    std::unique_ptr<decart::Client> m_client;
    std::unique_ptr<decart::RealtimeSession> m_session;
    std::shared_ptr<livekit::VideoSource> m_source;
    int m_width = 1280;
    int m_height = 720;
    // Reused per-frame buffers: allocating a scaled image, a converted image,
    // an RGBA canvas and a native VideoFrame on every captured frame at 30 FPS
    // is the dominant allocation cost of the driver.
    QImage m_normalizedFrame;
    livekit::VideoFrame m_videoFrame;
    bool m_generationStartedSignaled = false;
};
#endif
