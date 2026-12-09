#include "DecartCppDriver.h"

#ifdef OMEGAMORPH_WITH_DECART
#include <decart/decart.h>
#include <livekit/livekit.h>

#include <QPainter>

#include <cstring>
#include <limits>
#include <optional>
#include <utility>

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

QImage DecartCppDriver::copyRemoteFrame(const livekit::VideoFrame &frame)
{
    const int width = frame.width();
    const int height = frame.height();
    if (width <= 0 || height <= 0 || frame.type() != livekit::VideoBufferType::RGBA || !frame.data())
        return {};
    if (width > std::numeric_limits<int>::max() / 4)
        return {};
    const size_t rowBytes = static_cast<size_t>(width) * 4;
    if (static_cast<size_t>(height) > std::numeric_limits<size_t>::max() / rowBytes)
        return {};
    const size_t frameBytes = rowBytes * static_cast<size_t>(height);
    if (frameBytes > static_cast<size_t>(std::numeric_limits<qsizetype>::max())
        || frame.dataSize() < frameBytes) {
        return {};
    }
    const QImage image(frame.data(), width, height, static_cast<int>(rowBytes),
                       QImage::Format_RGBA8888);
    return image.copy();
}

void DecartCppDriver::connect(const DecartConnectConfig &config, const DecartDriverCallbacks &callbacks)
{
    disconnect();

    const auto model = decart::models::realtime(config.model.toStdString());
    decart::ClientOptions clientOptions;
    clientOptions.apiKey = config.credential.toStdString();
    clientOptions.realtimeBaseUrl = config.baseUrl.toStdString();
    clientOptions.integration = "omegamorph-qt";
    auto client = std::make_unique<decart::Client>(clientOptions);
    auto source = std::make_shared<livekit::VideoSource>(model.width, model.height);
    auto callbackState = std::make_shared<CallbackState>(callbacks);

    decart::ConnectOptions options;
    options.model = model;
    if (!config.prompt.trimmed().isEmpty())
        options.initialState.prompt = decart::Prompt{config.prompt.toStdString(), config.enhance};
    if (!config.image.isEmpty())
        options.initialState.image = decart::ImageInput::fromBase64(config.image.toStdString());
    options.onConnectionState = [callbackState](decart::ConnectionState state) {
        if (!callbackState->m_active.load())
            return;
        // A reconnect/new generation must receive one fresh application frame
        // even when the camera content has not changed.
        callbackState->m_captureResetRequested.store(true);
        if (!callbackState->m_callbacks.onState)
            return;
        switch (state) {
        case decart::ConnectionState::Connecting:
            callbackState->m_callbacks.onState(QStringLiteral("connecting"));
            break;
        case decart::ConnectionState::Connected:
            callbackState->m_callbacks.onState(QStringLiteral("connected"));
            break;
        case decart::ConnectionState::Generating:
            callbackState->m_callbacks.onState(QStringLiteral("generating"));
            break;
        case decart::ConnectionState::Disconnected:
            callbackState->m_callbacks.onState(QStringLiteral("disconnected"));
            break;
        case decart::ConnectionState::Reconnecting:
            callbackState->m_callbacks.onState(QStringLiteral("reconnecting"));
            break;
        }
    };
    options.onError = [callbackState](const decart::Error &error) {
        if (callbackState->m_active.load() && callbackState->m_callbacks.onError)
            callbackState->m_callbacks.onError(QString::fromStdString(error.message), errorCode(error.code));
    };
    options.onQueuePosition = [callbackState](const decart::QueuePosition &queue) {
        if (callbackState->m_active.load() && callbackState->m_callbacks.onQueuePosition)
            callbackState->m_callbacks.onQueuePosition(queue.position, queue.queueSize);
    };
    options.onGenerationTick = [callbackState](const decart::GenerationTick &tick) {
        if (!callbackState->m_active.load())
            return;
        if (!callbackState->m_generationStartedSignaled.exchange(true)
            && callbackState->m_callbacks.onGenerationStarted) {
            callbackState->m_callbacks.onGenerationStarted();
        }
        if (callbackState->m_active.load() && callbackState->m_callbacks.onGenerationTick)
            callbackState->m_callbacks.onGenerationTick(tick.seconds);
    };
    options.onGenerationEnded = [callbackState](const decart::GenerationEnded &ended) {
        if (callbackState->m_active.load() && callbackState->m_callbacks.onGenerationEnded)
            callbackState->m_callbacks.onGenerationEnded(ended.seconds, QString::fromStdString(ended.reason));
    };
    options.onRemoteFrame = [callbackState](const livekit::VideoFrame &frame, std::int64_t) {
        if (!callbackState->m_active.load() || !callbackState->m_callbacks.onFrame)
            return;
        QImage image = copyRemoteFrame(frame);
        if (!image.isNull())
            callbackState->m_callbacks.onFrame(std::move(image));
    };

    {
        std::lock_guard lock(m_mutex);
        m_source = source;
        m_callbackState = callbackState;
        m_width = model.width;
        m_height = model.height;
        m_normalizedFrame = QImage();
        m_videoFrame.reset();
        m_hasCapturedFrame = false;
    }

    // Do not hold m_mutex across the blocking connect: SDK callbacks are allowed
    // to arrive synchronously, and captureFrame only needs the published source.
    std::shared_ptr<decart::RealtimeSession> session;
    std::optional<std::string> sessionId;
    try {
        auto connectedSession = client->realtime().connect(source, options);
        session = std::shared_ptr<decart::RealtimeSession>(std::move(connectedSession));
        if (session)
            sessionId = session->sessionId();
    } catch (...) {
        callbackState->m_active.store(false);
        std::lock_guard lock(m_mutex);
        if (m_callbackState == callbackState) {
            m_session.reset();
            m_source.reset();
            m_client.reset();
            m_callbackState.reset();
            m_width = 1280;
            m_height = 720;
            m_normalizedFrame = QImage();
            m_videoFrame.reset();
            m_hasCapturedFrame = false;
        }
        throw;
    }

    bool publishSession = false;
    {
        std::lock_guard lock(m_mutex);
        publishSession = m_callbackState == callbackState && callbackState->m_active.load();
        if (publishSession) {
            m_client = std::move(client);
            m_session = session;
        } else {
            callbackState->m_active.store(false);
        }
    }
    if (!publishSession) {
        // disconnect()/a newer connect won while this SDK call was in flight.
        if (session)
            session->disconnect();
        return;
    }

    if (sessionId && callbackState->m_active.load() && callbackState->m_callbacks.onSessionId)
        callbackState->m_callbacks.onSessionId(QString::fromStdString(*sessionId));
}

