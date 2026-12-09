#include <QApplication>
#include <QColor>
#include <QCryptographicHash>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QImage>
#include <QImageWriter>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonValue>
#include <QLocale>
#include <QLocalServer>
#include <QLocalSocket>
#include <QLockFile>
#include <QMessageLogContext>
#include <QPalette>
#include <QPointer>
#include <QQmlApplicationEngine>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QRandomGenerator>
#include <QSaveFile>
#include <QSettings>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QThread>
#include <QTimer>
#include <QtQml>

#include <atomic>
#include <cstdio>
#include <cstring>
#include <memory>
#include <vector>

#include "core/AppController.h"
#include "core/DeviceIdentity.h"
#include "core/FontRegistry.h"
#include "core/LocaleController.h"
#include "core/MediaController.h"
#include "core/PlatformServices.h"
#include "core/SessionController.h"
#include "core/Settings.h"
#include "models/BillingModel.h"
#include "models/ModelRegistry.h"
#include "models/PresetModel.h"
#include "models/UsageModel.h"
#include "services/ApiClient.h"
#include "core/AuthSession.h"
#include "services/BalanceWebSocketClient.h"
#include "services/RealtimeSignaling.h"

#ifndef OMEGAMORPH_HAVE_LICENSE_CONTROLLER
#define OMEGAMORPH_HAVE_LICENSE_CONTROLLER 0
#endif
#ifndef OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER
#define OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER 0
#endif
#ifndef OMEGAMORPH_HAVE_ACCOUNT_SERVICES
#define OMEGAMORPH_HAVE_ACCOUNT_SERVICES 0
#endif
#if OMEGAMORPH_HAVE_ACCOUNT_SERVICES
#include "core/AccountServices.h"
#endif
#if OMEGAMORPH_HAVE_LICENSE_CONTROLLER
#include "core/LicenseController.h"
#endif
#if OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER
#include "core/PresetSyncController.h"
#endif

namespace {
std::atomic_bool g_qmlFailed = false;
QtMessageHandler g_previousHandler = nullptr;

bool isQmlFailure(const QString &message)
{
    static const QStringList markers = {
        QStringLiteral("Cannot assign to non-existent"),
        QStringLiteral("is not a type"),
        QStringLiteral("Cannot create component"),
        QStringLiteral("object creation failed"),
        QStringLiteral("Required property"),
        QStringLiteral("ReferenceError"),
        QStringLiteral("TypeError"),
        QStringLiteral("SyntaxError"),
        QStringLiteral("is not defined"),
        QStringLiteral("Cannot read propert"),
        QStringLiteral("Unable to assign"),
        QStringLiteral("Component is not ready"),
        QStringLiteral("module \"") ,
        QStringLiteral("is not installed")
    };
    for (const QString &marker : markers) {
        if (message.contains(marker))
            return true;
    }
    return false;
}

void verifyMessageHandler(QtMsgType type, const QMessageLogContext &context, const QString &message)
{
    const QByteArray category = context.category ? QByteArray(context.category) : QByteArray();
    const bool qmlCategory = category == "qml" || category == "default" || category.contains("qml");
    if (qmlCategory && (type == QtWarningMsg || type == QtCriticalMsg || type == QtFatalMsg)
        && isQmlFailure(message))
        g_qmlFailed.store(true);
    const QByteArray formatted = message.toUtf8();
    std::fprintf(stderr, "%s\n", formatted.constData());
    if (g_previousHandler)
        g_previousHandler(type, context, message);
}

// The deep links this build answers to: the native application scheme and the
// configured product id, which is the scheme the backend uses for its browser
// payment return links.
QStringList applicationDeepLinkSchemes(const QString &productId)
{
    return AppController::deepLinkSchemesForBootstrap(productId, QVariantMap());
}

// The scheme of a deep link argument, without its ':' separator.
QString deepLinkSchemeOf(const QString &argument)
{
    const QString value = argument.trimmed();
    const qsizetype separator = value.indexOf(QStringLiteral("://"), 0, Qt::CaseInsensitive);
    if (separator <= 0)
        return {};
    const QString scheme = value.left(separator).toLower();
    return PlatformServices::isValidDeepLinkScheme(scheme) ? scheme : QString();
}

// The access token is bound to the product the server issued it for. Read the
// audience claim without verifying the signature; the signature is the
// server's business and the bootstrap already established the tenant. The
// parsing lives with AuthSession so the shipped client has one implementation.
QString tokenAudience(const QString &token)
{
    return AuthSession::accessTokenAudience(token);
}

QStringList commandLineDeepLinks(const QStringList &arguments)
{
    // Every syntactically valid deep link argument is collected. Whether it
    // belongs to this deployment is decided by the scheme list, which grows
    // with the canonical product identity the server confirms.
    QStringList links;
    for (qsizetype index = 1; index < arguments.size(); ++index) {
        const QString argument = arguments.at(index).trimmed();
        if (!deepLinkSchemeOf(argument).isEmpty())
            links.append(argument);
    }
    return links;
}

constexpr qsizetype kMaximumDeferredDeepLinks = 8;

void dispatchApplicationDeepLink(PlatformServices *platform, QStringList *deferred,
                                 const QString &link)
{
    if (!platform || !deferred || deepLinkSchemeOf(link).isEmpty())
        return;
    if (platform->deepLinkSchemes().contains(deepLinkSchemeOf(link))) {
        platform->handleDeepLink(link);
        return;
    }
    // A distinct canonical product scheme is unknown until bootstrap. Bound
    // and coalesce that queue so local socket clients cannot grow it forever.
    if (deferred->size() < kMaximumDeferredDeepLinks && !deferred->contains(link))
        deferred->append(link);
}

// Mobile builds do not use a desktop local socket as a substitute for native
// Activity/UIApplication URL delivery. Android has a cold-intent pull and a
// packaged activity/JNI bridge for onNewIntent; iOS uses QFileOpenEvent. Both
// still require target integration and device runs before delivery is claimed.
#if !defined(Q_OS_ANDROID) && !defined(Q_OS_IOS)
constexpr qint64 kMaximumDesktopDeepLinkLine = 8192;
constexpr int kMaximumDesktopDeepLinksPerConnection = 8;

QString desktopInstanceSecretPath(const QString &dataPath)
{
    return QDir(dataPath).filePath(QStringLiteral("single-instance.secret"));
}

QByteArray readDesktopInstanceSecret(const QString &dataPath)
{
    QFile file(desktopInstanceSecretPath(dataPath));
    if (!file.open(QIODevice::ReadOnly) || file.size() > 128)
        return {};
    const QByteArray secret = file.readAll().trimmed();
    if (secret.size() != 64)
        return {};
    for (const char character : secret) {
        const bool hexadecimal = (character >= '0' && character <= '9')
            || (character >= 'a' && character <= 'f')
            || (character >= 'A' && character <= 'F');
        if (!hexadecimal)
            return {};
    }
    return secret;
}

QByteArray ensureDesktopInstanceSecret(const QString &dataPath)
{
    const QByteArray existing = readDesktopInstanceSecret(dataPath);
    if (!existing.isEmpty()) {
        QFile::setPermissions(desktopInstanceSecretPath(dataPath),
                              QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        return existing;
    }

    QByteArray random(32, '\0');
    for (qsizetype index = 0; index < random.size(); ++index)
        random[index] = static_cast<char>(QRandomGenerator::system()->bounded(256));
    const QByteArray secret = random.toHex();
    QSaveFile file(desktopInstanceSecretPath(dataPath));
    file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)
        || file.write(secret) != secret.size() || !file.commit()) {
        return {};
    }
    return secret;
}

