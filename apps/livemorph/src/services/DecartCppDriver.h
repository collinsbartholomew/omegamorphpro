#pragma once

#include "DecartLiveKitSession.h"

std::shared_ptr<DecartDriver> makeDecartCppDriver();

#ifdef LIVEMORPH_WITH_DECART
namespace decart {
class Client;
class RealtimeSession;
}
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
    bool m_generationStartedSignaled = false;
};
#endif