void DecartCppDriver::disconnect()
{
    std::unique_ptr<decart::Client> client;
    std::shared_ptr<decart::RealtimeSession> session;
    std::shared_ptr<livekit::VideoSource> source;
    std::shared_ptr<CallbackState> callbackState;
    {
        std::lock_guard lock(m_mutex);
        callbackState = std::move(m_callbackState);
        if (callbackState)
            callbackState->m_active.store(false);
        session = std::move(m_session);
        source = std::move(m_source);
        client = std::move(m_client);
        m_width = 1280;
        m_height = 720;
        m_normalizedFrame = QImage();
        m_videoFrame.reset();
        m_hasCapturedFrame = false;
    }

    // The source must outlive session teardown. CallbackState is also retained
    // until teardown releases the SDK closures; none of them contains `this`.
    // If Decart/LiveKit already has a callback in flight, it can finish after
    // disconnect() returns, but m_active prevents new deliveries and no driver
    // member is dereferenced. The SDK must keep an executing closure alive until
    // it returns; forcing that callback off its thread here could deadlock.
    if (session)
        session->disconnect();
    session.reset();
    source.reset();
    client.reset();
}

void DecartCppDriver::setPrompt(const QString &prompt, bool enhance)
{
    std::shared_ptr<decart::RealtimeSession> session;
    {
        std::lock_guard lock(m_mutex);
        session = m_session;
    }
    if (session)
        session->setPrompt(prompt.toStdString(), enhance);
}

void DecartCppDriver::setImage(const QString &base64Image, const QString &prompt, bool enhance)
{
    std::shared_ptr<decart::RealtimeSession> session;
    {
        std::lock_guard lock(m_mutex);
        session = m_session;
    }
    if (!session)
        return;
    decart::UpdateOptions options;
    if (!prompt.isEmpty())
        options.prompt = prompt.toStdString();
    options.enhance = enhance;
    session->setImage(decart::ImageInput::fromBase64(base64Image.toStdString()), options);
}

void DecartCppDriver::clearImage()
{
    std::shared_ptr<decart::RealtimeSession> session;
    {
        std::lock_guard lock(m_mutex);
        session = m_session;
    }
    if (session)
        session->setImage(std::nullopt);
}