QString desktopDeepLinkServerName(const QString &dataPath)
{
    const QByteArray identity = QDir(dataPath).absolutePath().toUtf8();
    const QByteArray digest = QCryptographicHash::hash(identity, QCryptographicHash::Sha256)
        .toHex().left(20);
    return QStringLiteral("omegamorph-deep-links-%1").arg(QString::fromLatin1(digest));
}

bool desktopSecretMatches(const QByteArray &candidate, const QByteArray &secret)
{
    if (candidate.size() != secret.size())
        return false;
    unsigned char difference = 0;
    for (qsizetype index = 0; index < secret.size(); ++index) {
        difference |= static_cast<unsigned char>(candidate.at(index) ^ secret.at(index));
    }
    return difference == 0;
}

bool forwardDesktopDeepLinks(const QString &serverName, const QString &dataPath,
                             const QStringList &links)
{
    if (links.isEmpty())
        return true;
    if (links.size() > kMaximumDesktopDeepLinksPerConnection)
        return false;

    // The owner creates its secret and endpoint after taking the process lock.
    // Retry only connection setup, never an already-written URL, so a slow cold
    // start cannot drop a return and a timeout cannot duplicate payment work.
    QElapsedTimer timer;
    timer.start();
    for (;;) {
        const QByteArray secret = readDesktopInstanceSecret(dataPath);
        if (!secret.isEmpty()) {
            QLocalSocket socket;
            socket.connectToServer(serverName);
            if (socket.waitForConnected(150)) {
                auto writeLine = [&socket](const QByteArray &line) {
                    return socket.write(line) == line.size() && socket.write("\n", 1) == 1;
                };
                if (!writeLine(secret))
                    return false;

                for (const QString &link : links) {
                    const QByteArray encoded = link.toUtf8();
                    if (encoded.isEmpty() || encoded.size() >= kMaximumDesktopDeepLinkLine
                        || encoded.contains('\n') || encoded.contains('\r') || encoded.contains('\0')
                        || !writeLine(encoded)) {
                        return false;
                    }
                }
                socket.flush();
                // QLocalSocket::waitForBytesWritten() can remain blocked before the
                // application event loop starts. Poll the finished-write buffer
                // while processing this socket's events, with a bounded limit.
                QElapsedTimer writeTimer;
                writeTimer.start();
                while (socket.bytesToWrite() > 0 && writeTimer.elapsed() < 1000) {
                    socket.flush();
                    QCoreApplication::processEvents(QEventLoop::AllEvents, 10);
                }
                if (socket.bytesToWrite() != 0)
                    return false;
                socket.disconnectFromServer();
                return true;
            }
        }
        if (timer.elapsed() >= 3000)
            return false;
        QThread::msleep(25);
    }
}

void connectDesktopDeepLinkServer(QLocalServer *server, PlatformServices *platform,
                                  const QByteArray &secret, QStringList *deferred)
{
    const auto acceptConnections = [server, platform, secret, deferred] {
        while (QLocalSocket *client = server->nextPendingConnection()) {
            client->setReadBufferSize(kMaximumDesktopDeepLinkLine);
            client->setProperty("authenticated", false);
            client->setProperty("deepLinkCount", 0);
            QObject::connect(client, &QLocalSocket::disconnected,
                             client, &QLocalSocket::deleteLater);
            const auto readClient = [client, platform, secret, deferred] {
                if (!client->canReadLine()
                    && client->bytesAvailable() >= kMaximumDesktopDeepLinkLine) {
                    client->disconnectFromServer();
                    return;
                }
                while (client->canReadLine()) {
                    QByteArray line = client->readLine();
                    if (line.size() > kMaximumDesktopDeepLinkLine) {
                        client->disconnectFromServer();
                        return;
                    }
                    line = line.trimmed();
                    if (line.isEmpty())
                        continue;

                    if (!client->property("authenticated").toBool()) {
                        if (!desktopSecretMatches(line, secret)) {
                            client->disconnectFromServer();
                            return;
                        }
                        client->setProperty("authenticated", true);
                        continue;
                    }

                    const int count = client->property("deepLinkCount").toInt();
                    if (count >= kMaximumDesktopDeepLinksPerConnection) {
                        client->disconnectFromServer();
                        return;
                    }
                    client->setProperty("deepLinkCount", count + 1);
                    const QString link = QString::fromUtf8(line);
                    if (deepLinkSchemeOf(link).isEmpty())
                        continue;
                    QMetaObject::invokeMethod(platform, [platform, deferred, link] {
                        dispatchApplicationDeepLink(platform, deferred, link);
                    }, Qt::QueuedConnection);
                }
            };
            QObject::connect(client, &QLocalSocket::readyRead, platform, readClient);
            // Bytes and even whole connections may have arrived before the
            // handlers were attached. Drain both levels explicitly.
            readClient();
        }
    };
    QObject::connect(server, &QLocalServer::newConnection, platform, acceptConnections);
    acceptConnections();
}
#endif

void applyBootstrap(const QVariantMap &data, Settings &settings, AppController &controller)
{
    settings.applyBootstrapFeatures(data.value(QStringLiteral("features")).toMap());
    settings.setServerDefaultModel(data.value(QStringLiteral("decart")).toMap()
        .value(QStringLiteral("default_model")).toString());
    // The backend is the only source of truth for billing rates. The registry
    // keeps its compiled defaults until a snapshot arrives.
    const QVariant credits = data.value(QStringLiteral("credits"));
    if (credits.metaType().id() == QMetaType::QVariantMap) {
        const QVariantMap creditMap = credits.toMap();
        const double creditsPerSecond =
            creditMap.value(QStringLiteral("credits_per_second")).toDouble();
        const double hdMultiplier =
            creditMap.value(QStringLiteral("hd_multiplier")).toDouble();
        ModelRegistry::setBillingRates(creditsPerSecond, hdMultiplier);
        controller.setBillingRates(creditsPerSecond, hdMultiplier);
    }
    // The backend reports which checkout providers are actually configured. The
    // billing model offers only a provider whose gateway flag is true, so the
    // snapshot seeds the persisted gates before any package list is fetched.
    const QVariant payments = data.value(QStringLiteral("payments"));
    if (payments.metaType().id() == QMetaType::QVariantMap) {
        const QVariantMap paymentMap = payments.toMap();
        QSettings gatewaySettings;
        const auto seedGateway = [&paymentMap, &gatewaySettings](const QString &key,
                                                                 const QString &provider) {
            const QVariant value = paymentMap.value(key);
            if (value.metaType().id() == QMetaType::Bool)
                gatewaySettings.setValue(QStringLiteral("billing/gateway/") + provider,
                                         value.toBool());
        };
        seedGateway(QStringLiteral("paystack"), QStringLiteral("paystack"));
        seedGateway(QStringLiteral("flutterwave"), QStringLiteral("flutterwave"));
        seedGateway(QStringLiteral("nowpayments"), QStringLiteral("nowpayments"));
        seedGateway(QStringLiteral("crypto"), QStringLiteral("nowpayments"));
        seedGateway(QStringLiteral("crypto_enabled"), QStringLiteral("nowpayments"));
    }
    // The server's allowlist decides which models may be offered at all.
    controller.applyAllowedModels(data);
    QVariant maintenance = data.value(QStringLiteral("maintenance"));
    if (!maintenance.isValid())
        maintenance = data.value(QStringLiteral("ui")).toMap().value(QStringLiteral("maintenance"));
    if (maintenance.metaType().id() == QMetaType::QVariantMap) {
        controller.applyMaintenance(maintenance.toMap());
    } else if (maintenance.isValid()) {
        QVariantMap state = data;
        state.insert(QStringLiteral("active"), maintenance);
        controller.applyMaintenance(state);
    }
}

