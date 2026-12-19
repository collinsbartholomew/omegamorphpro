#include "DecartCppDriver.h"

#ifdef LIVEMORPH_WITH_DECART
#include <decart/decart.h>
#include <livekit/livekit.h>

#include <cstring>

namespace {
QString errorCode(const decart::ErrorCode &code)
{
    return QString::fromLatin1(decart::toString(code));
}
}

DecartCppDriver::~DecartCppDriver()
{
    disconnect();
}

void DecartCppDriver::connect(const DecartConnectConfig &config, const DecartDriverCallbacks &callbacks)
{
    m_generationStartedSignaled = false;
    decart::ClientOptions clientOptions;
    clientOptions.apiKey = config.credential.toStdString();
    clientOptions.realtimeBaseUrl = config.baseUrl.toStdString();
    clientOptions.integration = "livemorph-qt";
    m_client = std::make_unique<decart::Client>(clientOptions);

    const auto model = decart::models::realtime(config.model.toStdString());
    m_width = model.width;
    m_height = model.height;
    m_source = std::make_shared<livekit::VideoSource>(m_width, m_height);

    decart::ConnectOptions options;
    options.model = model;
    if (!config.prompt.trimmed().isEmpty())
        options.initialState.prompt = decart::Prompt{config.prompt.toStdString(), config.enhance};
    if (!config.image.isEmpty())
        options.initialState.image = decart::ImageInput::fromBase64(config.image.toStdString());
    options.onConnectionState = [callbacks](decart::ConnectionState state) {
        if (!callbacks.onState)
            return;
        switch (state) {
        case decart::ConnectionState::Connecting:
            callbacks.onState(QStringLiteral("connecting"));
            break;
        case decart::ConnectionState::Connected:
            callbacks.onState(QStringLiteral("connected"));
            break;
        case decart::ConnectionState::Generating:
            callbacks.onState(QStringLiteral("generating"));
            break;
        case decart::ConnectionState::Disconnected:
            callbacks.onState(QStringLiteral("disconnected"));
            break;
        case decart::ConnectionState::Reconnecting:
            callbacks.onState(QStringLiteral("reconnecting"));
            break;
        }
    };
    options.onError = [callbacks](const decart::Error &error) {
        if (callbacks.onError)
            callbacks.onError(QString::fromStdString(error.message), errorCode(error.code));
    };
    options.onQueuePosition = [callbacks](const decart::QueuePosition &queue) {
        if (callbacks.onQueuePosition)
            callbacks.onQueuePosition(queue.position, queue.queueSize);
    };
    options.onGenerationTick = [this, callbacks](const decart::GenerationTick &tick) {
        if (!m_generationStartedSignaled) {
            m_generationStartedSignaled = true;
            if (callbacks.onGenerationStarted)
                callbacks.onGenerationStarted();
        }
        if (callbacks.onGenerationTick)
            callbacks.onGenerationTick(tick.seconds);
    };
    options.onGenerationEnded = [callbacks](const decart::GenerationEnded &ended) {
        if (callbacks.onGenerationEnded)
            callbacks.onGenerationEnded(ended.seconds, QString::fromStdString(ended.reason));
    };
    options.onRemoteFrame = [callbacks](const livekit::VideoFrame &frame, std::int64_t) {
        if (!callbacks.onFrame)
            return;
        const int width = frame.width();
        const int height = frame.height();
        if (width <= 0 || height <= 0 || !frame.data())
            return;
        QImage image(frame.data(), width, height, width * 4, QImage::Format_RGBA8888);
        callbacks.onFrame(image.copy());
    };

    m_session = m_client->realtime().connect(m_source, options);
    if (callbacks.onSessionId) {
        const auto sessionId = m_session->sessionId();
        if (sessionId)
            callbacks.onSessionId(QString::fromStdString(*sessionId));
    }
}

void DecartCppDriver::disconnect()
{
    if (m_session) {
        m_session->disconnect();
        m_session.reset();
    }
    m_source.reset();
    m_client.reset();
}

