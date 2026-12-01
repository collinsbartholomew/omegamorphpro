#include <decart/decart.h>
#include <livekit/livekit.h>
#include "services/DecartCppDriver.h"

#include <QCoreApplication>
#include <QElapsedTimer>
#include <QImage>
#include <QPainter>
#include <QThread>
#include <QAtomicInt>
#include <QRegularExpression>
#include <QScopeGuard>
#include <atomic>
#include <iostream>

namespace {
QImage syntheticFrame(int index, int width, int height)
{
    QImage image(width, height, QImage::Format_RGBA8888);
    image.fill(QColor(18, 24, 48));
    QPainter painter(&image);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.fillRect(0, height * 3 / 4, width, height / 4, QColor(24, 120, 88));
    painter.setPen(Qt::NoPen);
    painter.setBrush(QColor(40, 160, 220));
    painter.drawEllipse(width / 8, height / 8, width / 4, height / 4);
    painter.setBrush(QColor(220, 80, 70));
    painter.drawRect(width / 2, height / 5, width / 4, height / 3);
    painter.setBrush(QColor(230, 190, 60));
    painter.drawEllipse(width * 3 / 5, height / 3, width / 5, height / 5);
    painter.setBrush(QColor(90, 60, 160));
    painter.drawRect((index % 8) * width / 12, height / 2, width / 10, height / 4);
    return image;
}

int runSustained(const DecartConnectConfig &config, const QString &output, qint64 durationMs)
{
    auto session = std::make_unique<DecartLiveKitSession>();
    bool failed = false;
    bool runningAtEnd = false;
    int remoteFrames = 0;
    double generationSeconds = 0.0;
    QImage firstRemote;
    QImage lastRemote;
    QString generationEndReason;
    QObject::connect(session.get(), &DecartLiveKitSession::connectionStateChanged, session.get(), [&session]() {
        std::cout << "STATE " << session->connectionState().toStdString() << '\n' << std::flush;
    });
    QObject::connect(session.get(), &DecartLiveKitSession::sessionIdChanged, session.get(), [&session]() {
        std::cout << "SESSION " << session->sessionId().toStdString() << '\n' << std::flush;
    });
    QObject::connect(session.get(), &DecartLiveKitSession::errorOccurred, session.get(),
        [&](const QString &message, const QString &code) {
            failed = true;
            QString sanitized = message;
            sanitized.replace(config.credential, QStringLiteral("<redacted>"));
            sanitized.replace(QRegularExpression(QStringLiteral("(api_key|token)=([^&\\s]+)")),
                              QStringLiteral("\\1=<redacted>"));
            std::cerr << "ERROR " << code.toStdString() << " " << sanitized.toStdString() << '\n' << std::flush;
        });
    QObject::connect(session.get(), &DecartLiveKitSession::generationTick, session.get(), [&](double seconds) {
        generationSeconds = seconds;
        std::cout << "GENERATION_SECONDS " << seconds << '\n' << std::flush;
    });
    QObject::connect(session.get(), &DecartLiveKitSession::generationEnded, session.get(),
        [&](double seconds, const QString &reason) {
            generationSeconds = seconds;
            generationEndReason = reason;
            std::cout << "GENERATION_ENDED " << reason.toStdString() << '\n' << std::flush;
        });
    QObject::connect(session.get(), &DecartLiveKitSession::frameReady, session.get(), [&](const QImage &image) {
        if (firstRemote.isNull())
            firstRemote = image;
        lastRemote = image;
        ++remoteFrames;
    });

    QElapsedTimer timer;
    timer.start();
    session->connectToProxy(config.baseUrl, config.credential, config.model, config.tier);
    int index = 0;
    bool promptChanged = false;
    while (!failed && timer.elapsed() < durationMs) {
        if (!promptChanged && timer.elapsed() >= 5000) {
            promptChanged = true;
            std::cout << "PROMPT_UPDATE\n" << std::flush;
            session->sendPrompt(QStringLiteral("a neon cyberpunk city with moving lights"), false);
        }
        session->pushFrame(QVideoFrame(syntheticFrame(index++, config.width, config.height)));
        QCoreApplication::processEvents();
        QThread::msleep(33);
    }
    runningAtEnd = session->isRunning();
    session->stop();
    QCoreApplication::processEvents();
    session.reset();

    if (lastRemote.isNull()) {
        std::cerr << "NO_REMOTE_FRAME\n" << std::flush;
        return 4;
    }
    const QString firstOutput = output + QStringLiteral(".first.png");
    if (!firstRemote.save(firstOutput) || !lastRemote.save(output)) {
        std::cerr << "SAVE_FAILED\n" << std::flush;
        return 5;
    }
    std::cout << "REMOTE_FRAMES " << remoteFrames << '\n';
    std::cout << "REMOTE_FRAME " << lastRemote.width() << "x" << lastRemote.height() << '\n';
    std::cout << "GENERATION_SECONDS_FINAL " << generationSeconds << '\n';
    std::cout << "GENERATION_END_REASON " << generationEndReason.toStdString() << '\n';
    std::cout << "RUNNING_AT_END " << (runningAtEnd ? 1 : 0) << '\n';
    std::cout << "OUTPUT_CHANGED " << (firstRemote != lastRemote ? 1 : 0) << '\n';
    std::cout << "SAVED " << output.toStdString() << '\n';
    if (failed)
        return 3;
    if (!runningAtEnd)
        return 7;
    if (remoteFrames < 2 || firstRemote == lastRemote)
        return 8;
    if (durationMs >= 60000 && generationSeconds < static_cast<double>(durationMs) / 2000.0)
        return 9;
    return 0;
}
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    livekit::initialize(livekit::LogLevel::Warn);
    const auto livekitShutdown = qScopeGuard([]() { livekit::shutdown(); });
    const QByteArray credential = qgetenv("DECART_API_KEY");
    if (credential.isEmpty()) {
        std::cerr << "DECART_API_KEY is required\n";
        return 2;
    }
    const QString model = qEnvironmentVariable("DECART_DEFAULT_MODEL", "lucy-2.6");
    DecartConnectConfig config;
    config.baseUrl = qEnvironmentVariable("DECART_REALTIME_BASE_URL", "wss://api.decart.ai");
    if (qEnvironmentVariableIsSet("DECART_REALTIME_BASE_URL")) {
        config.credential = QString::fromUtf8(credential);
        std::cout << "TOKEN_PROVIDED\n" << std::flush;
    } else {
        try {
            decart::ClientOptions tokenOptions;
            tokenOptions.apiKey = credential.toStdString();
            decart::Client tokenClient(tokenOptions);
            decart::CreateTokenOptions tokenRequest;
            tokenRequest.expiresIn = 300;
            tokenRequest.allowedModels = {model.toStdString()};
            const auto ephemeral = tokenClient.tokens().create(tokenRequest);
            config.credential = QString::fromStdString(ephemeral.apiKey);
            std::cout << "TOKEN_MINTED\n" << std::flush;
        } catch (const decart::Exception &error) {
            QString sanitized = QString::fromUtf8(error.what());
            sanitized.replace(credential, QByteArrayLiteral("<redacted>"));
            sanitized.replace(QRegularExpression(QStringLiteral("(api_key|token)=([^&\\s]+)")),
                              QStringLiteral("\\1=<redacted>"));
            std::cerr << "TOKEN_ERROR " << decart::toString(error.code()) << " " << sanitized.toStdString() << '\n' << std::flush;
            return 6;
        }
    }
    config.model = model;
    config.prompt = QStringLiteral("a vibrant watercolor landscape with flowing colors");
    config.enhance = true;
    config.width = 1280;
    config.height = 720;
    config.fps = 30;
    const QString output = argc > 1 ? QString::fromLocal8Bit(argv[1])
                                    : QStringLiteral("apps/livemorph/build-audit/livekit-actual-frame.png");
    const qint64 sustainedDurationMs = qEnvironmentVariableIntValue("LIVEMORPH_PROBE_DURATION_MS");
    if (sustainedDurationMs > 0)
        return runSustained(config, output, sustainedDurationMs);