void freezeShotMedia(QQuickWindow *window)
{
    auto *showcase = window->findChild<QObject *>(QStringLiteral("heroShowcase"));
    if (!showcase)
        return;
    showcase->setProperty("playing", false);
    if (auto *player = qvariant_cast<QObject *>(showcase->property("player"))) {
        QMetaObject::invokeMethod(player, "stop", Qt::DirectConnection);
        player->setProperty("position", 0);
    }
}

bool shotImagesReady(const QQuickWindow *window)
{
    const auto objects = window->findChildren<QObject *>();
    for (const QObject *object : objects) {
        if (!object->inherits("QQuickImage") || !object->property("asynchronous").toBool()
            || !object->property("visible").toBool()
            || object->property("source").toUrl().isEmpty()) {
            continue;
        }
        // QQuickImage::Loading. Error is terminal and is captured as rendered.
        if (object->property("status").toInt() == 2)
            return false;
    }
    return true;
}

void startScreenshots(QApplication &application, QQmlApplicationEngine &engine,
                      AppController &controller, const QString &outputDirectory)
{
    auto failEarly = [&application](const QString &message) {
        const QByteArray formatted = message.toUtf8();
        std::fprintf(stderr, "[shot] FAIL: %s\n", formatted.constData());
        QTimer::singleShot(0, &application, [] { QCoreApplication::exit(4); });
    };
    if (engine.rootObjects().isEmpty()) {
        failEarly(QStringLiteral("The native QML window is unavailable."));
        return;
    }
    auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst());
    if (!window) {
        failEarly(QStringLiteral("The QML root is not a QQuickWindow."));
        return;
    }
    freezeShotMedia(window);
    QDir output(outputDirectory);
    if (!QDir().mkpath(output.absolutePath()) || !QFileInfo(output.absolutePath()).isDir()
        || !QFileInfo(output.absolutePath()).isWritable()) {
        failEarly(QStringLiteral("Cannot create or write output directory: %1").arg(output.absolutePath()));
        return;
    }

    struct FormFactor {
        QString id;
        int width;
        int height;
    };
    struct State {
        QString id;
        QString route;
        QString dialog;
        bool update = false;
    };
    struct Progress {
        qsizetype capture = 0;
        int saved = 0;
        int settlePasses = 0;
        bool applied = false;
    };

    const std::vector<FormFactor> formFactors = {
        {QStringLiteral("desktop"), 1280, 800},
        {QStringLiteral("tablet"), 834, 1112},
        {QStringLiteral("mobile"), 390, 844}
    };
    const std::vector<State> states = {
        {QStringLiteral("home"), QStringLiteral("/"), {}},
        {QStringLiteral("model-lucy"), QStringLiteral("/models/lucy"), {}},
        {QStringLiteral("model-restyle"), QStringLiteral("/models/lucy-restyle"), {}},
        {QStringLiteral("model-tryon"), QStringLiteral("/models/lucy-vton"), {}},
        {QStringLiteral("preset-studio"), QStringLiteral("/studio"), {}},
        {QStringLiteral("access-keys"), QStringLiteral("/api-keys"), {}},
        {QStringLiteral("usage"), QStringLiteral("/usage"), {}},
        {QStringLiteral("billing"), QStringLiteral("/billing"), {}},
        {QStringLiteral("auth"), QStringLiteral("/auth"), {}},
        {QStringLiteral("global-dialogs"), QStringLiteral("/"),
         QStringLiteral("update-available"), true}
    };
    const qsizetype stateCount = static_cast<qsizetype>(states.size());
    const qsizetype captureCount = static_cast<qsizetype>(formFactors.size()) * stateCount;
    auto progress = std::make_shared<Progress>();
    auto *timer = new QTimer(&application);
    auto *watchdog = new QTimer(&application);
    timer->setInterval(25);
    watchdog->setSingleShot(true);

    auto finish = [timer, watchdog](int result) {
        timer->stop();
        watchdog->stop();
        timer->deleteLater();
        watchdog->deleteLater();
        QCoreApplication::exit(result);
    };
    auto fail = [finish](const QString &message) {
        const QByteArray formatted = message.toUtf8();
        std::fprintf(stderr, "[shot] FAIL: %s\n", formatted.constData());
        finish(4);
    };
    QObject::connect(watchdog, &QTimer::timeout, &application, [fail] {
        fail(QStringLiteral("Timed out before the bounded screenshot matrix completed."));
    });
    QObject::connect(timer, &QTimer::timeout, &application,
        [&controller, window, output, formFactors, states, stateCount,
         captureCount, progress, finish, fail]() {
            if (progress->capture >= captureCount) {
                const bool failed = g_qmlFailed.load();
                std::fprintf(stderr, "[shot] %s: %d PNG files in %s\n",
                             failed ? "FAIL" : "PASS", progress->saved,
                             QDir(output).absolutePath().toUtf8().constData());
                finish(failed || progress->saved != static_cast<int>(captureCount) ? 4 : 0);
                return;
            }
            if (g_qmlFailed.load()) {
                fail(QStringLiteral("QML reported a runtime failure."));
                return;
            }

            const qsizetype formIndex = progress->capture / stateCount;
            const qsizetype stateIndex = progress->capture % stateCount;
            const FormFactor &form = formFactors.at(static_cast<size_t>(formIndex));
            const State &state = states.at(static_cast<size_t>(stateIndex));
            const QString captureName = form.id + QLatin1Char('-') + state.id;
            const QSize expectedSize(form.width, form.height);

            if (!progress->applied) {
                window->setProperty("minimumWidth", 0);
                window->setProperty("minimumHeight", 0);
                window->setProperty("width", form.width);
                window->setProperty("height", form.height);
                window->setVisible(true);
                controller.closeAllDialogs();
                controller.setMaintenance(false);
                controller.clearUpdate();
                controller.setMobileSidebarOpen(false);
                controller.setSidebarCollapsed(false);
                controller.setCurrentRouteForced(state.route);
                if (state.update) {
                    controller.setUpdateState(true, QStringLiteral("1.0.1"), QString());
                }
                if (!state.dialog.isEmpty())
                    controller.openDialog(state.dialog);
                freezeShotMedia(window);
                progress->applied = true;
                progress->settlePasses = 0;
                return;
            }
            // Drain deferred loaders/focus work, then wait only for local async
            // images. Neither animation nor media completion gates a capture.
            constexpr int minimumSettlePasses = 2;
            constexpr int maximumSettlePasses = 80;
            if (progress->settlePasses < minimumSettlePasses
                || (progress->settlePasses < maximumSettlePasses && !shotImagesReady(window))) {
                ++progress->settlePasses;
                return;
            }
            if (!shotImagesReady(window)) {
                fail(QStringLiteral("%1 timed out while loading local images.").arg(captureName));
                return;
            }

            freezeShotMedia(window);
            if (controller.currentRoute() != state.route) {
                fail(QStringLiteral("%1 did not activate route %2.").arg(captureName, state.route));
                return;
            }
            if (window->size() != expectedSize) {
                fail(QStringLiteral("%1 has window size %2x%3; expected %4x%5.")
                    .arg(captureName).arg(window->width()).arg(window->height())
                    .arg(form.width).arg(form.height));
                return;
            }
            auto *page = qvariant_cast<QObject *>(window->property("pageItem"));
            if (!page) {
                fail(QStringLiteral("%1 did not instantiate its native page.").arg(captureName));
                return;
            }
            if (controller.activeDialog() != state.dialog) {
                fail(QStringLiteral("%1 has dialog '%2'; expected '%3'.")
                    .arg(captureName, controller.activeDialog(), state.dialog));
                return;
            }
            if (!state.dialog.isEmpty()) {
                auto *dialog = window->findChild<QObject *>(QStringLiteral("updateDialog"));
                if (!dialog || !dialog->property("opened").toBool()) {
                    fail(QStringLiteral("%1 did not open the native update dialog.").arg(captureName));
                    return;
                }
            }

            window->update();
            QImage image = window->grabWindow();
            if (image.isNull()) {
                fail(QStringLiteral("%1 could not be grabbed from QQuickWindow.").arg(captureName));
                return;
            }
            if (image.size() != expectedSize) {
                fail(QStringLiteral("%1 grabbed %2x%3 pixels; expected %4x%5.")
                    .arg(captureName).arg(image.width()).arg(image.height())
                    .arg(form.width).arg(form.height));
                return;
            }
            const QString path = output.filePath(captureName + QStringLiteral(".png"));
            QImageWriter writer(path, QByteArrayLiteral("PNG"));
            if (!writer.write(image)) {
                fail(QStringLiteral("Cannot write %1: %2").arg(path, writer.errorString()));
                return;
            }
            ++progress->saved;
            std::fprintf(stderr, "[shot] %s (%dx%d)\n", path.toUtf8().constData(),
                         image.width(), image.height());
            ++progress->capture;
            progress->applied = false;
        });

    watchdog->start(120000);
    timer->start();
}