void DecartCppDriver::setPrompt(const QString &prompt, bool enhance)
{
    if (m_session)
        m_session->setPrompt(prompt.toStdString(), enhance);
}

void DecartCppDriver::setImage(const QString &base64Image, const QString &prompt, bool enhance)
{
    if (!m_session)
        return;
    decart::UpdateOptions options;
    if (!prompt.isEmpty())
        options.prompt = prompt.toStdString();
    options.enhance = enhance;
    m_session->setImage(decart::ImageInput::fromBase64(base64Image.toStdString()), options);
}

void DecartCppDriver::clearImage()
{
    if (m_session)
        m_session->setImage(std::nullopt);
}

QImage DecartCppDriver::normalizeFrame(const QImage &image, int width, int height)
{
    if (image.isNull() || width <= 0 || height <= 0)
        return {};
    const QImage scaled = image.scaled(width, height, Qt::KeepAspectRatio, Qt::SmoothTransformation);
    QImage canvas(width, height, QImage::Format_RGBA8888);
    canvas.fill(Qt::black);
    const QImage converted = scaled.convertToFormat(QImage::Format_RGBA8888);
    const int x = (width - scaled.width()) / 2;
    const int y = (height - scaled.height()) / 2;
    for (int row = 0; row < scaled.height(); ++row)
        std::memcpy(canvas.scanLine(y + row) + x * 4, converted.constScanLine(row), static_cast<size_t>(scaled.width()) * 4);
    return canvas;
}

void DecartCppDriver::captureFrame(const QImage &image)
{
    if (!m_source)
        return;
    // Reuse the canvas and the native frame instead of allocating four
    // full-frame buffers per captured frame. The scaled/converted temporaries
    // are unavoidable because QImage::scaled and convertToFormat return new
    // images, but the canvas and the native frame are retained across frames.
    const QImage scaled = image.scaled(m_width, m_height, Qt::KeepAspectRatio, Qt::SmoothTransformation);
    if (m_normalizedFrame.width() != m_width || m_normalizedFrame.height() != m_height)
        m_normalizedFrame = QImage(m_width, m_height, QImage::Format_RGBA8888);
    m_normalizedFrame.fill(Qt::black);
    const QImage converted = scaled.convertToFormat(QImage::Format_RGBA8888);
    const int x = (m_width - scaled.width()) / 2;
    const int y = (m_height - scaled.height()) / 2;
    for (int row = 0; row < scaled.height(); ++row)
        std::memcpy(m_normalizedFrame.scanLine(y + row) + x * 4, converted.constScanLine(row), static_cast<size_t>(scaled.width()) * 4);
    if (m_videoFrame.data() == nullptr)
        m_videoFrame = livekit::VideoFrame::create(m_width, m_height, livekit::VideoBufferType::RGBA);
    const size_t rowBytes = static_cast<size_t>(m_width) * 4;
    for (int row = 0; row < m_height; ++row)
        std::memcpy(m_videoFrame.data() + row * rowBytes, m_normalizedFrame.constScanLine(row), rowBytes);
    m_source->captureFrame(m_videoFrame);
}
#else
namespace {
class UnavailableDecartCppDriver final : public DecartDriver
{
public:
    void connect(const DecartConnectConfig &, const DecartDriverCallbacks &callbacks) override
    {
        if (callbacks.onError)
            callbacks.onError(QStringLiteral("DECART C++ SDK SUPPORT IS NOT BUILT"),
                              QStringLiteral("decart_sdk_unavailable"));
    }
    void disconnect() override {}
    void setPrompt(const QString &, bool) override {}
    void setImage(const QString &, const QString &, bool) override {}
    void clearImage() override {}
    void captureFrame(const QImage &) override {}
};
}

std::shared_ptr<DecartDriver> makeDecartCppDriver()
{
    return std::make_shared<UnavailableDecartCppDriver>();
}
#endif

#ifdef LIVEMORPH_WITH_DECART
std::shared_ptr<DecartDriver> makeDecartCppDriver()
{
    return std::make_shared<DecartCppDriver>();
}
#endif