bool DecartCppDriver::normalizeFrameInto(const QImage &image, int width, int height, QImage &normalized)
{
    if (image.isNull() || width <= 0 || height <= 0)
        return false;

    const QSize outputSize(width, height);
    if (normalized.size() != outputSize || normalized.format() != QImage::Format_RGBA8888)
        normalized = QImage(width, height, QImage::Format_RGBA8888);
    if (normalized.isNull())
        return false;

    const size_t rowBytes = static_cast<size_t>(width) * 4;
    if (image.size() == outputSize && image.format() == QImage::Format_RGBA8888) {
        for (int row = 0; row < height; ++row)
            std::memcpy(normalized.scanLine(row), image.constScanLine(row), rowBytes);
        return true;
    }

    const QSize scaledSize = image.size().scaled(outputSize, Qt::KeepAspectRatio);
    const QRect targetRect(QPoint((width - scaledSize.width()) / 2,
                                  (height - scaledSize.height()) / 2),
                           scaledSize);

    QPainter painter(&normalized);
    if (!painter.isActive())
        return false;
    painter.setCompositionMode(QPainter::CompositionMode_Source);
    painter.setRenderHint(QPainter::SmoothPixmapTransform, targetRect.size() != image.size());

    // Only clear exposed letterbox bars. drawImage writes every remaining pixel.
    if (targetRect.y() > 0) {
        painter.fillRect(QRect(0, 0, width, targetRect.y()), Qt::black);
        const int bottom = height - targetRect.y() - targetRect.height();
        if (bottom > 0)
            painter.fillRect(QRect(0, targetRect.y() + targetRect.height(), width, bottom), Qt::black);
    }
    if (targetRect.x() > 0) {
        painter.fillRect(QRect(0, 0, targetRect.x(), height), Qt::black);
        const int right = width - targetRect.x() - targetRect.width();
        if (right > 0)
            painter.fillRect(QRect(targetRect.x() + targetRect.width(), 0, right, height), Qt::black);
    }

    // Raster paint performs conversion and scaling directly into the reusable
    // RGBA canvas, without full-size scaled/converted QImage temporaries.
    painter.drawImage(targetRect, image);
    return true;
}

QImage DecartCppDriver::normalizeFrame(const QImage &image, int width, int height)
{
    QImage normalized;
    if (!normalizeFrameInto(image, width, height, normalized))
        return {};
    return normalized;
}

void DecartCppDriver::captureFrame(const QImage &image)
{
    std::lock_guard lock(m_mutex);
    if (!m_source || image.isNull())
        return;
    if (m_callbackState && m_callbackState->m_captureResetRequested.exchange(false))
        m_hasCapturedFrame = false;

    const QSize outputSize(m_width, m_height);
    const QImage *normalized = &image;
    if (image.size() != outputSize || image.format() != QImage::Format_RGBA8888) {
        if (!normalizeFrameInto(image, m_width, m_height, m_normalizedFrame))
            return;
        normalized = &m_normalizedFrame;
    }

    const size_t rowBytes = static_cast<size_t>(m_width) * 4;
    const size_t frameBytes = rowBytes * static_cast<size_t>(m_height);
    if (m_videoFrame
        && (m_videoFrame->width() != m_width || m_videoFrame->height() != m_height
            || m_videoFrame->dataSize() != frameBytes)) {
        m_videoFrame.reset();
        m_hasCapturedFrame = false;
    }
    if (!m_videoFrame) {
        m_videoFrame = std::make_unique<livekit::VideoFrame>(
            livekit::VideoFrame::create(m_width, m_height, livekit::VideoBufferType::RGBA));
    }
    if (!m_videoFrame->data() || m_videoFrame->dataSize() != frameBytes) {
        m_videoFrame.reset();
        m_hasCapturedFrame = false;
        return;
    }

    bool unchanged = m_hasCapturedFrame;
    for (int row = 0; unchanged && row < m_height; ++row) {
        unchanged = std::memcmp(m_videoFrame->data() + row * rowBytes,
                                normalized->constScanLine(row), rowBytes) == 0;
    }
    if (unchanged)
        return;

    // A failed SDK capture must not leave an unsent frame eligible for dedupe.
    m_hasCapturedFrame = false;
    for (int row = 0; row < m_height; ++row) {
        std::memcpy(m_videoFrame->data() + row * rowBytes,
                    normalized->constScanLine(row), rowBytes);
    }

    // LiveKit's blocking captureFrame(const VideoFrame&) borrows the owned
    // buffer only for the call, so this frame and its allocation can be reused.
    m_source->captureFrame(*m_videoFrame);
    m_hasCapturedFrame = true;
}
std::shared_ptr<DecartDriver> makeDecartCppDriver()
{
    return std::make_shared<DecartCppDriver>();
}
#endif // OMEGAMORPH_WITH_DECART