void startVerification(QApplication &application, QQmlApplicationEngine &engine, AppController &controller)
{
    struct State {
        QString route;
        QString dialog;
        bool maintenance = false;
        bool update = false;
    };
    const std::vector<State> states = {
        {QStringLiteral("/"), {}},
        {QStringLiteral("/models/lucy"), {}},
        {QStringLiteral("/models/lucy?tab=batch"), {}},
        {QStringLiteral("/models/lucy?tab=api"), {}},
        {QStringLiteral("/models/lucy?tab=about"), {}},
        {QStringLiteral("/models/lucy-restyle"), {}},
        {QStringLiteral("/models/lucy-restyle?tab=batch"), {}},
        {QStringLiteral("/models/lucy-vton"), {}},
        {QStringLiteral("/models/lucy-vton?tab=batch"), {}},
        {QStringLiteral("/studio"), {}},
        {QStringLiteral("/studio"), QStringLiteral("preset-editor")},
        {QStringLiteral("/studio"), QStringLiteral("save-preset")},
        {QStringLiteral("/studio"), QStringLiteral("preset-delete")},
        {QStringLiteral("/studio"), QStringLiteral("preset-version-history")},
        {QStringLiteral("/studio"), QStringLiteral("preview-comparison")},
        {QStringLiteral("/api-keys"), {}},
        {QStringLiteral("/usage"), {}},
        {QStringLiteral("/billing"), {}},
        {QStringLiteral("/billing"), QStringLiteral("add-credits")},
        {QStringLiteral("/models/lucy"), QStringLiteral("add-credits")},
        {QStringLiteral("/models/lucy"), QStringLiteral("idle-disconnect")},
        {QStringLiteral("/models/lucy"), QStringLiteral("insufficient-credits")},
        {QStringLiteral("/"), QStringLiteral("deepfake-disclosure")},
        {QStringLiteral("/"), QStringLiteral("watermark-disclosure")},
        {QStringLiteral("/"), QStringLiteral("contact")},
        {QStringLiteral("/"), QStringLiteral("enterprise")},
        {QStringLiteral("/"), QStringLiteral("documentation")},
        {QStringLiteral("/"), QStringLiteral("update-available"), false, true},
        {QStringLiteral("/"), {}, true},
        {QStringLiteral("/auth"), {}}
    };
    auto index = std::make_shared<qsizetype>(0);
    auto *timer = new QTimer(&application);
    timer->setInterval(250);
    QObject::connect(timer, &QTimer::timeout, &application,
        [&engine, &controller, states, index, timer]() mutable {
            if (*index >= static_cast<qsizetype>(states.size())) {
                timer->stop();
                timer->deleteLater();
                controller.closeAllDialogs();
                controller.setMaintenance(false);
                controller.clearUpdate();
                const bool failed = g_qmlFailed.load() || engine.rootObjects().isEmpty();
                std::fprintf(stderr, "[qml-verify] %s\n", failed ? "FAIL" : "PASS");
                QCoreApplication::exit(failed ? 3 : 0);
                return;
            }
            const State &state = states.at(static_cast<size_t>(*index));
            controller.closeAllDialogs();
            controller.setMaintenance(state.maintenance);
            controller.setUpdateState(state.update,
                state.update ? QStringLiteral("1.0.1") : QString(),
                state.update ? QStringLiteral("qrc:/updates/manifest.json") : QString());
            controller.setCurrentRouteForced(state.route);
            if (!state.dialog.isEmpty())
                controller.openDialog(state.dialog);
            ++*index;
        });
    timer->start();
}
}