    std::atomic<bool> received{false};
    std::atomic<bool> failed{false};
    QString errorCode;
    QImage remoteImage;
    QString sessionId;
    DecartDriverCallbacks callbacks;
    callbacks.onState = [](const QString &state) {
        std::cout << "STATE " << state.toStdString() << '\n' << std::flush;
    };
    callbacks.onError = [&](const QString &message, const QString &code) {
        errorCode = code;
        failed.store(true);
        QString sanitized = message;
        sanitized.replace(credential, QByteArrayLiteral("<redacted>"));
        sanitized.replace(QRegularExpression(QStringLiteral("(api_key|token)=([^&\\s]+)")),
                          QStringLiteral("\\1=<redacted>"));
        std::cerr << "ERROR " << code.toStdString() << " " << sanitized.toStdString() << '\n' << std::flush;
    };
    callbacks.onSessionId = [&](const QString &id) {
        sessionId = id;
        std::cout << "SESSION " << id.toStdString() << '\n' << std::flush;
    };
    callbacks.onGenerationTick = [](double seconds) {
        std::cout << "GENERATION_SECONDS " << seconds << '\n' << std::flush;
    };
    callbacks.onFrame = [&](const QImage &frame) {
        remoteImage = frame;
        received.store(true);
    };

    DecartCppDriver driver;
    QElapsedTimer timer;
    timer.start();
    try {
        driver.connect(config, callbacks);
        int index = 0;
        while (!received.load() && !failed.load() && timer.elapsed() < 90000) {
            driver.captureFrame(syntheticFrame(index++, config.width, config.height));
            QThread::msleep(33);
        }
        QElapsedTimer finalWait;
        finalWait.start();
        while (!received.load() && !failed.load() && finalWait.elapsed() < 15000)
            QThread::msleep(25);
        driver.disconnect();
    } catch (const decart::Exception &error) {
        driver.disconnect();
        QString sanitized = QString::fromUtf8(error.what());
        sanitized.replace(credential, QByteArrayLiteral("<redacted>"));
        sanitized.replace(QRegularExpression(QStringLiteral("(api_key|token)=([^&\\s]+)")),
                          QStringLiteral("\\1=<redacted>"));
        std::cerr << "EXCEPTION " << decart::toString(error.code()) << " " << sanitized.toStdString() << '\n' << std::flush;
        return 3;
    } catch (const std::exception &error) {
        driver.disconnect();
        std::cerr << "EXCEPTION " << error.what() << '\n' << std::flush;
        return 3;
    }

    if (!received.load()) {
        std::cerr << "NO_REMOTE_FRAME " << errorCode.toStdString() << '\n' << std::flush;
        return 4;
    }
    if (!remoteImage.save(output)) {
        std::cerr << "SAVE_FAILED " << output.toStdString() << '\n' << std::flush;
        return 5;
    }
    std::cout << "REMOTE_FRAME " << remoteImage.width() << "x" << remoteImage.height() << '\n';
    std::cout << "SAVED " << output.toStdString() << '\n';
    std::cout << "SESSION_ID " << sessionId.toStdString() << '\n';
    return 0;
}