int main(int argc, char *argv[])
{
    bool verifyQml = false;
    bool shotMode = false;
    QString shotDirectory;
    for (int index = 1; index < argc; ++index) {
        if (std::strcmp(argv[index], "--verify-qml") == 0) {
            verifyQml = true;
        } else if (std::strcmp(argv[index], "--shot") == 0) {
            if (shotMode || index + 1 >= argc || argv[index + 1][0] == '\0'
                || argv[index + 1][0] == '-') {
                std::fprintf(stderr, "Usage: OmegaMorph --shot <directory>\n");
                return 2;
            }
            shotMode = true;
            shotDirectory = QString::fromLocal8Bit(argv[++index]);
        }
    }
    if (verifyQml && shotMode) {
        std::fprintf(stderr, "--verify-qml and --shot are mutually exclusive.\n");
        return 2;
    }
    if (verifyQml) {
        qputenv("QT_QPA_PLATFORM", "offscreen");
        QStandardPaths::setTestModeEnabled(true);
        g_previousHandler = qInstallMessageHandler(verifyMessageHandler);
    }

    std::unique_ptr<QTemporaryDir> shotStorage;
    if (shotMode) {
        qputenv("QT_QPA_PLATFORM", "offscreen");
        qputenv("QT_QUICK_BACKEND", "software");
        qputenv("QSG_RENDER_LOOP", "basic");
        qputenv("QT_SCALE_FACTOR", "1");
        qputenv("QT_FONT_DPI", "96");
        qputenv("QML_DISABLE_DISK_CACHE", "1");
        QStandardPaths::setTestModeEnabled(true);
        QLocale::setDefault(QLocale::c());
        g_previousHandler = qInstallMessageHandler(verifyMessageHandler);
        shotStorage = std::make_unique<QTemporaryDir>();
        if (!shotStorage->isValid()) {
            std::fprintf(stderr, "[shot] FAIL: Cannot create isolated application storage.\n");
            qInstallMessageHandler(g_previousHandler);
            return 2;
        }
        const QDir storageRoot(shotStorage->path());
        const struct {
            const char *variable;
            const char *directory;
        } locations[] = {
            {"XDG_DATA_HOME", "data"},
            {"XDG_CONFIG_HOME", "config"},
            {"XDG_CACHE_HOME", "cache"}
        };
        for (const auto &location : locations) {
            const QString path = storageRoot.filePath(QString::fromLatin1(location.directory));
            if (!QDir().mkpath(path)) {
                std::fprintf(stderr, "[shot] FAIL: Cannot initialize isolated application storage.\n");
                qInstallMessageHandler(g_previousHandler);
                return 2;
            }
            qputenv(location.variable, QFile::encodeName(path));
        }
    }

    QApplication application(argc, argv);
    application.setOrganizationName(DeviceIdentity::organizationName());
    application.setOrganizationDomain(QStringLiteral("omegamorph.local"));
    application.setApplicationName(DeviceIdentity::appName());
    application.setApplicationDisplayName(DeviceIdentity::appName());
    application.setApplicationVersion(DeviceIdentity::APP_VERSION);
    application.setDesktopFileName(QStringLiteral("omegamorph"));
    // The deep-link scheme list follows the configured product id, so the
    // settings are read before the command line is inspected.
    auto settings = std::make_unique<Settings>();
    QStringList deepLinkSchemes = applicationDeepLinkSchemes(settings->productId());
    const QStringList startupDeepLinks = commandLineDeepLinks(application.arguments());
    // Install native URL filtering before any platform events or secondary
    // instance connections can be dispatched during application startup.
    auto platform = std::make_unique<PlatformServices>();
    platform->setDeepLinkSchemes(deepLinkSchemes);
    // Unknown canonical product schemes are retried after tenant validation.
    // The same bounded queue serves argv and secondary-instance delivery.
    QStringList deferredDeepLinks;
    FontRegistry::registerFonts();
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    QPalette palette;
    palette.setColor(QPalette::Window, QColor(QStringLiteral("#000000")));
    palette.setColor(QPalette::WindowText, QColor(QStringLiteral("#ffffff")));
    palette.setColor(QPalette::Base, QColor(QStringLiteral("#080808")));
    palette.setColor(QPalette::AlternateBase, QColor(QStringLiteral("#181818")));
    palette.setColor(QPalette::Text, QColor(QStringLiteral("#ffffff")));
    palette.setColor(QPalette::Button, QColor(QStringLiteral("#080808")));
    palette.setColor(QPalette::ButtonText, QColor(QStringLiteral("#ffffff")));
    palette.setColor(QPalette::Highlight, QColor(QStringLiteral("#ffffff")));
    palette.setColor(QPalette::HighlightedText, QColor(QStringLiteral("#000000")));
    palette.setColor(QPalette::PlaceholderText, QColor(QStringLiteral("#8c8c8c")));
    application.setPalette(palette);

    const QString dataPath = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    if (dataPath.isEmpty() || !QDir().mkpath(dataPath) || !QFileInfo(dataPath).isWritable()) {
        qCritical() << "OmegaMorph requires a writable application data directory";
        return 2;
    }

#if !defined(Q_OS_ANDROID) && !defined(Q_OS_IOS)
    // Headless verification and screenshots intentionally remain independent
    // of a running desktop instance and never forward their local test URLs.
    std::unique_ptr<QLockFile> desktopInstanceLock;
    std::unique_ptr<QLocalServer> desktopDeepLinkServer;
    QByteArray desktopInstanceSecret;
    QString desktopServerName;
    if (!verifyQml && !shotMode) {
        desktopServerName = desktopDeepLinkServerName(dataPath);
        desktopInstanceLock = std::make_unique<QLockFile>(
            QDir(dataPath).filePath(QStringLiteral("single-instance.lock")));
        if (!desktopInstanceLock->tryLock(0)) {
            // Protocol handlers commonly start another process on Windows and
            // Linux. Forward only our own scheme, then leave payment validation
            // and billing to the already-running instance.
            if (!forwardDesktopDeepLinks(desktopServerName, dataPath, startupDeepLinks)) {
                qWarning().noquote()
                    << "Could not deliver the OmegaMorph deep link to the running instance.";
                return 2;
            }
            return 0;
        }

        desktopInstanceSecret = ensureDesktopInstanceSecret(dataPath);
        if (desktopInstanceSecret.isEmpty()) {
            qCritical() << "OmegaMorph could not initialize secure deep-link forwarding";
            return 2;
        }
        desktopDeepLinkServer = std::make_unique<QLocalServer>();
        desktopDeepLinkServer->setSocketOptions(QLocalServer::UserAccessOption);
        // The lock proves that no live instance owns this endpoint. Only now is
        // it safe to remove a socket left behind by an abnormal process exit.
        QLocalServer::removeServer(desktopServerName);
        if (!desktopDeepLinkServer->listen(desktopServerName)) {
            qCritical().noquote() << "OmegaMorph could not listen for desktop deep links:"
                                  << desktopDeepLinkServer->errorString();
            return 2;
        }
    }
#endif

    if (!settings->configurationValid() && !shotMode) {
        qCritical().noquote() << settings->configurationError();
        return 2;
    }
    auto api = std::make_unique<ApiClient>(settings->productId());
    api->setBaseUrl(settings->apiBaseUrl());
    api->setDeviceId(DeviceIdentity::deviceId());
    api->setAppVersion(DeviceIdentity::appVersion());
    auto auth = std::make_unique<AuthSession>(api.get());
    auto signaling = std::make_unique<RealtimeSignaling>(settings->productId(), DeviceIdentity::deviceId());
    auto media = std::make_unique<MediaController>();
    auto session = std::make_unique<SessionController>(api.get(), signaling.get(), media.get());
    auto presets = std::make_unique<PresetModel>();
    auto usage = std::make_unique<UsageModel>();
    auto billing = std::make_unique<BillingModel>(api.get());
    auto controller = std::make_unique<AppController>(auth.get());
    // The payment return links the backend builds use the configured product
    // id as their scheme; the native application scheme stays valid.
    controller->setDeepLinkSchemes(deepLinkSchemes);
    // The live balance channel is independent of the Decart/LiveKit control
    // socket: it only carries the bearer token for account balance updates.
    auto balanceSocket = std::make_unique<BalanceWebSocketClient>();
    if (shotMode) {
        // AuthSession and BillingModel otherwise schedule automatic restores and
        // refreshes. Shot mode is a local, unauthenticated, no-provider UI pass.
        auth->shutdown();
        billing->shutdown();
        api->cancelAll();
    }
#if OMEGAMORPH_HAVE_LICENSE_CONTROLLER
    auto license = std::make_unique<LicenseController>(api.get(), billing.get());
#endif
#if OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER
    auto presetSync = std::make_unique<PresetSyncController>(api.get(), presets.get());
#endif
#if OMEGAMORPH_HAVE_ACCOUNT_SERVICES
    auto accountServices = std::make_unique<AccountServices>(api.get());
#endif

    media->setMirrored(settings->mirrorCamera());
    session->setModel(settings->defaultModel());

    QObject::connect(settings.get(), &Settings::apiBaseUrlChanged, api.get(), [&] {
        if (!api->setBaseUrl(settings->apiBaseUrl()))
            controller->notify(QObject::tr("The configured API address is invalid."), QStringLiteral("error"));
    });
    QObject::connect(settings.get(), &Settings::mirrorCameraChanged, media.get(), [&] {
        media->setMirrored(settings->mirrorCamera());
    });
    QObject::connect(settings.get(), &Settings::defaultModelChanged, session.get(), [&] {
        session->setModel(settings->defaultModel());
    });
    QObject::connect(&application, &QGuiApplication::applicationStateChanged,
                     session.get(), &SessionController::setApplicationState);
    session->setApplicationState(application.applicationState());
    QObject::connect(controller.get(), &AppController::paymentReturnRequested, billing.get(),
        [billing = billing.get()](const QString &orderId, const QString &reference) {
            billing->handlePaymentReturn(orderId, reference);
        });
    QObject::connect(platform.get(), &PlatformServices::paymentReturnReceived,
                     controller.get(), &AppController::handlePaymentReturn);
    QObject::connect(platform.get(), &PlatformServices::deepLinkRejected, controller.get(),
        [controller = controller.get()](const QString &reason) {
            controller->notify(reason, QStringLiteral("error"));
        });
    QObject::connect(platform.get(), &PlatformServices::deepLinkReceived, controller.get(),
        [controller = controller.get()](const QString &url) {
            controller->handleDeepLink(url);
        });
    QObject::connect(platform.get(), &PlatformServices::operationFailed, controller.get(),
        [controller = controller.get()](const QString &operation, const QString &reason) {
            controller->notify(QObject::tr("%1: %2").arg(operation, reason), QStringLiteral("error"));
        });
#if !defined(Q_OS_ANDROID) && !defined(Q_OS_IOS)
    if (desktopDeepLinkServer) {
        connectDesktopDeepLinkServer(desktopDeepLinkServer.get(), platform.get(),
                                     desktopInstanceSecret, &deferredDeepLinks);
    }
#endif
#if OMEGAMORPH_HAVE_LICENSE_CONTROLLER
    QObject::connect(license.get(), &LicenseController::operationFailed, controller.get(),
        [controller = controller.get()](const QString &message) {
            controller->notify(message, QStringLiteral("error"));
        });
#endif
#if OMEGAMORPH_HAVE_ACCOUNT_SERVICES
    QObject::connect(accountServices.get(), &AccountServices::errorChanged, controller.get(),
        [account = accountServices.get(), controller = controller.get()] {
            if (!account->lastError().isEmpty())
                controller->notify(account->lastError(), QStringLiteral("error"));
        });
    QObject::connect(accountServices.get(), &AccountServices::supportTicketCreated, controller.get(),
        [controller = controller.get()](const QVariantMap &ticket) {
            if (!ticket.isEmpty())
                controller->notify(QObject::tr("Support ticket created."), QStringLiteral("success"));
        });
    QObject::connect(accountServices.get(), &AccountServices::exportCompleted, controller.get(),
        [controller = controller.get()](const QString &) {
            controller->notify(QObject::tr("Account export is ready."), QStringLiteral("success"));
        });
    QObject::connect(accountServices.get(), &AccountServices::accountDeletionChanged, controller.get(),
        [account = accountServices.get(), controller = controller.get()] {
            if (account->accountDeleted())
                controller->notify(QObject::tr("Account deleted."), QStringLiteral("success"));
        });
#endif
#if OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER
    QObject::connect(presetSync.get(), &PresetSyncController::errorChanged, controller.get(),
        [sync = presetSync.get(), controller = controller.get()] {
            if (!sync->error().isEmpty())
                controller->notify(sync->error(), QStringLiteral("error"));
        });
    QObject::connect(presetSync.get(), &PresetSyncController::syncFinished, controller.get(),
        [controller = controller.get()](const QString &, bool ok) {
            if (ok)
                controller->notify(QObject::tr("Server character synchronized."), QStringLiteral("success"));
        });
#endif
    QObject::connect(controller.get(), &AppController::quitRequested,
        &application, &QCoreApplication::quit, Qt::QueuedConnection);
    QObject::connect(session.get(), &SessionController::errorOccurred, controller.get(),
        [controller = controller.get()](const QString &message, const QString &) {
            controller->notify(message, QStringLiteral("error"));
        });
    QObject::connect(session.get(), &SessionController::insufficientCredits, controller.get(),
        [controller = controller.get()](const QString &message) {
            controller->openDialog(QStringLiteral("insufficient-credits"), {{QStringLiteral("message"), message}});
        });
    QObject::connect(media.get(), &MediaController::errorOccurred, controller.get(),
        [controller = controller.get()](const QString &message, const QString &) {
            controller->notify(message, QStringLiteral("error"));
        });
    // The bootstrap payload identifies the product the server actually serves.
    // It is validated before any authenticated traffic is allowed: a server that
    // silently answers for another product would otherwise receive this
    // client's session, account and credit requests.
    std::function<void(const ApiResult &)> bootstrapHandler;
    QObject::connect(api.get(), &ApiClient::requestFinished, &application,
        [&](quint64, const ApiResult &result) {
            if (result.path.endsWith(QStringLiteral("/bootstrap"))) {
                if (bootstrapHandler)
                    bootstrapHandler(result);
                return;
            }
            if (!result.ok)
                return;
            if (result.path.endsWith(QStringLiteral("/settings/platform-settings"))) {
                controller->applyMaintenance(result.data);
            } else if (result.path.endsWith(QStringLiteral("/update/check"))) {
                controller->applyUpdate(result.data);
            } else if (result.path.endsWith(QStringLiteral("/credits/ledger"))) {
                if (result.payloadShape == ApiResult::PayloadShape::Array) {
                    usage->setLedger(result.items);
                } else {
                    QVariant entries = result.data.value(QStringLiteral("entries"));
                    if (!entries.isValid())
                        entries = result.data.value(QStringLiteral("ledger"));
                    if (entries.isValid())
                        usage->setLedgerData(entries);
                }
            }
        });

    bool shuttingDown = false;
    bool authenticatedServicesActive = false;
    bool tenantValidated = false;
    bool tenantRejected = false;
    int bootstrapAttempts = 0;
    QVariantMap bootstrapPayload;
    // All entry points coalesce onto BillingModel's single bounded poll timer.
    // In particular, do not start a poll between a payment return's pending-id
    // update and its initial status request; orderUpdated/orderFailed resume it.
    auto ensureBillingPolling = [&] {
        if (shuttingDown || !tenantValidated || !auth->isAuthenticated()
            || !billing->paymentPending()
            || billing->polling() || billing->pollExhausted() || billing->orderBusy()) {
            return;
        }
        billing->startPolling();
    };

    auto refreshAuthenticatedServices = [&] {
        if (shuttingDown || !tenantValidated || !auth->isAuthenticated())
            return;
        if (!authenticatedServicesActive) {
            authenticatedServicesActive = true;
            billing->refreshAll();
#if OMEGAMORPH_HAVE_LICENSE_CONTROLLER
            license->refresh();
#endif
#if OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER
            presetSync->refresh();
#endif
#if OMEGAMORPH_HAVE_ACCOUNT_SERVICES
            accountServices->refreshProfile();
#endif
        }
        ensureBillingPolling();
    };

    // The live balance channel follows the session: it is opened with the
    // bearer token, refreshed whenever the token rotates and closed when the
    // session ends. It never carries media and never replaces the Decart
    // signaling socket.
    auto syncBalanceSocket = [&] {
        if (shuttingDown || !tenantValidated || !auth->isAuthenticated()) {
            balanceSocket->stop();
            return;
        }
        const QString token = auth->accessToken();
        if (token.isEmpty()) {
            balanceSocket->stop();
            return;
        }
        if (balanceSocket->isActive()) {
            balanceSocket->setAccessToken(token);
            return;
        }
        if (!balanceSocket->start(QUrl(api->baseUrl()), settings->productId(), token)) {
            controller->notify(QObject::tr("The live balance channel is unavailable: %1")
                .arg(balanceSocket->lastError()), QStringLiteral("warning"));
        }
    };

    auto handleAuthenticationLoss = [&] {
        if (shuttingDown)
            return;
        balanceSocket->stop();
        if (!authenticatedServicesActive)
            return;
        authenticatedServicesActive = false;
        session->stopSession(QStringLiteral("authentication-lost"));
        signaling->disconnectFromProxy();
        billing->stopPolling();
#if OMEGAMORPH_HAVE_LICENSE_CONTROLLER
        license->resetLicense();
#endif
#if OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER
        presetSync->cancelAll();
#endif
#if OMEGAMORPH_HAVE_ACCOUNT_SERVICES
        accountServices->reset();
#endif
    };

    // The access token is bound to the product the server issued it for. A
    // session that belongs to another product is never accepted, and a token
    // without an audience claim is not a token this backend ever issues.
    auto verifySessionTenant = [&] {
        const QString audience = tokenAudience(auth->accessToken());
        if (audience.isEmpty())
            return false;
        return ApiClient::productIdentityMatches(settings->productId(), audience);
    };

    // The server's allowlist decides which models may be offered. A model the
    // deployment rejected is never used for a session.
    auto allowedSessionModel = [&](const QString &preferred) -> QString {
        const QStringList allowed = controller->allowedModelIds();
        if (allowed.isEmpty())
            return preferred;
        const QString candidate = ModelRegistry::normalizeModelId(preferred.trimmed());
        if (!candidate.isEmpty() && allowed.contains(candidate))
            return candidate;
        // Keep the family: an offered version of the same family keeps the
        // workspace and the session consistent.
        const ModelFamilyDefinition *family = ModelRegistry::familyForModel(candidate);
        if (family) {
            const auto versions = ModelRegistry::allowedVersions(allowed, ModelSurface::Realtime);
            for (const ModelVersion *version : versions) {
                if (version->family == family->family)
                    return version->id;
            }
        }
        // The workspace selection of the same deployment is the next choice.
        const QString selected = ModelRegistry::normalizeModelId(controller->currentVersion().trimmed());
        if (!selected.isEmpty() && allowed.contains(selected))
            return selected;
        if (const ModelVersion *version =
                ModelRegistry::resolveDefaultVersion(bootstrapPayload, ModelSurface::Realtime)) {
            if (allowed.contains(version->id))
                return version->id;
        }
        return {};
    };

    QObject::connect(session.get(), &SessionController::modelChanged, &application, [&] {
        const QStringList allowed = controller->allowedModelIds();
        if (allowed.isEmpty() || session->model().isEmpty())
            return;
        const QString model = ModelRegistry::normalizeModelId(session->model());
        if (allowed.contains(model))
            return;
        const QString replacement = allowedSessionModel(model);
        if (replacement.isEmpty()) {
            controller->notify(QObject::tr("The selected model is not available for this deployment."),
                               QStringLiteral("warning"));
            return;
        }
        session->setModel(replacement);
        controller->notify(QObject::tr("The selected model is not available for this deployment. The session uses %1.")
                           .arg(replacement), QStringLiteral("warning"));
    });

    // The stored session must never be presented to a server that has not
    // confirmed the product identity. The session object restores its stored
    // session on the first turn of the event loop; that request is cancelled
    // while it is still queued, so it never reaches the network. The restore
    // is started again once the tenant has been verified.
    QObject::connect(auth.get(), &AuthSession::busyChanged, &application, [&] {
        if (tenantValidated || !auth->refreshInFlight())
            return;
        api->cancelAll();
    });
    QObject::connect(auth.get(), &AuthSession::authenticatedChanged, &application, [&] {
        if (auth->isAuthenticated()) {
            if (!verifySessionTenant()) {
                controller->notify(QObject::tr("This account belongs to another product and cannot be used here."),
                                   QStringLiteral("error"));
                // The mismatch is a session-level condition, not an application
                // shutdown: the stored credential is dropped and the session
                // stays usable for a fresh sign-in.
                auth->rejectTenantMismatch(QStringLiteral("product_mismatch"));
                handleAuthenticationLoss();
                return;
            }
            refreshAuthenticatedServices();
            syncBalanceSocket();
        } else
            handleAuthenticationLoss();
    });
    QObject::connect(auth.get(), &AuthSession::signedIn, &application, [&] {
        refreshAuthenticatedServices();
        syncBalanceSocket();
    });
    QObject::connect(auth.get(), &AuthSession::tokensChanged, &application, [&] {
        syncBalanceSocket();
    });
    QObject::connect(auth.get(), &AuthSession::signedOut, &application, handleAuthenticationLoss);
    QObject::connect(auth.get(), &AuthSession::sessionExpired, &application, handleAuthenticationLoss);
    QObject::connect(balanceSocket.get(), &BalanceWebSocketClient::balanceUpdated, billing.get(),
        [billing = billing.get()](const QVariantMap &balance) {
            if (!billing->applyBalanceUpdate(balance))
                billing->refreshBalance();
        });
    // The session gates its local insufficient-credit state on the live
    // balance, so balance pushes are forwarded to the session controller.
    QObject::connect(billing.get(), &BillingModel::balanceChanged, &application,
        [billing = billing.get(), session = session.get()]() {
            if (billing && session)
                session->setAvailableCredits(billing->totalCredits());
        });
    QObject::connect(balanceSocket.get(), &BalanceWebSocketClient::bootstrapRefreshRequested,
                     &application, [&] { api->fetchBootstrap(); });
    QObject::connect(balanceSocket.get(), &BalanceWebSocketClient::forceDisconnectReceived,
                     &application, [&](const QString &reason) {
        const bool depleted = reason == QLatin1String("credits_depleted")
            || reason == QLatin1String("insufficient_credits")
            || reason == QLatin1String("credits_exhausted");
        if (depleted) {
            session->stopSession(QStringLiteral("credits-depleted"));
            controller->openDialog(QStringLiteral("insufficient-credits"),
                {{QStringLiteral("message"), QObject::tr("Your credits are depleted.")}});
        }
        controller->notify(QObject::tr("The live balance channel closed the session: %1").arg(reason),
                           QStringLiteral("warning"));
    });
    QObject::connect(billing.get(), &BillingModel::orderCreated, &application,
        [&](const QVariantMap &) { ensureBillingPolling(); });
    QObject::connect(billing.get(), &BillingModel::orderUpdated, &application,
        [&](const QVariantMap &) { ensureBillingPolling(); });
    QObject::connect(billing.get(), &BillingModel::orderFailed, &application,
        [&](const QVariantMap &) { ensureBillingPolling(); });

    // The bootstrap is fetched before anything else. Its product identity
    // decides whether the configuration may be applied and whether the session
    // may be restored.
    constexpr int kMaximumBootstrapAttempts = 3;
    constexpr int kBootstrapRetryDelayMs = 4000;
    auto requestBootstrap = [&] {
        if (shuttingDown || tenantRejected)
            return;
        ++bootstrapAttempts;
        api->fetchBootstrap();
    };
    bootstrapHandler = [&](const ApiResult &result) {
        if (shuttingDown)
            return;
        if (!result.ok) {
            // The tenant could not be verified, so no authenticated traffic runs.
            if (bootstrapAttempts < kMaximumBootstrapAttempts) {
                QTimer::singleShot(kBootstrapRetryDelayMs, &application, requestBootstrap);
            } else {
                tenantRejected = true;
                controller->setTenantValidated(false);
                controller->notify(QObject::tr("The server identity could not be verified. Sign-in stays unavailable until the deployment answers."), QStringLiteral("error"));
            }
            return;
        }
        if (!AppController::bootstrapTenantMatches(settings->productId(), result.data)) {
            tenantRejected = true;
            controller->setTenantValidated(false);
            controller->notify(QObject::tr("The server does not serve the configured product. The configuration was not applied."), QStringLiteral("error"));
            auth->shutdown();
            api->cancelAll();
            return;
        }

        const bool firstValidation = !tenantValidated;
        tenantValidated = true;
        controller->setTenantValidated(true);
        bootstrapPayload = result.data;
        // The server may report a canonical product identity that differs
        // from the configured alias (a renamed secondary slot). It becomes a
        // valid deep-link scheme and its native URL handler is registered, so
        // the browser return links of that slot reach the application.
        const QStringList schemes = AppController::deepLinkSchemesForBootstrap(
            settings->productId(), result.data);
        if (schemes != deepLinkSchemes) {
            deepLinkSchemes = schemes;
            controller->setDeepLinkSchemes(deepLinkSchemes);
            platform->setDeepLinkSchemes(deepLinkSchemes);
        }
        // The backend payment return links use the canonical product scheme,
        // so the native handler must accept it in addition to omegamorph.
        if (platform) {
            QString paymentScheme = AppController::canonicalProductId(result.data).trimmed();
            if (paymentScheme.isEmpty())
                paymentScheme = settings->productId().trimmed();
            platform->setPaymentReturnScheme(paymentScheme);
        }
        applyBootstrap(result.data, *settings, *controller);
        // Every accepted snapshot authorizes and canonicalizes the realtime
        // session start, its deferred start and its credential rotation.
        session->setBootstrap(result.data);
        const QString sessionModel = allowedSessionModel(session->model());
        if (!sessionModel.isEmpty() && sessionModel != session->model())
            session->setModel(sessionModel);
        if (firstValidation) {
            // Only a verified tenant may restore the session and start the
            // authenticated services.
            auth->restoreSession();
            refreshAuthenticatedServices();
            api->fetchHealth();
            api->fetchPlatformSettings();
            api->fetchStreamingAvailability();
            api->checkUpdate(DeviceIdentity::platform());
            // The deepfake disclosure is a first-run compliance gate. It is
            // deliberately suppressed in the capture and verification
            // harnesses, which drive their own dialog states.
            if (!shotMode && !verifyQml
                && !settings->value(QStringLiteral("session/deepfakeDisclosureAcknowledged"), false).toBool()
                && controller->activeDialog().isEmpty()) {
                controller->openDialog(QStringLiteral("deepfake-disclosure"));
            }
        }
        // A deep link of the canonical product scheme is handled now.
        if (!deferredDeepLinks.isEmpty()) {
            const QStringList accepted = deferredDeepLinks;
            deferredDeepLinks.clear();
            for (const QString &link : accepted) {
                if (platform->deepLinkSchemes().contains(deepLinkSchemeOf(link)))
                    platform->handleDeepLink(link);
            }
        }
        syncBalanceSocket();
    };

    auto shutdown = [&] {
        if (shuttingDown)
            return;
        shuttingDown = true;
        authenticatedServicesActive = false;
        balanceSocket->stop();
        controller->prepareForShutdown();
        session->stopSession(QStringLiteral("application-shutdown"));
        signaling->disconnectFromProxy();
        media->shutdown();
        billing->shutdown();
#if OMEGAMORPH_HAVE_LICENSE_CONTROLLER
        license->shutdown();
#endif
#if OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER
        presetSync->shutdown();
#endif
#if OMEGAMORPH_HAVE_ACCOUNT_SERVICES
        accountServices->reset();
#endif
        auth->shutdown();
        api->cancelAll();
    };
    QObject::connect(&application, &QCoreApplication::aboutToQuit, &application, shutdown);

    const char *uri = "OmegaMorph";
    QQmlApplicationEngine engine;
    auto *i18n = new LocaleController(&engine, &application);
    qmlRegisterSingletonInstance<AppController>(uri, 1, 0, "App", controller.get());
    qmlRegisterSingletonInstance<AuthSession>(uri, 1, 0, "Auth", auth.get());
    qmlRegisterSingletonInstance<SessionController>(uri, 1, 0, "Session", session.get());
    qmlRegisterSingletonInstance<Settings>(uri, 1, 0, "Config", settings.get());
    qmlRegisterSingletonInstance<ApiClient>(uri, 1, 0, "Api", api.get());
    qmlRegisterSingletonInstance<PresetModel>(uri, 1, 0, "Presets", presets.get());
    qmlRegisterSingletonInstance<UsageModel>(uri, 1, 0, "Usage", usage.get());
    qmlRegisterSingletonInstance<BillingModel>(uri, 1, 0, "Billing", billing.get());
    qmlRegisterSingletonInstance<MediaController>(uri, 1, 0, "Media", media.get());
    qmlRegisterSingletonInstance<LocaleController>(uri, 1, 0, "I18n", i18n);
    qmlRegisterSingletonInstance<PlatformServices>(uri, 1, 0, "Platform", platform.get());
#if OMEGAMORPH_HAVE_LICENSE_CONTROLLER
    qmlRegisterSingletonInstance<LicenseController>(uri, 1, 0, "License", license.get());
#endif
#if OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER
    qmlRegisterSingletonInstance<PresetSyncController>(uri, 1, 0, "PresetSync", presetSync.get());
#endif
#if OMEGAMORPH_HAVE_ACCOUNT_SERVICES
    qmlRegisterSingletonInstance<AccountServices>(uri, 1, 0, "AccountServices", accountServices.get());
#endif

    presets->load();
    bool creationFailed = false;
    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed, &application,
        [&creationFailed] {
            creationFailed = true;
        }, Qt::DirectConnection);
    engine.load(QUrl(QStringLiteral("qrc:/qt/qml/OmegaMorph/main.qml")));
    if (creationFailed || engine.rootObjects().isEmpty()) {
        shutdown();
        return 3;
    }
    if (auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst())) {
        platform->setSafeAreaWindow(window);
        // The shell's window geometry is the only valid reference for
        // responsive decisions: a page's own width is already inset by the
        // sidebar, so deriving breakpoints from it misclassifies the form
        // factor on every screen.
        auto syncWindowGeometry = [controller = controller.get(), window] {
            controller->setWindowWidth(static_cast<int>(window->width()));
            controller->setWindowHeight(static_cast<int>(window->height()));
        };
        syncWindowGeometry();
        QObject::connect(window, &QQuickWindow::widthChanged, &application, syncWindowGeometry);
        QObject::connect(window, &QQuickWindow::heightChanged, &application, syncWindowGeometry);
    }

    if (verifyQml) {
        startVerification(application, engine, *controller);
    } else if (shotMode) {
        startScreenshots(application, engine, *controller, shotDirectory);
    } else {
        QTimer::singleShot(0, &application, [&] {
            // The bootstrap identifies the tenant. The session is restored and
            // the authenticated services start only after that identity has
            // been verified against the configured product.
            requestBootstrap();
        });
        if (!startupDeepLinks.isEmpty()) {
            QTimer::singleShot(0, &application,
                [platform = platform.get(), startupDeepLinks, &deferredDeepLinks] {
                    for (const QString &link : startupDeepLinks)
                        dispatchApplicationDeepLink(platform, &deferredDeepLinks, link);
                });
        }
    }

    const int result = application.exec();
    if (verifyQml || shotMode)
        qInstallMessageHandler(g_previousHandler);
    return result;
}
