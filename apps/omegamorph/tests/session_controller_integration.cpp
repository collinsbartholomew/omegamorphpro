#include "session_controller_integration.h"

#include "core/MediaController.h"
#include "core/SessionController.h"
#include "services/ApiClient.h"
#include "services/DecartLiveKitSession.h"
#include "services/RealtimeSignaling.h"

#include <QtTest/QtTest>
#include <QDateTime>
#include <QHostAddress>
#include <QImage>
#include <QJsonDocument>
#include <QTcpServer>
#include <QTcpSocket>
#include <QThread>
#include <QUrl>
#include <QUrlQuery>

#ifdef OMEGAMORPH_WITH_DECART
#include <decart/models.h>
#endif

#include <memory>
#include <mutex>
#include <utility>

namespace {

const QString kJwt = QStringLiteral("user-jwt");

// The realtime origin must stay same-origin with the REST origin the fixture
// configured, so a loopback ws:// URL on the fixture's own port is trusted.
QString sameOriginRealtimeUrl(int port)
{
    return QStringLiteral("ws://127.0.0.1:%1/api/v1/realtime").arg(port);
}

struct RecordedRequest
{
    QString method;
    QString path;
    QHash<QString, QByteArray> headers;
    QByteArray body;
};

class LoopbackRest final : public QObject
{
public:
    ~LoopbackRest() override
    {
        for (auto *socket : m_buffers.keys()) {
            socket->abort();
            socket->deleteLater();
        }
    }

    bool start()
    {
        if (!m_server.listen(QHostAddress::LocalHost, 0))
            return false;
        connect(&m_server, &QTcpServer::newConnection, this, [this]() {
            while (m_server.hasPendingConnections()) {
                auto *socket = m_server.nextPendingConnection();
                connect(socket, &QTcpSocket::readyRead, this, [this, socket]() { read(socket); });
                connect(socket, &QTcpSocket::disconnected, this, [this, socket]() {
                    m_buffers.remove(socket);
                    socket->deleteLater();
                });
            }
        });
        return true;
    }

    bool isListening() const
    {
        return m_server.isListening();
    }

    QString baseUrl() const
    {
        return QStringLiteral("http://127.0.0.1:%1").arg(m_server.serverPort());
    }

    int serverPort() const
    {
        return m_server.serverPort();
    }

    int count(const QString &path) const
    {
        return static_cast<int>(requestsFor(path).size());
    }

    QList<RecordedRequest> requestsFor(const QString &path) const
    {
        QList<RecordedRequest> matches;
        for (const auto &request : requests) {
            if (request.path == path)
                matches.append(request);
        }
        return matches;
    }

    QList<RecordedRequest> requests;

private:
    void read(QTcpSocket *socket)
    {
        QByteArray &buffer = m_buffers[socket];
        buffer.append(socket->readAll());
        for (;;) {
            const qsizetype headerEnd = buffer.indexOf("\r\n\r\n");
            if (headerEnd < 0)
                return;
            const QList<QByteArray> lines = buffer.left(headerEnd).split('\n');
            if (lines.isEmpty())
                return;
            const QList<QByteArray> requestLine = lines.first().trimmed().split(' ');
            if (requestLine.size() < 2)
                return;
            qsizetype contentLength = 0;
            QHash<QString, QByteArray> headers;
            for (qsizetype i = 1; i < lines.size(); ++i) {
                const QByteArray line = lines.at(i).trimmed();
                const qsizetype colon = line.indexOf(':');
                if (colon <= 0)
                    continue;
                const QString name = QString::fromLatin1(line.left(colon).trimmed().toLower());
                const QByteArray value = line.mid(colon + 1).trimmed();
                headers.insert(name, value);
                if (name == QLatin1String("content-length"))
                    contentLength = value.toLongLong();
            }
            const qsizetype total = headerEnd + 4 + contentLength;
            if (buffer.size() < total)
                return;
            RecordedRequest request;
            request.method = QString::fromLatin1(requestLine.at(0));
            request.path = QString::fromLatin1(requestLine.at(1));
            request.headers = std::move(headers);
            request.body = buffer.mid(headerEnd + 4, contentLength);
            requests.append(std::move(request));
            buffer.remove(0, total);
        }
    }

    QTcpServer m_server;
    QHash<QTcpSocket *, QByteArray> m_buffers;
};

class FakeDecartDriver final : public DecartDriver
{
public:
    void connect(const DecartConnectConfig &nextConfig,
                 const DecartDriverCallbacks &nextCallbacks) override
    {
        {
            std::lock_guard lock(m_mutex);
            m_configs.append(nextConfig);
            m_callbacks = nextCallbacks;
            m_callbackHistory.append(nextCallbacks);
        }
        if (nextCallbacks.onSessionId)
            nextCallbacks.onSessionId(QStringLiteral("livekit-runtime-session"));
        if (nextCallbacks.onState)
            nextCallbacks.onState(QStringLiteral("connected"));
    }

    void disconnect() override
    {
        std::lock_guard lock(m_mutex);
        m_disconnectThread = QThread::currentThread();
        ++m_disconnectCalls;
    }

    void setPrompt(const QString &prompt, bool) override
    {
        std::lock_guard lock(m_mutex);
        m_prompts.append(prompt);
    }

    void setImage(const QString &image, const QString &prompt, bool) override
    {
        std::lock_guard lock(m_mutex);
        m_images.append(image);
        m_prompts.append(prompt);
    }

    void clearImage() override
    {
        std::lock_guard lock(m_mutex);
        m_images.append(QString());
    }

    void captureFrame(const QImage &) override
    {
    }

    void emitFrame(const QImage &image)
    {
        DecartDriverCallbacks callbacks;
        {
            std::lock_guard lock(m_mutex);
            callbacks = m_callbacks;
        }
        if (callbacks.onFrame)
            callbacks.onFrame(image);
    }

    // Retain every generation's callbacks so integration tests can inject the
    // native-driver race that occurs after a replacement dial has connected.
    void emitFrameAt(int callbackIndex, const QImage &image)
    {
        const DecartDriverCallbacks callbacks = callbacksAt(callbackIndex);
        if (callbacks.onFrame)
            callbacks.onFrame(image);
    }

    void emitStateAt(int callbackIndex, const QString &state)
    {
        const DecartDriverCallbacks callbacks = callbacksAt(callbackIndex);
        if (callbacks.onState)
            callbacks.onState(state);
    }

    void emitErrorAt(int callbackIndex, const QString &message, const QString &code)
    {
        const DecartDriverCallbacks callbacks = callbacksAt(callbackIndex);
        if (callbacks.onError)
            callbacks.onError(message, code);
    }

    void emitGenerationTickAt(int callbackIndex, double seconds)
    {
        const DecartDriverCallbacks callbacks = callbacksAt(callbackIndex);
        if (callbacks.onGenerationTick)
            callbacks.onGenerationTick(seconds);
    }

    int callbackCount() const
    {
        std::lock_guard lock(m_mutex);
        return m_callbackHistory.size();
    }

    QList<DecartConnectConfig> configs() const
    {
        std::lock_guard lock(m_mutex);
        return m_configs;
    }

    QStringList prompts() const
    {
        std::lock_guard lock(m_mutex);
        return m_prompts;
    }

    QStringList images() const
    {
        std::lock_guard lock(m_mutex);
        return m_images;
    }

    int disconnectCalls() const
    {
        std::lock_guard lock(m_mutex);
        return m_disconnectCalls;
    }

private:
    DecartDriverCallbacks callbacksAt(int index) const
    {
        std::lock_guard lock(m_mutex);
        if (index < 0 || index >= m_callbackHistory.size())
            return {};
        return m_callbackHistory.at(index);
    }

    mutable std::mutex m_mutex;
    QList<DecartConnectConfig> m_configs;
    DecartDriverCallbacks m_callbacks;
    QList<DecartDriverCallbacks> m_callbackHistory;
    QStringList m_prompts;
    QStringList m_images;
    QThread *m_disconnectThread = nullptr;
    int m_disconnectCalls = 0;
};

// The pinned SDK builds the signaling request itself as
// <realtime base><model.urlPath>?api_key=..&model=.., appending nothing else
// when no resolution or speed is requested. This seam reproduces that
// composition with the SDK's own public model table and then dials it over a
// real loopback socket, so the observed request target is the one the
// application handed to the transport.
QString streamPathFor(const QString &model)
{
#ifdef OMEGAMORPH_WITH_DECART
    return QString::fromStdString(decart::models::realtime(model.toStdString()).urlPath);
#else
    Q_UNUSED(model);
    return QStringLiteral("/v1/stream");
#endif
}

QString signingRequestFor(const DecartConnectConfig &config)
{
    QString signingUrl = config.baseUrl + streamPathFor(config.model);
    const auto appendQueryItem = [](QString &url, const QString &name, const QString &value) {
        url += (url.contains(QLatin1Char('?')) ? QStringLiteral("&")
                                               : QStringLiteral("?"))
            + name + QLatin1Char('=') + QString::fromUtf8(QUrl::toPercentEncoding(value));
    };
    appendQueryItem(signingUrl, QStringLiteral("api_key"), config.credential);
    appendQueryItem(signingUrl, QStringLiteral("model"), config.model);
    return signingUrl;
}

QString requestTargetOf(const QString &url)
{
    const QUrl parsed(url);
    return parsed.path() + QStringLiteral("?") + parsed.query(QUrl::FullyEncoded);
}

class LoopbackRealtime final : public QObject
{
public:
    ~LoopbackRealtime() override
    {
        for (auto *socket : m_buffers.keys()) {
            socket->abort();
            socket->deleteLater();
        }
    }

    bool start()
    {
        if (!m_server.listen(QHostAddress::LocalHost, 0))
            return false;
        connect(&m_server, &QTcpServer::newConnection, this, [this]() {
            while (m_server.hasPendingConnections()) {
                auto *socket = m_server.nextPendingConnection();
                connect(socket, &QTcpSocket::readyRead, this,
                        [this, socket]() { read(socket); });
            }
        });
        return true;
    }

    int port() const
    {
        return m_server.serverPort();
    }

    QStringList targets;

private:
    void read(QTcpSocket *socket)
    {
        QByteArray &buffer = m_buffers[socket];
        buffer.append(socket->readAll());
        const qsizetype headerEnd = buffer.indexOf("\r\n\r\n");
        if (headerEnd < 0)
            return;
        const QList<QByteArray> lines = buffer.left(headerEnd).split('\n');
        if (lines.isEmpty())
            return;
        const QList<QByteArray> requestLine = lines.first().trimmed().split(' ');
        if (requestLine.size() >= 2 && requestLine.first() == QByteArrayLiteral("GET"))
            targets.append(QString::fromLatin1(requestLine.at(1)));
        socket->write(QByteArrayLiteral(
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n"));
        socket->flush();
        m_buffers.remove(socket);
        socket->abort();
        socket->deleteLater();
    }

    QTcpServer m_server;
    QHash<QTcpSocket *, QByteArray> m_buffers;
};

class LoopbackDialDriver final : public DecartDriver
{
public:
    explicit LoopbackDialDriver(int port)
        : m_port(port)
    {
    }

    void connect(const DecartConnectConfig &config,
                 const DecartDriverCallbacks &callbacks) override
    {
        QTcpSocket socket;
        socket.connectToHost(QHostAddress::LocalHost, static_cast<quint16>(m_port));
        if (!socket.waitForConnected(5000)) {
            if (callbacks.onError)
                callbacks.onError(QStringLiteral("The loopback realtime server was unreachable"),
                                  QStringLiteral("loopback_unreachable"));
            return;
        }
        socket.write(QByteArrayLiteral("GET ")
                     + requestTargetOf(signingRequestFor(config)).toUtf8()
                     + QByteArrayLiteral(" HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                                         "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                                         "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                                         "Sec-WebSocket-Version: 13\r\n\r\n"));
        socket.flush();
        socket.waitForReadyRead(5000);
        socket.abort();
        if (callbacks.onSessionId)
            callbacks.onSessionId(QStringLiteral("loopback-runtime-session"));
        if (callbacks.onState)
            callbacks.onState(QStringLiteral("connected"));
    }

    void disconnect() override
    {
    }

    void setPrompt(const QString &, bool) override
    {
    }

    void setImage(const QString &, const QString &, bool) override
    {
    }

    void clearImage() override
    {
    }

    void captureFrame(const QImage &) override
    {
    }

private:
    int m_port;
};

struct Fixture
{
    Fixture()
        : api(QStringLiteral("secondary"))
        , signaling(QStringLiteral("secondary"), QStringLiteral("device-test"))
        , controller(&api, &signaling, &media)
        , fake(std::make_shared<FakeDecartDriver>())
    {
        rest.start();
        api.setBaseUrl(rest.baseUrl());
        api.setDeviceId(QStringLiteral("device-test"));
        signaling.setDriverFactory([driver = fake]() { return driver; });
        controller.setAccessToken(kJwt);
    }

    ~Fixture()
    {
        controller.stopSession(QStringLiteral("test-teardown"));
        media.shutdown();
    }

    LoopbackRest rest;
    ApiClient api;
    RealtimeSignaling signaling;
    MediaController media;
    SessionController controller;
    std::shared_ptr<FakeDecartDriver> fake;
};

ApiResult intentResult(const QString &realtimeUrl, quint64 operationId,
                      const QString &sessionId, const QString &credential)
{
    ApiResult result;
    result.ok = true;
    result.operationId = operationId;
    result.path = QStringLiteral("/api/v1/streaming/session-start");
    result.data = {
        {QStringLiteral("session_id"), sessionId},
        {QStringLiteral("realtime_base_url"), realtimeUrl},
        {QStringLiteral("api_key"), credential},
        {QStringLiteral("model"), QStringLiteral("lucy-2.6")},
        {QStringLiteral("credits_per_second"), 2.0},
        {QStringLiteral("credits"), QVariantMap{{QStringLiteral("total"), 42.0}}}
    };
    return result;
}

void finishIntent(Fixture &fixture, quint64 operationId, const QString &sessionId,
                  const QString &credential)
{
    ApiResult result = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                   operationId, sessionId, credential);
    emit fixture.api.requestFinished(operationId, result);
}

QJsonObject requestBody(const RecordedRequest &request)
{
    return QJsonDocument::fromJson(request.body).object();
}

QVariantMap bootstrapAllowing(const QStringList &models, const QString &defaultModel)
{
    return {{QStringLiteral("decart"), QVariantMap{
        {QStringLiteral("allowed_models"), models},
        {QStringLiteral("default_model"), defaultModel}
    }}};
}

QImage testFrame()
{
    QImage image(2, 2, QImage::Format_RGB32);
    image.fill(Qt::blue);
    return image;
}

void drainQueuedCallbacks()
{
    // Fake-driver entry points enqueue their main-thread callbacks synchronously.
    // Drain that batch, then downstream work queued by its observers, without a
    // wall-clock delay or weakening the negative stale-callback assertions.
    for (int pass = 0; pass < 2; ++pass) {
        QCoreApplication::sendPostedEvents();
        QCoreApplication::processEvents();
    }
}

} // namespace

void SessionControllerIntegrationTest::establishController(SessionController &controller,
                                                           SessionController::State state)
{
    controller.m_active = true;
    controller.m_startPending = false;
    controller.m_intentSessionId = QStringLiteral("intent-manual");
    controller.m_realtimeUrl = QStringLiteral("ws://127.0.0.1/api/v1/realtime");
    controller.m_realtimeCredential = QStringLiteral("consumed-credential");
    controller.m_signalingConnected = true;
    controller.m_answerReceived = true;
    controller.m_state = state;
}

void SessionControllerIntegrationTest::restCredentialReadinessAndCleanup()
{
    Fixture fixture;
    QVERIFY(fixture.rest.isListening());
    auto &controller = fixture.controller;
    controller.setPrompt(QStringLiteral("initial prompt"));
    controller.setReferenceImage(QStringLiteral("data:image/png;base64,AQID"));
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);

    QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), QStringLiteral("character-1"),
                                    QStringLiteral("hd")));
    const quint64 operation = controller.m_startOperation;
    QVERIFY(operation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);
    const auto initialRequest = fixture.rest.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).first();
    QCOMPARE(requestBody(initialRequest).value(QStringLiteral("character_id")).toString(),
             QStringLiteral("character-1"));
    QCOMPARE(requestBody(initialRequest).value(QStringLiteral("tier")).toString(), QStringLiteral("hd"));
    QVERIFY(!requestBody(initialRequest).contains(QStringLiteral("session_id")));
    QCOMPARE(initialRequest.headers.value(QStringLiteral("authorization")), QByteArray("Bearer user-jwt"));

    finishIntent(fixture, operation, QStringLiteral("intent-one"), QStringLiteral("credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(startedSpy.count(), 1, 1000);
    QCOMPARE(controller.state(), SessionController::State::Connected);
    QCOMPARE(controller.sessionId(), QStringLiteral("intent-one"));
    QCOMPARE(controller.creditsPerSecond(), 2.0);
    QCOMPARE(controller.availableCredits(), 42.0);
    QVERIFY(controller.m_answerReceived);
    QVERIFY(fixture.media.isPeerRunning());
    QCOMPARE(fixture.fake->configs().size(), 1);
    const DecartConnectConfig config = fixture.fake->configs().first();
    QCOMPARE(config.credential, QStringLiteral("credential-one"));
    QCOMPARE(config.intentId, QStringLiteral("intent-one"));
    QCOMPARE(config.tier, QStringLiteral("hd"));
    QVERIFY(config.credential != kJwt);
    QTRY_VERIFY_WITH_TIMEOUT(fixture.fake->images().contains(QStringLiteral("AQID")), 2000);

    fixture.fake->emitFrame(testFrame());
    QTRY_VERIFY_WITH_TIMEOUT(controller.hasFirstFrame(), 2000);
    QCOMPARE(controller.framesReceived(), quint64(1));
    QVERIFY(controller.submitPrompt(QStringLiteral("after connected")));
    QTRY_VERIFY_WITH_TIMEOUT(fixture.fake->prompts().contains(QStringLiteral("after connected")), 2000);

    emit fixture.signaling.connectedChanged();
    QCOMPARE(readySpy.count(), 1);
    QCOMPARE(fixture.fake->configs().size(), 1);

    controller.stopSession(QStringLiteral("user"));
    controller.stopSession(QStringLiteral("user-again"));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
    QTRY_VERIFY_WITH_TIMEOUT(fixture.fake->disconnectCalls() > 0, 2000);
    QCOMPARE(stoppedSpy.count(), 1);
    QVERIFY(!controller.isActive());
    QVERIFY(controller.m_realtimeCredential.isEmpty());
    QCOMPARE(controller.state(), SessionController::State::Idle);
}

void SessionControllerIntegrationTest::reconnectRotatesCredentialOnSameIntent()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
    QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {}, QStringLiteral("standard")));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);
    finishIntent(fixture, controller.m_startOperation, QStringLiteral("intent-stable"),
                 QStringLiteral("credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

    controller.reconnect();
    QCOMPARE(controller.reconnectAttempt(), 1);
    QVERIFY(controller.m_reconnectTimer.isActive());

    // Activating the pending manual retry replaces backoff with one immediate
    // same-intent rotation. Repeated clicks and stale timer callbacks are no-ops.
    controller.reconnect();
    QVERIFY(!controller.m_reconnectTimer.isActive());
    QVERIFY(controller.m_startPending);
    QCOMPARE(controller.reconnectAttempt(), 1);
    const quint64 rotationOperation = controller.m_startOperation;
    QVERIFY(rotationOperation > 0);
    controller.reconnect();
    QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
    QVERIFY(controller.m_startPending);
    QCOMPARE(controller.m_startOperation, rotationOperation);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);
    const auto rotationRequest = fixture.rest.requestsFor(QStringLiteral("/api/v1/streaming/session-start")).at(1);
    QCOMPARE(requestBody(rotationRequest).value(QStringLiteral("session_id")).toString(),
             QStringLiteral("intent-stable"));

    finishIntent(fixture, rotationOperation, QStringLiteral("intent-stable"),
                 QStringLiteral("credential-two"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(controller.sessionId(), QStringLiteral("intent-stable"));
    const auto configs = fixture.fake->configs();
    QCOMPARE(configs.size(), 2);
    QCOMPARE(configs.at(0).credential, QStringLiteral("credential-one"));
    QCOMPARE(configs.at(1).credential, QStringLiteral("credential-two"));
    QCOMPARE(configs.at(1).intentId, QStringLiteral("intent-stable"));
    QVERIFY(configs.at(1).credential != kJwt);
    controller.stopSession(QStringLiteral("test"));
    QVERIFY(controller.m_realtimeCredential.isEmpty());

    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    const int rejectedRequestBaseline = fixture.rest.count(startPath);
    const int rejectedConfigBaseline = fixture.fake->configs().size();
    QVERIFY(!controller.startSession(QStringLiteral("lucy-vton-3.6"), {},
                                     QStringLiteral("standard")));
    QCOMPARE(controller.state(), SessionController::State::Error);
    QCOMPARE(controller.errorCode(), QStringLiteral("model_not_allowed"));
    QVERIFY(!controller.isActive());
    QVERIFY(!controller.m_startPending);
    QCOMPARE(controller.m_startOperation, quint64(0));
    QCoreApplication::processEvents();
    QCOMPARE(fixture.rest.count(startPath), rejectedRequestBaseline);
    QCOMPARE(fixture.fake->configs().size(), rejectedConfigBaseline);

    controller.clearError();
    controller.setBootstrap({{QStringLiteral("decart"), QVariantMap{
        {QStringLiteral("allowed_models"), QStringList{QStringLiteral("lucy-2.1")}},
        {QStringLiteral("default_model"), QStringLiteral("lucy-2.1")}
    }}});
    QVERIFY(!controller.startSession(QStringLiteral("lucy-2.1"), {}, QStringLiteral("hd")));
    QCOMPARE(controller.state(), SessionController::State::Error);
    QCOMPARE(controller.errorCode(), QStringLiteral("speed_unsupported"));
    QVERIFY(!controller.isActive());
    QVERIFY(!controller.m_startPending);
    QCOMPARE(controller.m_startOperation, quint64(0));
    QCoreApplication::processEvents();
    QCOMPARE(fixture.rest.count(startPath), rejectedRequestBaseline);
    QCOMPARE(fixture.fake->configs().size(), rejectedConfigBaseline);

    controller.clearError();
    controller.setBootstrap({{QStringLiteral("decart"), QVariantMap{
        {QStringLiteral("allowed_models"), QStringList{QStringLiteral("lucy-latest"),
                                                        QStringLiteral("lucy-vton-3.6")}},
        {QStringLiteral("default_model"), QStringLiteral("lucy-latest")}
    }}});
    const int aliasRequestBaseline = fixture.rest.count(startPath);
    const int aliasReadyBaseline = readySpy.count();
    const int aliasStartedBaseline = startedSpy.count();
    const int aliasConfigBaseline = fixture.fake->configs().size();
    QVERIFY(controller.startSession(QStringLiteral(" lucy-latest "), {},
                                    QStringLiteral("hd")));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), aliasRequestBaseline + 1, 2000);
    const auto aliasInitialRequest = fixture.rest.requestsFor(startPath).at(aliasRequestBaseline);
    QCOMPARE(requestBody(aliasInitialRequest).value(QStringLiteral("model")).toString(),
             QStringLiteral("lucy-2.6"));
    QCOMPARE(requestBody(aliasInitialRequest).value(QStringLiteral("tier")).toString(),
             QStringLiteral("hd"));
    QVERIFY(!requestBody(aliasInitialRequest).contains(QStringLiteral("session_id")));
    const quint64 aliasInitialOperation = controller.m_startOperation;
    finishIntent(fixture, aliasInitialOperation, QStringLiteral("registry-alias-intent"),
                 QStringLiteral("alias-credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), aliasReadyBaseline + 1, 5000);
    QCOMPARE(startedSpy.count(), aliasStartedBaseline + 1);
    QCOMPARE(controller.model(), QStringLiteral("lucy-2.6"));
    QCOMPARE(controller.sessionId(), QStringLiteral("registry-alias-intent"));
    QCOMPARE(fixture.fake->configs().size(), aliasConfigBaseline + 1);
    QCOMPARE(fixture.fake->configs().last().model, QStringLiteral("lucy-2.6"));
    QCOMPARE(fixture.fake->configs().last().tier, QStringLiteral("hd"));

    controller.reconnect();
    controller.reconnect();
    QVERIFY(controller.m_startPending);
    const quint64 aliasRotationOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), aliasRequestBaseline + 2, 2000);
    const auto aliasRotationRequest = fixture.rest.requestsFor(startPath).at(aliasRequestBaseline + 1);
    QCOMPARE(requestBody(aliasRotationRequest).value(QStringLiteral("model")).toString(),
             QStringLiteral("lucy-2.6"));
    QCOMPARE(requestBody(aliasRotationRequest).value(QStringLiteral("tier")).toString(),
             QStringLiteral("hd"));
    QCOMPARE(requestBody(aliasRotationRequest).value(QStringLiteral("session_id")).toString(),
             QStringLiteral("registry-alias-intent"));
    finishIntent(fixture, aliasRotationOperation, QStringLiteral("registry-alias-intent"),
                 QStringLiteral("alias-credential-two"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), aliasReadyBaseline + 2, 5000);
    QCOMPARE(startedSpy.count(), aliasStartedBaseline + 1);
    QCOMPARE(fixture.fake->configs().size(), aliasConfigBaseline + 2);
    QCOMPARE(fixture.fake->configs().last().model, QStringLiteral("lucy-2.6"));
    QCOMPARE(fixture.fake->configs().last().credential, QStringLiteral("alias-credential-two"));
    QCOMPARE(fixture.fake->configs().last().intentId, QStringLiteral("registry-alias-intent"));

    // Revoking the active model must end the current intent without issuing a
    // new session-start under the revoked identifier.
    controller.setBootstrap({{QStringLiteral("decart"), QVariantMap{
        {QStringLiteral("allowed_models"), QStringList{QStringLiteral("lucy-vton-3.6")}},
        {QStringLiteral("default_model"), QStringLiteral("lucy-vton-3.6")}
    }}});
    controller.reconnect();
    QCOMPARE(controller.state(), SessionController::State::Error);
    QCOMPARE(controller.errorCode(), QStringLiteral("model_not_allowed"));
    QVERIFY(!controller.isActive());
    QVERIFY(!controller.m_startPending);
    QCOMPARE(controller.m_startOperation, quint64(0));
    QVERIFY(!controller.m_reconnectTimer.isActive());
    QCoreApplication::processEvents();
    QCOMPARE(fixture.rest.count(startPath), aliasRequestBaseline + 2);
    QCOMPARE(fixture.fake->configs().size(), aliasConfigBaseline + 2);

    // A model excluded by the fallback remains available when bootstrap
    // explicitly offers it, and its canonical id reaches REST and the SDK.
    controller.clearError();
    QVERIFY(controller.startSession(QStringLiteral("lucy-vton-3.6"), {},
                                    QStringLiteral("standard")));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), aliasRequestBaseline + 3, 2000);
    const auto vtonRequest = fixture.rest.requestsFor(startPath).at(aliasRequestBaseline + 2);
    QCOMPARE(requestBody(vtonRequest).value(QStringLiteral("model")).toString(),
             QStringLiteral("lucy-vton-3.6"));
    QCOMPARE(requestBody(vtonRequest).value(QStringLiteral("tier")).toString(),
             QStringLiteral("standard"));
    ApiResult vtonResult = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()), controller.m_startOperation,
                                        QStringLiteral("registry-vton-intent"),
                                        QStringLiteral("vton-credential"));
    vtonResult.data.insert(QStringLiteral("model"), QStringLiteral("lucy-vton-3.6"));
    emit fixture.api.requestFinished(vtonResult.operationId, vtonResult);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), aliasReadyBaseline + 3, 5000);
    QCOMPARE(startedSpy.count(), aliasStartedBaseline + 2);
    QCOMPARE(controller.model(), QStringLiteral("lucy-vton-3.6"));
    QCOMPARE(fixture.fake->configs().size(), aliasConfigBaseline + 3);
    QCOMPARE(fixture.fake->configs().last().model, QStringLiteral("lucy-vton-3.6"));
    QCOMPARE(fixture.fake->configs().last().tier, QStringLiteral("standard"));
    controller.stopSession(QStringLiteral("registry-test"));
    const auto runAllowlistAdmissionAudit = []() {
        const QString admissionStartPath = QStringLiteral("/api/v1/streaming/session-start");
        const QString endPath = QStringLiteral("/api/v1/streaming/end");
        const QVariantMap allowLucy = bootstrapAllowing(
            {QStringLiteral("lucy-2.6")}, QStringLiteral("lucy-2.6"));
        const QVariantMap allowVton = bootstrapAllowing(
            {QStringLiteral("lucy-vton-3.6")}, QStringLiteral("lucy-vton-3.6"));
        {
            // startSession() admits the selection, then an observer revokes it from
            // activeChanged before requestInitialCredential() performs its own guard.
            Fixture admissionFixture;
            auto &admissionController = admissionFixture.controller;
            admissionController.setBootstrap(allowLucy);
            bool revoked = false;
            QObject::connect(&admissionController, &SessionController::activeChanged, &admissionController,
                    [&admissionController, &revoked, &allowVton]() {
                if (!revoked && admissionController.isActive()) {
                    revoked = true;
                    admissionController.setBootstrap(allowVton);
                }
            });
            QSignalSpy admissionStoppedSpy(&admissionController, &SessionController::sessionStopped);
            QVERIFY(!admissionController.startSession());
            QVERIFY(revoked);
            QCOMPARE(admissionController.state(), SessionController::State::Error);
            QCOMPARE(admissionController.errorCode(), QStringLiteral("model_not_allowed"));
            QVERIFY(!admissionController.isActive());
            QCOMPARE(admissionStoppedSpy.count(), 1);
            QCoreApplication::processEvents();
            QCOMPARE(admissionFixture.rest.count(admissionStartPath), 0);
            QCOMPARE(admissionFixture.fake->configs().size(), 0);
        }
        {
            // A deferred initial start is admitted again on resume, not merely when
            // the suspended start request was first accepted.
            Fixture admissionFixture;
            auto &admissionController = admissionFixture.controller;
            admissionController.setBootstrap(allowLucy);
            admissionController.setApplicationState(Qt::ApplicationSuspended);
            QVERIFY(admissionController.startSession());
            admissionController.setBootstrap(allowVton);
            admissionController.setApplicationState(Qt::ApplicationActive);
            QCOMPARE(admissionController.state(), SessionController::State::Error);
            QCOMPARE(admissionController.errorCode(), QStringLiteral("model_not_allowed"));
            QVERIFY(!admissionController.isActive());
            QVERIFY(!admissionController.m_reconnectOnResume);
            QCoreApplication::processEvents();
            QCOMPARE(admissionFixture.rest.count(admissionStartPath), 0);
            QCOMPARE(admissionFixture.fake->configs().size(), 0);
        }
        {
            // Timer-driven rotation must not bypass the manual reconnect guard.
            Fixture admissionFixture;
            auto &admissionController = admissionFixture.controller;
            admissionController.setBootstrap(allowLucy);
            QSignalSpy admissionReadySpy(&admissionController, &SessionController::sessionReady);
            QSignalSpy admissionStoppedSpy(&admissionController, &SessionController::sessionStopped);
            QVERIFY(admissionController.startSession());
            finishIntent(admissionFixture, admissionController.m_startOperation, QStringLiteral("timer-allowlist-intent"),
                         QStringLiteral("timer-credential"));
            QTRY_COMPARE_WITH_TIMEOUT(admissionReadySpy.count(), 1, 5000);
            QTRY_COMPARE_WITH_TIMEOUT(admissionFixture.rest.count(admissionStartPath), 1, 2000);
            admissionController.reconnect();
            QVERIFY(admissionController.m_reconnectTimer.isActive());
            admissionController.setBootstrap(allowVton);
            QMetaObject::invokeMethod(&admissionController.m_reconnectTimer, "timeout", Qt::DirectConnection);
            QCOMPARE(admissionController.state(), SessionController::State::Error);
            QCOMPARE(admissionController.errorCode(), QStringLiteral("model_not_allowed"));
            QVERIFY(!admissionController.isActive());
            QVERIFY(!admissionController.m_startPending);
            QCOMPARE(admissionStoppedSpy.count(), 1);
            QCoreApplication::processEvents();
            QCOMPARE(admissionFixture.rest.count(admissionStartPath), 1);
            QCOMPARE(admissionFixture.fake->configs().size(), 1);
            QTRY_COMPARE_WITH_TIMEOUT(admissionFixture.rest.count(endPath), 1, 2000);
        }
        {
            // The resume entry point repeats the same guard before rotating an
            // existing intent, and leaves no deferred retry behind after rejection.
            Fixture admissionFixture;
            auto &admissionController = admissionFixture.controller;
            admissionController.setBootstrap(allowLucy);
            QSignalSpy admissionReadySpy(&admissionController, &SessionController::sessionReady);
            QVERIFY(admissionController.startSession());
            finishIntent(admissionFixture, admissionController.m_startOperation, QStringLiteral("resume-allowlist-intent"),
                         QStringLiteral("resume-credential"));
            QTRY_COMPARE_WITH_TIMEOUT(admissionReadySpy.count(), 1, 5000);
            QTRY_COMPARE_WITH_TIMEOUT(admissionFixture.rest.count(admissionStartPath), 1, 2000);
            admissionController.setApplicationState(Qt::ApplicationSuspended);
            admissionController.setBootstrap(allowVton);
            admissionController.setApplicationState(Qt::ApplicationActive);
            QCOMPARE(admissionController.state(), SessionController::State::Error);
            QCOMPARE(admissionController.errorCode(), QStringLiteral("model_not_allowed"));
            QVERIFY(!admissionController.isActive());
            QVERIFY(!admissionController.m_startPending);
            QVERIFY(!admissionController.m_reconnectOnResume);
            QVERIFY(!admissionController.m_reconnectTimer.isActive());
            QCoreApplication::processEvents();
            QCOMPARE(admissionFixture.rest.count(admissionStartPath), 1);
            QTRY_COMPARE_WITH_TIMEOUT(admissionFixture.rest.count(endPath), 1, 2000);
        }
        {
            // Response-time allowlist revocation rejects a credential even when the
            // same-intent REST request was admitted while the model was allowed.
            Fixture admissionFixture;
            auto &admissionController = admissionFixture.controller;
            admissionController.setBootstrap(allowLucy);
            QSignalSpy admissionReadySpy(&admissionController, &SessionController::sessionReady);
            QSignalSpy admissionStoppedSpy(&admissionController, &SessionController::sessionStopped);
            QVERIFY(admissionController.startSession());
            finishIntent(admissionFixture, admissionController.m_startOperation, QStringLiteral("response-allowlist-intent"),
                         QStringLiteral("credential-one"));
            QTRY_COMPARE_WITH_TIMEOUT(admissionReadySpy.count(), 1, 5000);
            QTRY_COMPARE_WITH_TIMEOUT(admissionFixture.rest.count(admissionStartPath), 1, 2000);
            admissionController.reconnect();
            admissionController.reconnect();
            const quint64 admissionRotationOperation = admissionController.m_startOperation;
            QVERIFY(admissionRotationOperation > 0);
            QTRY_COMPARE_WITH_TIMEOUT(admissionFixture.rest.count(admissionStartPath), 2, 2000);
            admissionController.setBootstrap(allowVton);
            finishIntent(admissionFixture, admissionRotationOperation, QStringLiteral("response-allowlist-intent"),
                         QStringLiteral("revoked-credential"));
            QCOMPARE(admissionController.state(), SessionController::State::Error);
            QCOMPARE(admissionController.errorCode(), QStringLiteral("invalid_response"));
            QVERIFY(!admissionController.isActive());
            QVERIFY(admissionController.m_realtimeCredential.isEmpty());
            QCOMPARE(admissionReadySpy.count(), 1);
            QCOMPARE(admissionStoppedSpy.count(), 1);
            QCOMPARE(admissionFixture.fake->configs().size(), 1);
            QTRY_COMPARE_WITH_TIMEOUT(admissionFixture.rest.count(endPath), 1, 2000);
            QCOMPARE(requestBody(admissionFixture.rest.requestsFor(endPath).first())
                         .value(QStringLiteral("session_id")).toString(),
                     QStringLiteral("response-allowlist-intent"));
        }
        {
            // The response guard includes speed admission, not just model
            // membership. The backend reports no tier, so the locally selected
            // speed decides whether a substituted model is admissible.
            Fixture admissionFixture;
            auto &admissionController = admissionFixture.controller;
            admissionController.setBootstrap(bootstrapAllowing(
                {QStringLiteral("lucy-2.6"), QStringLiteral("lucy-2.1")},
                QStringLiteral("lucy-2.6")));
            QVERIFY(admissionController.startSession(QStringLiteral("lucy-2.6"), {},
                                            QStringLiteral("hd")));
            const quint64 operation = admissionController.m_startOperation;
            QTRY_COMPARE_WITH_TIMEOUT(admissionFixture.rest.count(admissionStartPath), 1, 2000);
            ApiResult response = intentResult(
                sameOriginRealtimeUrl(admissionFixture.rest.serverPort()), operation,
                QStringLiteral("tier-response-intent"),
                QStringLiteral("unused-hd-credential"));
            response.data.insert(QStringLiteral("model"), QStringLiteral("lucy-2.1"));
            emit admissionFixture.api.requestFinished(operation, response);
            QCOMPARE(admissionController.state(), SessionController::State::Error);
            QCOMPARE(admissionController.errorCode(), QStringLiteral("invalid_response"));
            QVERIFY(!admissionController.isActive());
            QVERIFY(admissionController.m_realtimeCredential.isEmpty());
            QCOMPARE(admissionController.model(), QStringLiteral("lucy-2.6"));
            QCOMPARE(admissionController.tier(), QStringLiteral("hd"));
            QCOMPARE(admissionFixture.fake->configs().size(), 0);
            QTRY_COMPARE_WITH_TIMEOUT(admissionFixture.rest.count(endPath), 1, 2000);
        }
    };
    runAllowlistAdmissionAudit();
}

void SessionControllerIntegrationTest::staleIntentAndOutOfOrderEvents()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    QVERIFY(controller.startSession());
    const quint64 first = controller.m_startOperation;
    controller.stopSession(QStringLiteral("cancel-first"));
    QVERIFY(controller.startSession());
    const quint64 second = controller.m_startOperation;

    finishIntent(fixture, first, QStringLiteral("stale-intent"), QStringLiteral("stale-key"));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
    QVERIFY(controller.m_startPending);
    QCOMPARE(controller.m_startOperation, second);
    QVERIFY(controller.sessionId().isEmpty());
    QCOMPARE(fixture.fake->configs().size(), 0);

    ApiResult staleFailure;
    staleFailure.operationId = first;
    staleFailure.path = QStringLiteral("/api/v1/streaming/session-start");
    staleFailure.code = QStringLiteral("insufficient_credits");
    staleFailure.message = QStringLiteral("stale failure");
    staleFailure.httpStatus = 402;
    emit fixture.api.requestFinished(first, staleFailure);
    QVERIFY(controller.m_startPending);
    QCOMPARE(controller.state(), SessionController::State::Connecting);

    controller.stopSession(QStringLiteral("cancel-second"));
    QVERIFY(controller.startSession());
    const quint64 third = controller.m_startOperation;
    finishIntent(fixture, second, QStringLiteral("second-stale"), QStringLiteral("stale-key-two"));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 2, 2000);
    QCOMPARE(controller.m_startOperation, third);

    ApiResult missingCredential = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()), third,
                                            QStringLiteral("third-intent"), QString());
    emit fixture.api.requestFinished(third, missingCredential);
    QCOMPARE(controller.state(), SessionController::State::Error);
    QCOMPARE(controller.errorCode(), QStringLiteral("invalid_response"));
    QVERIFY(!controller.isActive());
    QCOMPARE(fixture.fake->configs().size(), 0);
    QVERIFY(controller.m_realtimeCredential.isEmpty());

    controller.clearError();
    establishController(controller, SessionController::State::Reconnecting);
    controller.m_answerReceived = false;
    QSignalSpy rejectedSpy(&controller, &SessionController::commandRejected);
    emit fixture.signaling.generationStarted();
    emit fixture.signaling.generationTick(9.0);
    emit fixture.signaling.generationEnded(9.0, QStringLiteral("late"));
    emit fixture.signaling.queuePositionChanged(2, 4);
    emit fixture.signaling.promptAck(false, QStringLiteral("late rejection"));
    emit fixture.media.remoteFrameReady(testFrame());
    QCOMPARE(controller.state(), SessionController::State::Reconnecting);
    QCOMPARE(controller.generationSeconds(), 0.0);
    QCOMPARE(controller.framesReceived(), quint64(0));
    QCOMPARE(rejectedSpy.count(), 0);
    controller.stopSession(QStringLiteral("test"));

    QSignalSpy relocatedReadySpy(&controller, &SessionController::sessionReady);
    const QString relocatedEndPath = QStringLiteral("/api/v1/streaming/end");
    const auto endedIntents = [&fixture, &relocatedEndPath]() {
        QStringList ids;
        for (const auto &request : fixture.rest.requestsFor(relocatedEndPath))
            ids.append(requestBody(request).value(QStringLiteral("session_id")).toString());
        return ids;
    };
    const int dialBaseline = fixture.fake->configs().size();

    // A relocated origin that is not the configured API origin must never be
    // dialed: the single-use handshake credential stays unspent.
    QVERIFY(controller.startSession());
    ApiResult relocated = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                       controller.m_startOperation,
                                       QStringLiteral("relocated-intent"),
                                       QStringLiteral("relocated-credential"));
    relocated.data.insert(QStringLiteral("realtime_base_url"),
                          QStringLiteral("wss://backend.test/tenant-a/edge/realtime"));
    emit fixture.api.requestFinished(relocated.operationId, relocated);
    QCOMPARE(controller.state(), SessionController::State::Error);
    QCOMPARE(controller.errorCode(), QStringLiteral("untrusted_realtime_url"));
    QVERIFY(!controller.isActive());
    QVERIFY(controller.m_realtimeCredential.isEmpty());
    QVERIFY(controller.sessionId().isEmpty());
    QCOMPARE(fixture.fake->configs().size(), dialBaseline);
    QTRY_VERIFY_WITH_TIMEOUT(endedIntents().contains(QStringLiteral("relocated-intent")), 2000);
    controller.clearError();

    // A same-origin relocation of the backend path is still honored.
    const QString relocatedUrl = QStringLiteral("ws://127.0.0.1:%1/tenant-a/edge/realtime")
                                     .arg(fixture.rest.serverPort());
    QVERIFY(controller.startSession());
    ApiResult moved = intentResult(relocatedUrl, controller.m_startOperation,
                                   QStringLiteral("moved-intent"),
                                   QStringLiteral("moved-credential"));
    moved.data.insert(QStringLiteral("realtime_base_url"), relocatedUrl);
    emit fixture.api.requestFinished(moved.operationId, moved);
    QTRY_COMPARE_WITH_TIMEOUT(relocatedReadySpy.count(), 1, 5000);
    QCOMPARE(controller.m_realtimeUrl, relocatedUrl);
    QCOMPARE(fixture.fake->configs().size(), dialBaseline + 1);
    QCOMPARE(fixture.fake->configs().first().baseUrl, relocatedUrl);
    QCOMPARE(fixture.fake->configs().first().intentId, QStringLiteral("moved-intent"));
    controller.stopSession(QStringLiteral("relocated-test"));

    const QStringList malformedUrls = {
        QString(),
        QStringLiteral("not a URL"),
        QStringLiteral("ftp://backend.test/tenant-a/edge/realtime"),
        QStringLiteral("wss://user:secret@backend.test/tenant-a/edge/realtime"),
        QStringLiteral("ws://user:secret@backend.test/tenant-a/edge/realtime"),
        QStringLiteral("wss:/missing-host"),
        QStringLiteral("wss://backend.test:invalid/tenant-a/edge/realtime"),
        QStringLiteral("wss://backend.test/%zz")
    };
    for (const QString &malformedUrl : malformedUrls) {
        QVERIFY2(controller.startSession(), qPrintable(malformedUrl));
        ApiResult malformed = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                           controller.m_startOperation,
                                           QStringLiteral("malformed-url-intent"),
                                           QStringLiteral("unused-credential"));
        malformed.data.insert(QStringLiteral("realtime_base_url"), malformedUrl);
        emit fixture.api.requestFinished(malformed.operationId, malformed);
        QVERIFY2(controller.state() == SessionController::State::Error,
                 qPrintable(malformedUrl));
        QCOMPARE(controller.errorCode(), QStringLiteral("invalid_response"));
        QVERIFY(!controller.isActive());
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        QVERIFY(controller.sessionId().isEmpty());
        QCOMPARE(fixture.fake->configs().size(), dialBaseline + 1);
        controller.clearError();
    }

    // A syntactically valid but foreign origin, and a loopback origin that
    // mismatches the API scheme, are untrusted rather than malformed.
    const QString loopbackOrigin = QStringLiteral("127.0.0.1:%1").arg(fixture.rest.serverPort());
    const QStringList untrustedUrls = {
        QStringLiteral("ws://backend.test/tenant-a/edge/realtime"),
        QStringLiteral("wss://") + loopbackOrigin + QStringLiteral("/api/v1/realtime"),
        QStringLiteral("ws://127.0.0.1:9/api/v1/realtime")
    };
    for (const QString &untrustedUrl : untrustedUrls) {
        QVERIFY2(controller.startSession(), qPrintable(untrustedUrl));
        ApiResult untrusted = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                           controller.m_startOperation,
                                           QStringLiteral("untrusted-intent"),
                                           QStringLiteral("unused-credential"));
        untrusted.data.insert(QStringLiteral("realtime_base_url"), untrustedUrl);
        emit fixture.api.requestFinished(untrusted.operationId, untrusted);
        QVERIFY2(controller.state() == SessionController::State::Error,
                 qPrintable(untrustedUrl));
        QCOMPARE(controller.errorCode(), QStringLiteral("untrusted_realtime_url"));
        QVERIFY(!controller.isActive());
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        QVERIFY(controller.sessionId().isEmpty());
        QCOMPARE(fixture.fake->configs().size(), dialBaseline + 1);
        controller.clearError();
    }

    const auto runRotationStress = [] {
        Fixture stressFixture;
        auto &stressController = stressFixture.controller;
        const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
        const QString endPath = QStringLiteral("/api/v1/streaming/end");
        const QString intent = QStringLiteral("rotation-stress-intent");
        QSignalSpy readySpy(&stressController, &SessionController::sessionReady);
        QSignalSpy startedSpy(&stressController, &SessionController::sessionStarted);
        QSignalSpy stoppedSpy(&stressController, &SessionController::sessionStopped);
        QSignalSpy errorSpy(&stressController, &SessionController::errorOccurred);
        QVERIFY(stressController.startSession());
        finishIntent(stressFixture, stressController.m_startOperation, intent,
                     QStringLiteral("stress-credential-0"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(stressFixture.rest.count(startPath), 1, 2000);
        QSet<QString> observedCredentials{QStringLiteral("stress-credential-0")};
        constexpr int rotations = 6;
        for (int rotation = 1; rotation <= rotations; ++rotation) {
            stressController.reconnect();
            stressController.reconnect();
            QVERIFY(stressController.m_startPending);
            const quint64 operation = stressController.m_startOperation;
            QVERIFY(operation > 0);
            stressController.reconnect();
            QMetaObject::invokeMethod(&stressController.m_reconnectTimer,
                                      "timeout", Qt::DirectConnection);
            QCOMPARE(stressController.m_startOperation, operation);
            QTRY_COMPARE_WITH_TIMEOUT(stressFixture.rest.count(startPath), rotation + 1, 2000);
            const auto request = stressFixture.rest.requestsFor(startPath).at(rotation);
            QCOMPARE(requestBody(request).value(QStringLiteral("session_id")).toString(), intent);
            const QString credential = QStringLiteral("stress-credential-%1").arg(rotation);
            finishIntent(stressFixture, operation, intent, credential);
            QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), rotation + 1, 5000);
            QCOMPARE(startedSpy.count(), 1);
            QCOMPARE(stressController.sessionId(), intent);
            QCOMPARE(stressController.reconnectAttempt(), 0);
            QVERIFY(stressController.m_realtimeCredential.isEmpty());
            QVERIFY(stressController.m_firstFrameTimer.isActive());
            QCOMPARE(stressFixture.fake->configs().size(), rotation + 1);
            QCOMPARE(stressFixture.fake->callbackCount(), rotation + 1);
            QCOMPARE(stressFixture.fake->configs().last().intentId, intent);
            QCOMPARE(stressFixture.fake->configs().last().credential, credential);
            QVERIFY(credential != kJwt);
            observedCredentials.insert(credential);

            // Bursts from every superseded native generation must be inert even
            // when they carry a terminal code or arrive after the new readiness.
            const int staleCallback = rotation - 1;
            for (int burst = 0; burst < 5; ++burst) {
                stressFixture.fake->emitErrorAt(staleCallback,
                                                QStringLiteral("stale terminal failure"),
                                                QStringLiteral("session_revoked"));
                stressFixture.fake->emitStateAt(staleCallback, QStringLiteral("disconnected"));
                stressFixture.fake->emitGenerationTickAt(staleCallback, 50.0 + burst);
                stressFixture.fake->emitFrameAt(staleCallback, testFrame());
            }
            drainQueuedCallbacks();
            QVERIFY(stressController.isActive());
            QVERIFY(stressController.isConnected());
            QCOMPARE(stressController.state(), SessionController::State::Connected);
            QVERIFY(stressController.errorCode().isEmpty());
            QCOMPARE(stressController.generationSeconds(), 0.0);
            QCOMPARE(stressController.framesReceived(), quint64(0));
            QCOMPARE(stressController.reconnectAttempt(), 0);
            QVERIFY(stressController.m_firstFrameTimer.isActive());
            QCOMPARE(stoppedSpy.count(), 0);
            QCOMPARE(errorSpy.count(), 0);
            QVERIFY(!stressController.m_endedIntentIds.contains(intent));

            stressFixture.fake->emitFrameAt(rotation, testFrame());
            QTRY_COMPARE_WITH_TIMEOUT(stressController.framesReceived(), quint64(1), 2000);
            QVERIFY(!stressController.m_firstFrameTimer.isActive());
            QCOMPARE(stressController.state(), SessionController::State::Generating);
        }
        QCOMPARE(observedCredentials.size(), rotations + 1);
        QCoreApplication::processEvents();
        QCOMPARE(stressFixture.rest.count(endPath), 0);

        stressController.stopSession(QStringLiteral("rotation-stress-stop"));
        stressController.stopSession(QStringLiteral("rotation-stress-duplicate"));
        QCOMPARE(stoppedSpy.count(), 1);
        QTRY_COMPARE_WITH_TIMEOUT(stressFixture.rest.count(endPath), 1, 2000);
        const int finalCallback = rotations;
        for (int burst = 0; burst < 10; ++burst) {
            stressFixture.fake->emitErrorAt(finalCallback, QStringLiteral("late terminal"),
                                            QStringLiteral("session_revoked"));
            stressFixture.fake->emitStateAt(finalCallback, QStringLiteral("connected"));
            stressFixture.fake->emitFrameAt(finalCallback, testFrame());
        }
        drainQueuedCallbacks();
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(errorSpy.count(), 0);
        QVERIFY(!stressController.isActive());
        QCOMPARE(stressController.framesReceived(), quint64(0));
        QCOMPARE(stressFixture.rest.count(endPath), 1);
    };
    runRotationStress();
}

void SessionControllerIntegrationTest::reconnectExhaustionIsTerminal()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    establishController(controller, SessionController::State::Connected);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
    QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);

    for (int attempt = 1; attempt <= SessionController::maxReconnectAttempts(); ++attempt) {
        emit fixture.signaling.errorOccurred(QStringLiteral("network unavailable"),
                                             QStringLiteral("socket_error"));
        QCOMPARE(controller.reconnectAttempt(), attempt);
        QVERIFY(controller.m_reconnectTimer.isActive());
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        controller.m_reconnectTimer.stop();
        controller.m_signalingConnected = false;
    }
    emit fixture.signaling.errorOccurred(QStringLiteral("network unavailable"),
                                         QStringLiteral("socket_error"));
    QCOMPARE(controller.state(), SessionController::State::Error);
    QCOMPARE(controller.errorCode(), QStringLiteral("reconnect_failed"));
    QVERIFY(!controller.isActive());
    QCOMPARE(stoppedSpy.count(), 1);
    QCOMPARE(errorSpy.count(), 1);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
    controller.stopSession(QStringLiteral("again"));
    QCOMPARE(stoppedSpy.count(), 1);
}

void SessionControllerIntegrationTest::billingAndMaintenanceErrors()
{
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy creditsSpy(&controller, &SessionController::insufficientCredits);
        QVERIFY(controller.startSession());
        ApiResult failure;
        failure.operationId = controller.m_startOperation;
        failure.path = QStringLiteral("/api/v1/streaming/session-start");
        failure.httpStatus = 402;
        failure.code = QStringLiteral("insufficient_credits");
        failure.message = QStringLiteral("insufficient credits");
        emit fixture.api.requestFinished(failure.operationId, failure);
        QCOMPARE(controller.state(), SessionController::State::InsufficientCredits);
        QVERIFY(!controller.isActive());
        QCOMPARE(creditsSpy.count(), 1);
        QCOMPARE(fixture.fake->configs().size(), 0);
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        establishController(controller);
        emit fixture.signaling.errorOccurred(QStringLiteral("temporary billing failure"),
                                             QStringLiteral("billing_error"));
        QVERIFY(controller.isActive());
        QCOMPARE(controller.state(), SessionController::State::Generating);
        QCOMPARE(controller.errorCode(), QStringLiteral("billing_error"));
        QVERIFY(!controller.m_reconnectTimer.isActive());
        emit fixture.signaling.generationTick(4.5);
        QCOMPARE(controller.generationSeconds(), 4.5);
        QVERIFY(controller.errorCode().isEmpty());
        controller.stopSession(QStringLiteral("test"));
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        establishController(controller);
        QSignalSpy creditsSpy(&controller, &SessionController::insufficientCredits);
        emit fixture.signaling.errorOccurred(QStringLiteral("platform budget exhausted"),
                                             QStringLiteral("platform_budget_exhausted"));
        QCOMPARE(controller.state(), SessionController::State::Error);
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.m_reconnectTimer.isActive());
        QCOMPARE(creditsSpy.count(), 0);
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        establishController(controller);
        emit fixture.signaling.errorOccurred(QStringLiteral("Scheduled maintenance"),
                                             QStringLiteral("maintenance"));
        QCOMPARE(controller.state(), SessionController::State::Maintenance);
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.m_reconnectTimer.isActive());
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy creditsSpy(&controller, &SessionController::insufficientCredits);
        QVERIFY(controller.startSession());
        ApiResult failure;
        failure.operationId = controller.m_startOperation;
        failure.path = QStringLiteral("/api/v1/streaming/session-start");
        failure.httpStatus = 402;
        failure.code = QStringLiteral("platform_budget_exhausted");
        failure.message = QStringLiteral("platform_budget_exhausted");
        emit fixture.api.requestFinished(failure.operationId, failure);
        QCOMPARE(controller.state(), SessionController::State::Error);
        QVERIFY(!controller.isActive());
        QCOMPARE(creditsSpy.count(), 0);
        QCOMPARE(fixture.fake->configs().size(), 0);
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        establishController(controller);
        QSignalSpy creditsSpy(&controller, &SessionController::insufficientCredits);

        // Decart 0.3.3 reports WEBRTC_SERVER_ERROR as the SDK code and moves
        // the backend's machine token into the message.
        emit fixture.signaling.errorOccurred(QStringLiteral("insufficient_credits"),
                                             QStringLiteral("WEBRTC_SERVER_ERROR"));
        QCOMPARE(controller.state(), SessionController::State::InsufficientCredits);
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.m_reconnectTimer.isActive());
        QCOMPARE(creditsSpy.count(), 1);
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        establishController(controller);
        QSignalSpy creditsSpy(&controller, &SessionController::insufficientCredits);
        emit fixture.signaling.errorOccurred(QStringLiteral("platform_budget_exhausted"),
                                             QStringLiteral("WEBRTC_SERVER_ERROR"));
        QCOMPARE(controller.state(), SessionController::State::Error);
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.m_reconnectTimer.isActive());
        QCOMPARE(creditsSpy.count(), 0);
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        establishController(controller);
        emit fixture.signaling.errorOccurred(QStringLiteral("billing_error"),
                                             QStringLiteral("WEBRTC_SERVER_ERROR"));
        QVERIFY(controller.isActive());
        QCOMPARE(controller.state(), SessionController::State::Generating);
        QVERIFY(!controller.m_reconnectTimer.isActive());
        emit fixture.signaling.generationTick(5.0);
        QCOMPARE(controller.generationSeconds(), 5.0);
        QVERIFY(controller.errorCode().isEmpty());
        controller.stopSession(QStringLiteral("test"));
    }
}

void SessionControllerIntegrationTest::firstFrameWatchdog()
{
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        establishController(controller, SessionController::State::Connected);
        controller.m_firstFrameTimer.start();
        emit fixture.media.remoteFrameReady(testFrame());
        QCOMPARE(controller.framesReceived(), quint64(1));
        QVERIFY(!controller.m_firstFrameTimer.isActive());
        QCOMPARE(controller.state(), SessionController::State::Generating);
        controller.onFirstFrameTimeout();
        QVERIFY(controller.isActive());
        controller.stopSession(QStringLiteral("test"));
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        establishController(controller, SessionController::State::Connected);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        controller.onFirstFrameTimeout();
        QCOMPARE(controller.state(), SessionController::State::Error);
        QCOMPARE(controller.errorCode(), QStringLiteral("no_output"));
        QVERIFY(!controller.isActive());
        QCOMPARE(stoppedSpy.count(), 1);
        QVERIFY(controller.m_realtimeCredential.isEmpty());
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);
        QVERIFY(controller.startSession());
        finishIntent(fixture, controller.m_startOperation, QStringLiteral("timeout-intent"),
                     QStringLiteral("credential-one"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);
        QVERIFY(controller.m_firstFrameTimer.isActive());

        controller.reconnect();
        controller.reconnect();
        QVERIFY(!controller.m_firstFrameTimer.isActive());
        QVERIFY(controller.m_startPending);
        const quint64 timedOutOperation = controller.m_startOperation;
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);
        controller.onConnectTimeout();
        QVERIFY(controller.isActive());
        QVERIFY(!controller.m_startPending);
        QCOMPARE(controller.m_startOperation, quint64(0));
        QCOMPARE(controller.errorCode(), QStringLiteral("connection_timeout"));
        QCOMPARE(controller.state(), SessionController::State::Reconnecting);
        QCOMPARE(controller.reconnectAttempt(), 2);
        QVERIFY(controller.m_reconnectTimer.isActive());
        QCOMPARE(controller.sessionId(), QStringLiteral("timeout-intent"));
        QCOMPARE(fixture.fake->configs().size(), 1);

        // A late same-intent credential belongs to the cancelled operation. It
        // must neither dial nor end the intent used by the replacement retry.
        finishIntent(fixture, timedOutOperation, QStringLiteral("timeout-intent"),
                     QStringLiteral("stale-credential"));
        QVERIFY(controller.isActive());
        QVERIFY(!controller.m_startPending);
        QVERIFY(controller.m_reconnectTimer.isActive());
        QVERIFY(!controller.m_endedIntentIds.contains(QStringLiteral("timeout-intent")));
        QCOMPARE(fixture.fake->configs().size(), 1);

        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
        QVERIFY(controller.m_startPending);
        const quint64 replacementOperation = controller.m_startOperation;
        QVERIFY(replacementOperation != timedOutOperation);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 3, 2000);
        const auto replacementRequest = fixture.rest.requestsFor(
            QStringLiteral("/api/v1/streaming/session-start")).at(2);
        QCOMPARE(requestBody(replacementRequest).value(QStringLiteral("session_id")).toString(),
                 QStringLiteral("timeout-intent"));
        finishIntent(fixture, replacementOperation, QStringLiteral("timeout-intent"),
                     QStringLiteral("credential-two"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
        QCOMPARE(startedSpy.count(), 1);
        QCOMPARE(controller.reconnectAttempt(), 0);
        QVERIFY(controller.errorCode().isEmpty());
        QCOMPARE(fixture.fake->configs().size(), 2);
        QCOMPARE(fixture.fake->configs().at(1).credential, QStringLiteral("credential-two"));
        QVERIFY(!controller.m_endedIntentIds.contains(QStringLiteral("timeout-intent")));
        QVERIFY(controller.m_firstFrameTimer.isActive());

        controller.onFirstFrameTimeout();
        QCOMPARE(controller.state(), SessionController::State::Error);
        QCOMPARE(controller.errorCode(), QStringLiteral("no_output"));
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.m_firstFrameTimer.isActive());
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(stoppedSpy.first().first().toString(), QStringLiteral("no_output"));
        QCOMPARE(errorSpy.count(), 1);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
        controller.onFirstFrameTimeout();
        controller.stopSession(QStringLiteral("duplicate-no-output"));
        QCoreApplication::processEvents();
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(errorSpy.count(), 1);
        QCOMPARE(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1);
    }
}

void SessionControllerIntegrationTest::idleAndTeardownRaces()
{
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        establishController(controller, SessionController::State::Connected);
        QSignalSpy idleSpy(&controller, &SessionController::idleTimedOut);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        controller.setBackgrounded(true);
        QVERIFY(controller.isIdleConfirmationOpen());
        QCOMPARE(controller.idleSecondsRemaining(), 30);
        QMetaObject::invokeMethod(&controller.m_idleTimer, "timeout", Qt::DirectConnection);
        QCOMPARE(controller.idleSecondsRemaining(), 29);
        controller.setApplicationActive(true);
        QVERIFY(!controller.isIdleConfirmationOpen());
        controller.setBackgrounded(true);
        for (int i = 0; i < 30; ++i)
            QMetaObject::invokeMethod(&controller.m_idleTimer, "timeout", Qt::DirectConnection);
        QCOMPARE(idleSpy.count(), 1);
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(stoppedSpy.first().first().toString(), QStringLiteral("idle"));
        QVERIFY(!controller.isActive());
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
        QCOMPARE(requestBody(fixture.rest.requestsFor(QStringLiteral("/api/v1/streaming/end")).first())
                     .value(QStringLiteral("reason")).toString(), QStringLiteral("idle"));
        controller.stopSession(QStringLiteral("idle-again"));
        QMetaObject::invokeMethod(&controller.m_idleTimer, "timeout", Qt::DirectConnection);
        controller.setBackgrounded(true);
        QCoreApplication::processEvents();
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(idleSpy.count(), 1);
        QVERIFY(!controller.isIdleConfirmationOpen());
        QVERIFY(!controller.m_idleTimer.isActive());
        QCOMPARE(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1);
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        connect(&controller, &SessionController::connectedChanged, &controller, [&controller]() {
            if (controller.isConnected())
                controller.stopSession(QStringLiteral("reentrant-stop"));
        });
        QVERIFY(controller.startSession());
        finishIntent(fixture, controller.m_startOperation, QStringLiteral("race-intent"),
                     QStringLiteral("race-key"));
        QTRY_COMPARE_WITH_TIMEOUT(stoppedSpy.count(), 1, 5000);
        QCOMPARE(readySpy.count(), 0);
        QVERIFY(!controller.isActive());
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
        bool reconnectRequested = false;
        connect(&controller, &SessionController::connectedChanged, &controller,
                [&controller, &reconnectRequested]() {
            if (!reconnectRequested && controller.isConnected()) {
                reconnectRequested = true;
                controller.reconnect();
            }
        });
        QVERIFY(controller.startSession());
        const quint64 initialOperation = controller.m_startOperation;
        // Complete the synthetic REST result only after the real request has
        // dispatched. Otherwise a fast reentrant reconnect can legitimately
        // supersede the unsent initial operation and this test observes one
        // network request rather than the intended initial-plus-rotation pair.
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);
        finishIntent(fixture, initialOperation, QStringLiteral("reentrant-reconnect-intent"),
                     QStringLiteral("credential-one"));
        QTRY_VERIFY_WITH_TIMEOUT(reconnectRequested, 5000);
        QCOMPARE(readySpy.count(), 0);
        QCOMPARE(startedSpy.count(), 0);
        QVERIFY(controller.isActive());
        QCOMPARE(controller.state(), SessionController::State::Reconnecting);
        QVERIFY(controller.m_reconnectTimer.isActive());
        QCOMPARE(fixture.fake->configs().size(), 1);

        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
        QVERIFY(controller.m_startPending);
        const quint64 rotationOperation = controller.m_startOperation;
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);
        const auto rotationRequest = fixture.rest.requestsFor(
            QStringLiteral("/api/v1/streaming/session-start")).at(1);
        QCOMPARE(requestBody(rotationRequest).value(QStringLiteral("session_id")).toString(),
                 QStringLiteral("reentrant-reconnect-intent"));
        finishIntent(fixture, rotationOperation, QStringLiteral("reentrant-reconnect-intent"),
                     QStringLiteral("credential-two"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QCOMPARE(startedSpy.count(), 1);
        QCOMPARE(fixture.fake->configs().size(), 2);
        QCOMPARE(fixture.fake->configs().at(1).credential, QStringLiteral("credential-two"));
    }
    {
        LoopbackRest rest;
        QVERIFY(rest.start());
        ApiClient api(QStringLiteral("secondary"));
        api.setBaseUrl(rest.baseUrl());
        api.setDeviceId(QStringLiteral("device-test"));
        api.setBearerToken(kJwt);
        auto signaling = std::make_unique<RealtimeSignaling>(
            QStringLiteral("secondary"), QStringLiteral("device-test"));
        MediaController media;
        SessionController controller(&api, signaling.get(), &media);
        establishController(controller, SessionController::State::Connected);
        controller.m_realtimeSessionId = QStringLiteral("runtime-intent-manual");
        controller.m_firstFrameTimer.start();
        controller.m_reconnectTimer.start(10000);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);
        QPointer<RealtimeSignaling> observedSignaling(signaling.get());

        signaling.reset();

        QVERIFY(observedSignaling.isNull());
        QVERIFY(controller.m_signaling.isNull());
        QCOMPARE(controller.state(), SessionController::State::Error);
        QCOMPARE(controller.errorCode(), QStringLiteral("service_unavailable"));
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.isConnected());
        QVERIFY(controller.sessionId().isEmpty());
        QVERIFY(controller.realtimeSessionId().isEmpty());
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        QVERIFY(!controller.m_firstFrameTimer.isActive());
        QVERIFY(!controller.m_reconnectTimer.isActive());
        QVERIFY(!controller.canReconnectNow());
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(stoppedSpy.first().first().toString(), QStringLiteral("service_unavailable"));
        QCOMPARE(errorSpy.count(), 1);
        QVERIFY(media.peer() == nullptr);
        QTRY_COMPARE_WITH_TIMEOUT(rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
        controller.stopSession(QStringLiteral("duplicate-after-destroy"));
        QCOMPARE(stoppedSpy.count(), 1);
        media.shutdown();
    }

    const auto runRecordingStopDestruction = [](bool suspend) {
        LoopbackRest rest;
        QVERIFY(rest.start());
        ApiClient api(QStringLiteral("secondary"));
        api.setBaseUrl(rest.baseUrl());
        api.setDeviceId(QStringLiteral("device-test"));
        RealtimeSignaling signaling(QStringLiteral("secondary"), QStringLiteral("device-test"));
        auto media = std::make_unique<MediaController>();
        auto fake = std::make_shared<FakeDecartDriver>();
        signaling.setDriverFactory([driver = fake]() { return driver; });
        SessionController controller(&api, &signaling, media.get());
        controller.setAccessToken(kJwt);
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);

        const QString intent = suspend ? QStringLiteral("suspend-recording-destroy-intent")
                                       : QStringLiteral("stop-recording-destroy-intent");
        QVERIFY(controller.startSession());
        const quint64 operation = controller.m_startOperation;
        QTRY_COMPARE_WITH_TIMEOUT(
            rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);
        ApiResult result = intentResult(sameOriginRealtimeUrl(rest.serverPort()), operation,
                                      intent, QStringLiteral("recording-credential"));
        emit api.requestFinished(operation, result);
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(
            rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);
        QVERIFY(media->isPeerRunning());

        bool recordingStarted = false;
        bool recordingStopObserved = false;
        QString recordingStopReason;
        QPointer<MediaController> observedMedia(media.get());
        QObject::connect(media.get(), &MediaController::recordingStartRequested,
                         media.get(), [rawMedia = media.get(), &recordingStarted](const QString &path) {
            recordingStarted = true;
            rawMedia->recordingDidStart(path);
        }, Qt::DirectConnection);
        QObject::connect(media.get(), &MediaController::recordingStopRequested,
                         &controller, [&media, &recordingStopObserved, &recordingStopReason](
                                          const QString &reason) {
            recordingStopObserved = true;
            recordingStopReason = reason;
            // Deliberately delete the non-owned service from inside its signal.
            // SessionController must re-check its QPointer before stopPeer().
            media.reset();
        }, Qt::DirectConnection);
        QVERIFY(media->startRecording(QStringLiteral("/unused/stage6-recording.mp4")));
        QVERIFY(recordingStarted);
        QVERIFY(media->isRecording());

        if (suspend)
            controller.setApplicationState(Qt::ApplicationSuspended);
        else
            controller.stopSession(QStringLiteral("recording-stop-teardown"));

        QVERIFY(recordingStopObserved);
        QCOMPARE(recordingStopReason, suspend ? QStringLiteral("application_suspended")
                                              : QStringLiteral("recording-stop-teardown"));
        QVERIFY(!media);
        QVERIFY(observedMedia.isNull());
        QVERIFY(controller.m_media.isNull());
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.isConnected());
        QVERIFY(controller.sessionId().isEmpty());
        QVERIFY(controller.realtimeSessionId().isEmpty());
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        QVERIFY(!controller.m_firstFrameTimer.isActive());
        QVERIFY(!controller.m_reconnectTimer.isActive());
        QVERIFY(!controller.m_connectTimer.isActive());
        QCOMPARE(stoppedSpy.count(), 1);
        if (suspend) {
            QCOMPARE(controller.state(), SessionController::State::Error);
            QCOMPARE(controller.errorCode(), QStringLiteral("service_unavailable"));
            QCOMPARE(stoppedSpy.first().first().toString(), QStringLiteral("service_unavailable"));
            QCOMPARE(errorSpy.count(), 1);
            QCOMPARE(errorSpy.first().at(1).toString(), QStringLiteral("service_unavailable"));
        } else {
            QCOMPARE(controller.state(), SessionController::State::Idle);
            QVERIFY(controller.errorCode().isEmpty());
            QCOMPARE(stoppedSpy.first().first().toString(),
                     QStringLiteral("recording-stop-teardown"));
            QCOMPARE(errorSpy.count(), 0);
        }
        QTRY_COMPARE_WITH_TIMEOUT(rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
        const auto endRequest = rest.requestsFor(QStringLiteral("/api/v1/streaming/end")).first();
        QCOMPARE(requestBody(endRequest).value(QStringLiteral("session_id")).toString(), intent);
        QCOMPARE(requestBody(endRequest).value(QStringLiteral("reason")).toString(),
                 suspend ? QStringLiteral("service_unavailable")
                         : QStringLiteral("recording-stop-teardown"));
        controller.stopSession(QStringLiteral("duplicate-after-recording-destroy"));
        QCOMPARE(stoppedSpy.count(), 1);

        if (suspend) {
            controller.setApplicationState(Qt::ApplicationActive);
            QCoreApplication::processEvents();
            QCOMPARE(rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1);
            QCOMPARE(stoppedSpy.count(), 1);
        }
    };
    runRecordingStopDestruction(false);
    runRecordingStopDestruction(true);
}

void SessionControllerIntegrationTest::promptReferenceValidationAndQmlApi()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    controller.setPrompt(QString(3501, QLatin1Char('x')));
    QCOMPARE(controller.errorCode(), QStringLiteral("prompt_too_long"));
    QVERIFY(!controller.submitPrompt());
    controller.setPrompt(QStringLiteral("valid"));
    QVERIFY(controller.errorCode().isEmpty());
    controller.setReferenceImage(QStringLiteral("data:image/png;base64,AQID"));
    QCOMPARE(controller.referenceImage(), QStringLiteral("AQID"));
    controller.setReferenceImage(QStringLiteral("not base64"));
    QCOMPARE(controller.referenceImage(), QStringLiteral("AQID"));
    QCOMPARE(controller.errorCode(), QStringLiteral("invalid_reference"));
    controller.clearReferenceImage();
    QVERIFY(controller.referenceImage().isEmpty());

    establishController(controller);
    const QString model = controller.model();
    const QString sessionTier = controller.tier();
    controller.setModel(QStringLiteral("locked-model"));
    controller.setTier(sessionTier == QLatin1String("hd") ? QStringLiteral("standard")
                                                         : QStringLiteral("hd"));
    QCOMPARE(controller.model(), model);
    QCOMPARE(controller.tier(), sessionTier);
    controller.stopSession(QStringLiteral("test"));

    const QMetaObject &meta = SessionController::staticMetaObject;
    for (const char *property : {"state", "stateName", "active", "connected", "sessionId",
                                 "model", "tier", "prompt", "referenceImage", "canStart"}) {
        QVERIFY2(meta.indexOfProperty(property) >= 0, property);
    }
    for (const char *method : {"startSession(QString,QString,QString)", "stopSession(QString)",
                               "reconnect()", "submitPrompt()", "clearReferenceImage()"}) {
        QVERIFY2(meta.indexOfMethod(method) >= 0, method);
    }
}

void SessionControllerIntegrationTest::hiddenAndSuspendedLifecycleDiffer()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QVERIFY(controller.startSession());
    finishIntent(fixture, controller.m_startOperation, QStringLiteral("lifecycle-intent"),
                 QStringLiteral("credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QVERIFY(controller.isConnected());
    QVERIFY(fixture.media.isPeerRunning());
    const int disconnectsBeforeHide = fixture.fake->disconnectCalls();

    controller.setApplicationState(Qt::ApplicationInactive);
    QVERIFY(controller.isApplicationActive());
    QVERIFY(!controller.isSuspended());
    QVERIFY(controller.isConnected());
    QVERIFY(!controller.isIdleConfirmationOpen());

    controller.setApplicationState(Qt::ApplicationHidden);
    QVERIFY(!controller.isApplicationActive());
    QVERIFY(!controller.isSuspended());
    QVERIFY(controller.isActive());
    QVERIFY(controller.isConnected());
    QVERIFY(controller.isIdleConfirmationOpen());
    QVERIFY(controller.m_idleTimer.isActive());
    QVERIFY(fixture.media.isPeerRunning());
    QCOMPARE(fixture.fake->configs().size(), 1);
    QCOMPARE(fixture.fake->disconnectCalls(), disconnectsBeforeHide);

    controller.setApplicationState(Qt::ApplicationSuspended);
    QVERIFY(!controller.isApplicationActive());
    QVERIFY(controller.isSuspended());
    QVERIFY(controller.isActive());
    QVERIFY(!controller.isConnected());
    QVERIFY(!controller.isIdleConfirmationOpen());
    QVERIFY(!controller.m_idleTimer.isActive());
    QVERIFY(!controller.m_firstFrameTimer.isActive());
    QVERIFY(!controller.m_reconnectTimer.isActive());
    QVERIFY(controller.m_reconnectOnResume);
    QVERIFY(!controller.m_startPending);
    QVERIFY(!fixture.media.isPeerRunning());
    QCOMPARE(controller.state(), SessionController::State::Reconnecting);
    QCOMPARE(controller.sessionId(), QStringLiteral("lifecycle-intent"));
    QTRY_VERIFY_WITH_TIMEOUT(fixture.fake->disconnectCalls() > disconnectsBeforeHide, 2000);
    QVERIFY(!controller.m_endedIntentIds.contains(QStringLiteral("lifecycle-intent")));
}

void SessionControllerIntegrationTest::startDefersUntilResumeWhenSuspended()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
    controller.setApplicationState(Qt::ApplicationSuspended);

    QVERIFY(controller.startSession());
    QVERIFY(controller.isActive());
    QVERIFY(controller.isSuspended());
    QCOMPARE(controller.state(), SessionController::State::Connecting);
    QVERIFY(controller.m_reconnectOnResume);
    QVERIFY(!controller.m_startPending);
    QCOMPARE(controller.m_startOperation, quint64(0));
    QVERIFY(!controller.isIdleConfirmationOpen());
    QCOMPARE(fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 0);
    QCOMPARE(fixture.fake->configs().size(), 0);

    QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
    QMetaObject::invokeMethod(&controller.m_connectTimer, "timeout", Qt::DirectConnection);
    QCoreApplication::processEvents();
    QCOMPARE(controller.m_startOperation, quint64(0));
    QCOMPARE(fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 0);
    QVERIFY(!controller.startSession());

    controller.setApplicationState(Qt::ApplicationActive);
    QVERIFY(!controller.isSuspended());
    QVERIFY(controller.m_startPending);
    QVERIFY(!controller.m_reconnectOnResume);
    const quint64 operation = controller.m_startOperation;
    QVERIFY(operation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);
    controller.setApplicationState(Qt::ApplicationActive);
    QCOMPARE(controller.m_startOperation, operation);

    finishIntent(fixture, operation, QStringLiteral("deferred-intent"),
                 QStringLiteral("deferred-credential"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(controller.sessionId(), QStringLiteral("deferred-intent"));
    const auto configs = fixture.fake->configs();
    QCOMPARE(configs.size(), 1);
    QCOMPARE(configs.first().intentId, QStringLiteral("deferred-intent"));
    QCOMPARE(configs.first().credential, QStringLiteral("deferred-credential"));
}

void SessionControllerIntegrationTest::resumeRotatesCredentialForSameIntent()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
    QVERIFY(controller.startSession());
    const quint64 initialOperation = controller.m_startOperation;
    finishIntent(fixture, initialOperation, QStringLiteral("resume-intent"),
                 QStringLiteral("credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(
        fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);
    const int disconnectsBeforeSuspend = fixture.fake->disconnectCalls();

    controller.setApplicationState(Qt::ApplicationSuspended);
    QVERIFY(controller.m_reconnectOnResume);
    QVERIFY(!controller.m_startPending);
    QCOMPARE(controller.m_startOperation, quint64(0));
    QTRY_VERIFY_WITH_TIMEOUT(fixture.fake->disconnectCalls() > disconnectsBeforeSuspend, 2000);

    controller.setApplicationState(Qt::ApplicationActive);
    QVERIFY(!controller.m_reconnectOnResume);
    QVERIFY(controller.m_startPending);
    const quint64 rotationOperation = controller.m_startOperation;
    QVERIFY(rotationOperation > 0);
    QVERIFY(rotationOperation != initialOperation);
    QCOMPARE(controller.state(), SessionController::State::Reconnecting);
    QCOMPARE(controller.sessionId(), QStringLiteral("resume-intent"));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);
    const auto rotationRequest = fixture.rest.requestsFor(
        QStringLiteral("/api/v1/streaming/session-start")).at(1);
    QCOMPARE(requestBody(rotationRequest).value(QStringLiteral("session_id")).toString(),
             QStringLiteral("resume-intent"));
    QCOMPARE(fixture.fake->configs().size(), 1);

    finishIntent(fixture, rotationOperation, QStringLiteral("resume-intent"),
                 QStringLiteral("credential-two"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(controller.sessionId(), QStringLiteral("resume-intent"));
    QCOMPARE(controller.reconnectAttempt(), 0);
    QVERIFY(controller.m_realtimeCredential.isEmpty());
    const auto configs = fixture.fake->configs();
    QCOMPARE(configs.size(), 2);
    QCOMPARE(configs.at(0).credential, QStringLiteral("credential-one"));
    QCOMPARE(configs.at(1).credential, QStringLiteral("credential-two"));
    QCOMPARE(configs.at(1).intentId, QStringLiteral("resume-intent"));
    QVERIFY(configs.at(1).credential != kJwt);
    QVERIFY(!controller.m_endedIntentIds.contains(QStringLiteral("resume-intent")));
}

void SessionControllerIntegrationTest::suspensionCancelsPendingRestRequests()
{
    {
        QList<ApiResult> completions;
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QVERIFY(controller.startSession());
        const quint64 cancelledOperation = controller.m_startOperation;
        QVERIFY(cancelledOperation > 0);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);

        connect(&fixture.api, &ApiClient::requestFinished, &fixture.api,
                [&completions](quint64, const ApiResult &result) { completions.append(result); });
        controller.setApplicationState(Qt::ApplicationSuspended);
        QCOMPARE(completions.size(), 1);
        QCOMPARE(completions.first().operationId, cancelledOperation);
        QVERIFY(completions.first().cancelled);
        QVERIFY(!completions.first().ok);
        QCOMPARE(completions.first().code, QStringLiteral("cancelled"));
        QVERIFY(controller.isActive());
        QVERIFY(!controller.m_startPending);
        QCOMPARE(controller.m_startOperation, quint64(0));
        QVERIFY(controller.m_reconnectOnResume);
        QVERIFY(!controller.m_connectTimer.isActive());
        QCOMPARE(fixture.fake->configs().size(), 0);

        controller.setApplicationState(Qt::ApplicationActive);
        const quint64 replacementOperation = controller.m_startOperation;
        QVERIFY(replacementOperation > 0);
        QVERIFY(replacementOperation != cancelledOperation);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);
        finishIntent(fixture, replacementOperation, QStringLiteral("after-cancel-intent"),
                     QStringLiteral("after-cancel-credential"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QCOMPARE(fixture.fake->configs().size(), 1);
        QCOMPARE(fixture.fake->configs().first().credential,
                 QStringLiteral("after-cancel-credential"));
    }
    {
        QList<ApiResult> completions;
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QVERIFY(controller.startSession());
        finishIntent(fixture, controller.m_startOperation, QStringLiteral("cancel-rotation-intent"),
                     QStringLiteral("credential-one"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);

        controller.reconnect();
        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
        const quint64 cancelledOperation = controller.m_startOperation;
        QVERIFY(cancelledOperation > 0);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);

        connect(&fixture.api, &ApiClient::requestFinished, &fixture.api,
                [&completions](quint64, const ApiResult &result) { completions.append(result); });
        controller.setApplicationState(Qt::ApplicationSuspended);
        QCOMPARE(completions.size(), 1);
        QCOMPARE(completions.first().operationId, cancelledOperation);
        QVERIFY(completions.first().cancelled);
        QVERIFY(!controller.m_startPending);
        QCOMPARE(controller.m_startOperation, quint64(0));
        QCOMPARE(controller.sessionId(), QStringLiteral("cancel-rotation-intent"));
        QVERIFY(controller.m_reconnectOnResume);
        QCOMPARE(controller.state(), SessionController::State::Reconnecting);

        controller.setApplicationState(Qt::ApplicationActive);
        const quint64 replacementOperation = controller.m_startOperation;
        QVERIFY(replacementOperation > 0);
        QVERIFY(replacementOperation != cancelledOperation);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 3, 2000);
        const auto replacementRequest = fixture.rest.requestsFor(
            QStringLiteral("/api/v1/streaming/session-start")).at(2);
        QCOMPARE(requestBody(replacementRequest).value(QStringLiteral("session_id")).toString(),
                 QStringLiteral("cancel-rotation-intent"));
        finishIntent(fixture, replacementOperation, QStringLiteral("cancel-rotation-intent"),
                     QStringLiteral("credential-two"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
        const auto configs = fixture.fake->configs();
        QCOMPARE(configs.size(), 2);
        QCOMPARE(configs.at(1).credential, QStringLiteral("credential-two"));
        QVERIFY(!controller.m_endedIntentIds.contains(QStringLiteral("cancel-rotation-intent")));
    }
}

void SessionControllerIntegrationTest::lateRestResponsesAreContained()
{
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QVERIFY(controller.startSession());
        const quint64 cancelledOperation = controller.m_startOperation;
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);
        controller.setApplicationState(Qt::ApplicationSuspended);
        controller.setApplicationState(Qt::ApplicationActive);
        const quint64 currentOperation = controller.m_startOperation;
        QVERIFY(currentOperation > 0);
        QVERIFY(currentOperation != cancelledOperation);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);

        finishIntent(fixture, cancelledOperation, QStringLiteral("late-initial-intent"),
                     QStringLiteral("stale-credential"));
        QVERIFY(controller.isActive());
        QVERIFY(controller.m_startPending);
        QCOMPARE(controller.m_startOperation, currentOperation);
        QVERIFY(controller.sessionId().isEmpty());
        QCOMPARE(readySpy.count(), 0);
        QCOMPARE(fixture.fake->configs().size(), 0);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
        const auto lateEnd = fixture.rest.requestsFor(QStringLiteral("/api/v1/streaming/end")).first();
        QCOMPARE(requestBody(lateEnd).value(QStringLiteral("session_id")).toString(),
                 QStringLiteral("late-initial-intent"));
        QCOMPARE(requestBody(lateEnd).value(QStringLiteral("reason")).toString(),
                 QStringLiteral("superseded"));

        finishIntent(fixture, currentOperation, QStringLiteral("current-intent"),
                     QStringLiteral("current-credential"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QCOMPARE(controller.sessionId(), QStringLiteral("current-intent"));
        const auto configs = fixture.fake->configs();
        QCOMPARE(configs.size(), 1);
        QCOMPARE(configs.first().intentId, QStringLiteral("current-intent"));
        QCOMPARE(configs.first().credential, QStringLiteral("current-credential"));
    }
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QVERIFY(controller.startSession());
        finishIntent(fixture, controller.m_startOperation, QStringLiteral("late-rotation-intent"),
                     QStringLiteral("credential-one"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);

        controller.reconnect();
        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
        const quint64 cancelledOperation = controller.m_startOperation;
        QVERIFY(cancelledOperation > 0);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);
        controller.setApplicationState(Qt::ApplicationSuspended);
        controller.setApplicationState(Qt::ApplicationActive);
        const quint64 currentOperation = controller.m_startOperation;
        QVERIFY(currentOperation > 0);
        QVERIFY(currentOperation != cancelledOperation);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 3, 2000);

        finishIntent(fixture, cancelledOperation, QStringLiteral("late-rotation-intent"),
                     QStringLiteral("stale-rotation-credential"));
        QVERIFY(controller.isActive());
        QVERIFY(controller.m_startPending);
        QCOMPARE(controller.m_startOperation, currentOperation);
        QCOMPARE(controller.sessionId(), QStringLiteral("late-rotation-intent"));
        QCOMPARE(readySpy.count(), 1);
        QCOMPARE(fixture.fake->configs().size(), 1);
        QVERIFY(!controller.m_endedIntentIds.contains(QStringLiteral("late-rotation-intent")));

        ApiResult lateFailure;
        lateFailure.operationId = cancelledOperation;
        lateFailure.path = QStringLiteral("/api/v1/streaming/session-start");
        lateFailure.httpStatus = 410;
        lateFailure.code = QStringLiteral("session_revoked");
        lateFailure.message = QStringLiteral("late terminal failure");
        emit fixture.api.requestFinished(cancelledOperation, lateFailure);
        QVERIFY(controller.isActive());
        QVERIFY(controller.m_startPending);
        QCOMPARE(controller.m_startOperation, currentOperation);
        QCOMPARE(controller.state(), SessionController::State::Reconnecting);
        QVERIFY(controller.errorCode().isEmpty());

        finishIntent(fixture, currentOperation, QStringLiteral("late-rotation-intent"),
                     QStringLiteral("credential-two"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
        QCOMPARE(fixture.fake->configs().size(), 2);
        QCOMPARE(fixture.fake->configs().at(1).credential, QStringLiteral("credential-two"));

        finishIntent(fixture, cancelledOperation, QStringLiteral("late-rotation-intent"),
                     QStringLiteral("stale-rotation-credential"));
        QCOMPARE(readySpy.count(), 2);
        QCOMPARE(fixture.fake->configs().size(), 2);
        QVERIFY(controller.isConnected());
        QVERIFY(!controller.m_endedIntentIds.contains(QStringLiteral("late-rotation-intent")));
    }
}

void SessionControllerIntegrationTest::terminalRotationErrorsDoNotRetry()
{
    struct TerminalCase {
        QString code;
        int httpStatus;
    };
    const QList<TerminalCase> cases = {
        {QStringLiteral("session_revoked"), 410},
        {QStringLiteral("session_ended"), 410},
        {QStringLiteral("intent_ended"), 410},
        {QStringLiteral("intent_expired"), 410},
        {QStringLiteral("intent_not_found"), 404},
        {QStringLiteral("session_expired"), 410},
        {QStringLiteral("session_not_found"), 404},
        {QStringLiteral("invalid_token"), 401},
        {QStringLiteral("authentication_expired"), 401},
        {QStringLiteral("authentication_required"), 401},
        {QStringLiteral("unauthorized"), 401},
        {QStringLiteral("forbidden"), 403},
        {QStringLiteral("invalid_configuration"), 400},
        {QStringLiteral("invalid_argument"), 400},
        {QStringLiteral("bad_request"), 400},
        {QStringLiteral("not_found"), 404},
        {QStringLiteral("invalid_url"), 400},
        {QStringLiteral("invalid_base_url"), 400},
        {QStringLiteral("insecure_url"), 400},
        {QStringLiteral("invalid_api_key"), 401},
        {QStringLiteral("invalid_input"), 400},
        {QStringLiteral("model_not_found"), 404},
        {QStringLiteral("reconnect_exhausted"), 410},
        {QStringLiteral("platform_budget"), 402},
        {QStringLiteral("platform_budget_exhausted"), 402},
        {QStringLiteral("upstream_backpressure"), 503},
        {QStringLiteral("outbound_backpressure"), 503},
        {QStringLiteral("moderation_violation"), 400},
        {QStringLiteral("video_input_timeout"), 408},
        {QStringLiteral("rate_limited"), 429},
        {QStringLiteral("too_many_requests"), 429}
    };

    for (qsizetype caseIndex = 0; caseIndex < cases.size(); ++caseIndex) {
        const auto &testCase = cases.at(caseIndex);
        const bool tokenInMessage = (caseIndex % 2) != 0;
        const QString failureCode = tokenInMessage
            ? QStringLiteral("WEBRTC_SERVER_ERROR") : testCase.code;
        const QString failureMessage = tokenInMessage
            ? testCase.code : QStringLiteral("terminal rotation failure");
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);
        bool restartAttempted = false;
        bool restartAccepted = false;
        const QMetaObject::Connection terminalObserver = connect(
            &controller, &SessionController::errorOccurred, &controller,
            [&controller, &restartAttempted, &restartAccepted](const QString &, const QString &) {
                restartAttempted = true;
                restartAccepted = controller.startSession();
                controller.reconnect();
                controller.clearError();
            });
        QVERIFY(controller.startSession());
        finishIntent(fixture, controller.m_startOperation, QStringLiteral("terminal-rotation-intent"),
                     QStringLiteral("credential-one"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);

        controller.reconnect();
        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
        const quint64 rotationOperation = controller.m_startOperation;
        QVERIFY(rotationOperation > 0);
        QTRY_COMPARE_WITH_TIMEOUT(
            fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);

        ApiResult failure;
        failure.operationId = rotationOperation;
        failure.path = QStringLiteral("/api/v1/streaming/session-start");
        failure.httpStatus = testCase.httpStatus;
        failure.code = failureCode;
        failure.message = failureMessage;
        emit fixture.api.requestFinished(rotationOperation, failure);

        QCOMPARE(controller.state(), SessionController::State::Error);
        QCOMPARE(controller.errorCode(), failureCode);
        QCOMPARE(controller.lastError(), failureMessage);
        QVERIFY(restartAttempted);
        QVERIFY(!restartAccepted);
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.m_startPending);
        QCOMPARE(controller.m_startOperation, quint64(0));
        QVERIFY(!controller.m_reconnectTimer.isActive());
        QVERIFY(!controller.m_firstFrameTimer.isActive());
        QVERIFY(controller.sessionId().isEmpty());
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(stoppedSpy.first().first().toString(), QStringLiteral("intent_failed"));
        QCOMPARE(errorSpy.count(), 1);
        QCOMPARE(errorSpy.first().at(1).toString(), failureCode);
        QCOMPARE(fixture.fake->configs().size(), 1);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);

        controller.reconnect();
        QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
        QVERIFY(!controller.m_startPending);
        QCOMPARE(controller.m_startOperation, quint64(0));
        QCOMPARE(fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2);
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(errorSpy.count(), 1);
        disconnect(terminalObserver);

        // Late duplicates cannot revive the intent, emit another terminal
        // notification, or issue a second end request.
        emit fixture.api.requestFinished(rotationOperation, failure);
        emit fixture.signaling.errorOccurred(failureMessage, failureCode);
        QCoreApplication::processEvents();
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(errorSpy.count(), 1);
        QCOMPARE(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1);
    }
}

void SessionControllerIntegrationTest::idleTimeoutReentrancy()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    establishController(controller, SessionController::State::Connected);
    QSignalSpy idleSpy(&controller, &SessionController::idleTimedOut);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    controller.setBackgrounded(true);
    QVERIFY(controller.isIdleConfirmationOpen());
    controller.setIdleConfirmation(true, 1);

    bool restarted = false;
    connect(&controller, &SessionController::idleTimedOut, &controller, [&controller, &restarted]() {
        controller.setApplicationState(Qt::ApplicationActive);
        controller.stopSession(QStringLiteral("idle-reentrant"));
        restarted = controller.startSession();
    });
    QMetaObject::invokeMethod(&controller.m_idleTimer, "timeout", Qt::DirectConnection);

    QCOMPARE(idleSpy.count(), 1);
    QVERIFY(restarted);
    QCOMPARE(stoppedSpy.count(), 1);
    QCOMPARE(stoppedSpy.first().first().toString(), QStringLiteral("idle-reentrant"));
    QVERIFY(controller.isActive());
    QVERIFY(controller.m_startPending);
    QCOMPARE(controller.state(), SessionController::State::Connecting);
    QVERIFY(controller.sessionId().isEmpty());
    QVERIFY(!controller.isIdleConfirmationOpen());
    QVERIFY(!controller.m_idleTimer.isActive());
    QVERIFY(controller.m_endedIntentIds.contains(QStringLiteral("intent-manual")));

    const quint64 replacementOperation = controller.m_startOperation;
    QVERIFY(replacementOperation > 0);
    finishIntent(fixture, replacementOperation, QStringLiteral("idle-replacement-intent"),
                 QStringLiteral("idle-replacement-credential"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QCOMPARE(stoppedSpy.count(), 1);
    QCOMPARE(controller.sessionId(), QStringLiteral("idle-replacement-intent"));
    QCOMPARE(fixture.fake->configs().size(), 1);
    QCOMPARE(fixture.fake->configs().first().credential,
             QStringLiteral("idle-replacement-credential"));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
}

void SessionControllerIntegrationTest::duplicateEndRequestsAreSuppressed()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
    QVERIFY(controller.startSession());
    const quint64 initialOperation = controller.m_startOperation;
    finishIntent(fixture, initialOperation, QStringLiteral("duplicate-end-intent"),
                 QStringLiteral("credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QTRY_COMPARE_WITH_TIMEOUT(
        fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);

    controller.stopSession(QStringLiteral("first-stop"));
    controller.stopSession(QStringLiteral("duplicate-stop"));
    QCOMPARE(stoppedSpy.count(), 1);
    QVERIFY(controller.m_endedIntentIds.contains(QStringLiteral("duplicate-end-intent")));

    finishIntent(fixture, initialOperation, QStringLiteral("duplicate-end-intent"),
                 QStringLiteral("late-credential"));
    finishIntent(fixture, initialOperation, QStringLiteral("duplicate-end-intent"),
                 QStringLiteral("later-credential"));
    QCOMPARE(stoppedSpy.count(), 1);

    // Operation ids make suppressed end requests observable without waiting for
    // absent network traffic: initial start + one end + replacement start.
    QVERIFY(controller.startSession());
    const quint64 replacementOperation = controller.m_startOperation;
    QCOMPARE(replacementOperation, initialOperation + quint64(2));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 1, 2000);
    QTRY_COMPARE_WITH_TIMEOUT(
        fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 2, 2000);
    finishIntent(fixture, replacementOperation, QStringLiteral("replacement-end-intent"),
                 QStringLiteral("credential-two"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QCOMPARE(stoppedSpy.count(), 1);

    controller.stopSession(QStringLiteral("second-stop"));
    controller.stopSession(QStringLiteral("second-duplicate-stop"));
    QCOMPARE(stoppedSpy.count(), 2);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(QStringLiteral("/api/v1/streaming/end")), 2, 2000);
    const auto endRequests = fixture.rest.requestsFor(QStringLiteral("/api/v1/streaming/end"));
    QCOMPARE(endRequests.size(), 2);
    QSet<QString> endedIntents;
    QSet<QString> endReasons;
    for (const auto &request : endRequests) {
        endedIntents.insert(requestBody(request).value(QStringLiteral("session_id")).toString());
        endReasons.insert(requestBody(request).value(QStringLiteral("reason")).toString());
    }
    QCOMPARE(endedIntents.size(), 2);
    QVERIFY(endedIntents.contains(QStringLiteral("duplicate-end-intent")));
    QVERIFY(endedIntents.contains(QStringLiteral("replacement-end-intent")));
    QVERIFY(endReasons.contains(QStringLiteral("first-stop")));
    QVERIFY(endReasons.contains(QStringLiteral("second-stop")));
}

void SessionControllerIntegrationTest::startSessionReentrancyIsSerialized()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    controller.setBootstrap(bootstrapAllowing(
        {QStringLiteral("lucy-2.6"), QStringLiteral("lucy-vton-3.6")},
        QStringLiteral("lucy-2.6")));
    QSignalSpy activeSpy(&controller, &SessionController::activeChanged);
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);

    bool nestedStartAttempted = false;
    bool nestedStartAccepted = false;
    connect(&controller, &SessionController::modelChanged, &controller,
            [&controller, &nestedStartAttempted, &nestedStartAccepted]() {
        if (nestedStartAttempted)
            return;
        nestedStartAttempted = true;
        nestedStartAccepted = controller.startSession();
    });

    QVERIFY(controller.startSession(QStringLiteral("lucy-vton-3.6"), {},
                                    QStringLiteral("standard")));
    QVERIFY(nestedStartAttempted);
    QVERIFY(!nestedStartAccepted);
    QCOMPARE(activeSpy.count(), 1);
    QVERIFY(controller.m_startPending);
    const quint64 operation = controller.m_startOperation;
    QVERIFY(operation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(
        fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);

    ApiResult result = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()), operation, QStringLiteral("nested-start-intent"),
                                    QStringLiteral("nested-start-credential"));
    result.data.insert(QStringLiteral("model"), QStringLiteral("lucy-vton-3.6"));
    emit fixture.api.requestFinished(operation, result);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(activeSpy.count(), 1);
    QCOMPARE(controller.sessionId(), QStringLiteral("nested-start-intent"));
    QCOMPARE(fixture.fake->configs().size(), 1);
    QCOMPARE(fixture.fake->configs().first().credential,
             QStringLiteral("nested-start-credential"));
}

void SessionControllerIntegrationTest::rotationCompletionReconnectIsSerialized()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    const QString intent = QStringLiteral("completion-reconnect-intent");
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
    QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);
    QVERIFY(controller.startSession());
    const quint64 initialOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);
    finishIntent(fixture, initialOperation, intent, QStringLiteral("credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

    controller.reconnect();
    controller.reconnect();
    QVERIFY(controller.m_startPending);
    const quint64 supersededOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 2, 2000);

    bool reconnectRequested = false;
    connect(&controller, &SessionController::reconnectAvailabilityChanged, &controller,
            [&controller, &reconnectRequested]() {
        if (!reconnectRequested && controller.canReconnectNow()) {
            reconnectRequested = true;
            controller.reconnect();
        }
    });
    finishIntent(fixture, supersededOperation, intent, QStringLiteral("credential-two"));

    QVERIFY(reconnectRequested);
    QVERIFY(controller.isActive());
    QVERIFY(!controller.m_startPending);
    QVERIFY(!controller.m_dialActive);
    QCOMPARE(controller.sessionId(), intent);
    QCOMPARE(controller.reconnectAttempt(), 2);
    QVERIFY(controller.m_reconnectTimer.isActive());
    QCOMPARE(readySpy.count(), 1);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(fixture.fake->configs().size(), 1);
    QCOMPARE(errorSpy.count(), 0);

    QMetaObject::invokeMethod(&controller.m_reconnectTimer, "timeout", Qt::DirectConnection);
    QVERIFY(controller.m_startPending);
    const quint64 replacementOperation = controller.m_startOperation;
    QVERIFY(replacementOperation > 0);
    QVERIFY(replacementOperation != supersededOperation);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 3, 2000);
    finishIntent(fixture, replacementOperation, intent, QStringLiteral("credential-three"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(fixture.fake->configs().size(), 2);
    QCOMPARE(fixture.fake->configs().last().credential, QStringLiteral("credential-three"));
    QCOMPARE(fixture.fake->configs().last().intentId, intent);
    QCOMPARE(errorSpy.count(), 0);
}

void SessionControllerIntegrationTest::initialCompletionSuspendResumeIsSerialized()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    const QString intent = QStringLiteral("initial-suspend-resume-intent");
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
    QVERIFY(controller.startSession());
    const quint64 initialOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);

    bool lifecycleChanged = false;
    quint64 replacementOperation = 0;
    connect(&controller, &SessionController::reconnectAvailabilityChanged, &controller,
            [&controller, &lifecycleChanged, &replacementOperation]() {
        if (lifecycleChanged || !controller.canReconnectNow())
            return;
        lifecycleChanged = true;
        controller.setApplicationState(Qt::ApplicationSuspended);
        controller.setApplicationState(Qt::ApplicationActive);
        replacementOperation = controller.m_startOperation;
    });
    finishIntent(fixture, initialOperation, intent, QStringLiteral("superseded-credential"));

    QVERIFY(lifecycleChanged);
    QVERIFY(controller.isActive());
    QVERIFY(!controller.isSuspended());
    QVERIFY(controller.m_startPending);
    QVERIFY(replacementOperation > 0);
    QVERIFY(replacementOperation != initialOperation);
    QCOMPARE(controller.m_startOperation, replacementOperation);
    QCOMPARE(controller.sessionId(), intent);
    QCOMPARE(controller.state(), SessionController::State::Reconnecting);
    QVERIFY(!controller.m_dialActive);
    QVERIFY(controller.m_realtimeCredential.isEmpty());
    QVERIFY(!controller.m_reconnectOnResume);
    QCOMPARE(readySpy.count(), 0);
    QCOMPARE(startedSpy.count(), 0);
    QCOMPARE(stoppedSpy.count(), 0);
    QCOMPARE(fixture.fake->configs().size(), 0);
    QVERIFY(!controller.m_endedIntentIds.contains(intent));
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 2, 2000);
    const auto replacementRequest = fixture.rest.requestsFor(startPath).at(1);
    QCOMPARE(requestBody(replacementRequest).value(QStringLiteral("session_id")).toString(), intent);

    finishIntent(fixture, replacementOperation, intent, QStringLiteral("replacement-credential"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(stoppedSpy.count(), 0);
    QCOMPARE(controller.sessionId(), intent);
    QCOMPARE(fixture.fake->configs().size(), 1);
    QCOMPARE(fixture.fake->configs().first().credential, QStringLiteral("replacement-credential"));
    QVERIFY(!controller.m_endedIntentIds.contains(intent));
}

void SessionControllerIntegrationTest::rotationCompletionRestartIsSerialized()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    const QString oldIntent = QStringLiteral("completion-restart-old-intent");
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy startedSpy(&controller, &SessionController::sessionStarted);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
    QVERIFY(controller.startSession());
    const quint64 initialOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);
    finishIntent(fixture, initialOperation, oldIntent, QStringLiteral("credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

    controller.reconnect();
    controller.reconnect();
    const quint64 supersededOperation = controller.m_startOperation;
    QVERIFY(supersededOperation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 2, 2000);

    bool restartAttempted = false;
    bool restartAccepted = false;
    quint64 replacementOperation = 0;
    connect(&controller, &SessionController::reconnectAvailabilityChanged, &controller,
            [&controller, &restartAttempted, &restartAccepted, &replacementOperation]() {
        if (restartAttempted || !controller.canReconnectNow())
            return;
        restartAttempted = true;
        controller.stopSession(QStringLiteral("completion-restart-stop"));
        restartAccepted = controller.startSession();
        replacementOperation = controller.m_startOperation;
    });
    finishIntent(fixture, supersededOperation, oldIntent, QStringLiteral("stale-credential"));

    QVERIFY(restartAttempted);
    QVERIFY(restartAccepted);
    QVERIFY(replacementOperation > 0);
    QVERIFY(replacementOperation != supersededOperation);
    QVERIFY(controller.isActive());
    QVERIFY(controller.m_startPending);
    QCOMPARE(controller.m_startOperation, replacementOperation);
    QVERIFY(controller.sessionId().isEmpty());
    QVERIFY(!controller.m_dialActive);
    QCOMPARE(controller.state(), SessionController::State::Connecting);
    QCOMPARE(readySpy.count(), 1);
    QCOMPARE(startedSpy.count(), 1);
    QCOMPARE(stoppedSpy.count(), 1);
    QCOMPARE(stoppedSpy.first().first().toString(), QStringLiteral("completion-restart-stop"));
    QCOMPARE(fixture.fake->configs().size(), 1);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 3, 2000);

    finishIntent(fixture, replacementOperation, QStringLiteral("completion-restart-new-intent"),
                 QStringLiteral("replacement-credential"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QCOMPARE(startedSpy.count(), 2);
    QCOMPARE(stoppedSpy.count(), 1);
    QCOMPARE(controller.sessionId(), QStringLiteral("completion-restart-new-intent"));
    QCOMPARE(fixture.fake->configs().size(), 2);
    QCOMPARE(fixture.fake->configs().last().credential, QStringLiteral("replacement-credential"));
}

void SessionControllerIntegrationTest::rotationStartStopRestartPreservesNewSession()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
    QVERIFY(controller.startSession());
    const quint64 initialOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);
    finishIntent(fixture, initialOperation, QStringLiteral("rotation-start-old-intent"),
                 QStringLiteral("credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

    bool restartAttempted = false;
    bool restartAccepted = false;
    quint64 replacementOperation = 0;
    connect(&controller, &SessionController::reconnectAvailabilityChanged, &controller,
            [&controller, &restartAttempted, &restartAccepted, &replacementOperation]() {
        if (restartAttempted || controller.canReconnectNow())
            return;
        restartAttempted = true;
        controller.stopSession(QStringLiteral("rotation-start-stop"));
        restartAccepted = controller.startSession();
        replacementOperation = controller.m_startOperation;
    });

    controller.reconnect();
    controller.reconnect();

    QVERIFY(restartAttempted);
    QVERIFY(restartAccepted);
    QVERIFY(replacementOperation > 0);
    QVERIFY(controller.isActive());
    QVERIFY(controller.m_startPending);
    QCOMPARE(controller.m_startOperation, replacementOperation);
    QCOMPARE(controller.state(), SessionController::State::Connecting);
    QCOMPARE(stoppedSpy.count(), 1);
    QCOMPARE(stoppedSpy.first().first().toString(), QStringLiteral("rotation-start-stop"));
    QCOMPARE(readySpy.count(), 1);
    QCOMPARE(fixture.fake->configs().size(), 1);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 2, 2000);

    finishIntent(fixture, replacementOperation, QStringLiteral("rotation-start-new-intent"),
                 QStringLiteral("rotation-start-new-credential"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QCOMPARE(controller.sessionId(), QStringLiteral("rotation-start-new-intent"));
    QCOMPARE(stoppedSpy.count(), 1);
    QCOMPARE(fixture.fake->configs().size(), 2);
    QCOMPARE(fixture.fake->configs().last().credential,
             QStringLiteral("rotation-start-new-credential"));
}

void SessionControllerIntegrationTest::rotationTimeoutReplacementIsNotCancelled()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    const QString intent = QStringLiteral("timeout-replacement-intent");
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);
    QVERIFY(controller.startSession());
    const quint64 initialOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);
    finishIntent(fixture, initialOperation, intent, QStringLiteral("credential-one"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

    controller.reconnect();
    controller.reconnect();
    const quint64 timedOutOperation = controller.m_startOperation;
    QVERIFY(timedOutOperation > 0);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 2, 2000);

    bool replacementRequested = false;
    connect(&controller, &SessionController::reconnectAvailabilityChanged, &controller,
            [&controller, &replacementRequested]() {
        if (replacementRequested || !controller.canReconnectNow())
            return;
        replacementRequested = true;
        controller.reconnect();
        controller.reconnect();
    });
    controller.onConnectTimeout();

    QVERIFY(replacementRequested);
    QVERIFY(controller.isActive());
    QVERIFY(controller.m_startPending);
    const quint64 replacementOperation = controller.m_startOperation;
    QVERIFY(replacementOperation > 0);
    QVERIFY(replacementOperation != timedOutOperation);
    QCOMPARE(controller.sessionId(), intent);
    QCOMPARE(controller.state(), SessionController::State::Reconnecting);
    QCOMPARE(controller.errorCode(), QString());
    QVERIFY(!controller.m_reconnectTimer.isActive());
    QCOMPARE(readySpy.count(), 1);
    QCOMPARE(errorSpy.count(), 0);
    QCOMPARE(fixture.fake->configs().size(), 1);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 3, 2000);

    finishIntent(fixture, replacementOperation, intent, QStringLiteral("credential-two"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QCOMPARE(controller.sessionId(), intent);
    QCOMPARE(fixture.fake->configs().size(), 2);
    QCOMPARE(fixture.fake->configs().last().credential, QStringLiteral("credential-two"));
    QCOMPARE(errorSpy.count(), 0);
}

void SessionControllerIntegrationTest::hiddenIdleRestartKeepsConfirmation()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    establishController(controller, SessionController::State::Connected);
    QSignalSpy idleSpy(&controller, &SessionController::idleTimedOut);
    QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    controller.setApplicationState(Qt::ApplicationHidden);
    controller.setIdleConfirmation(true, 1);

    bool restarted = false;
    connect(&controller, &SessionController::idleTimedOut, &controller,
            [&controller, &restarted]() {
        controller.stopSession(QStringLiteral("hidden-idle-restart-stop"));
        restarted = controller.startSession();
    });
    QMetaObject::invokeMethod(&controller.m_idleTimer, "timeout", Qt::DirectConnection);

    QCOMPARE(idleSpy.count(), 1);
    QVERIFY(restarted);
    QVERIFY(controller.isActive());
    QVERIFY(!controller.isApplicationActive());
    QVERIFY(!controller.isSuspended());
    QVERIFY(controller.m_startPending);
    QCOMPARE(controller.state(), SessionController::State::Connecting);
    QVERIFY(controller.isIdleConfirmationOpen());
    QCOMPARE(controller.idleSecondsRemaining(), 30);
    QVERIFY(controller.m_idleTimer.isActive());
    QCOMPARE(stoppedSpy.count(), 1);
    const quint64 replacementOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(
        fixture.rest.count(QStringLiteral("/api/v1/streaming/session-start")), 1, 2000);

    finishIntent(fixture, replacementOperation, QStringLiteral("hidden-idle-new-intent"),
                 QStringLiteral("hidden-idle-new-credential"));
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QVERIFY(controller.isIdleConfirmationOpen());
    QCOMPARE(controller.idleSecondsRemaining(), 30);
    QVERIFY(controller.m_idleTimer.isActive());
    QCOMPARE(stoppedSpy.count(), 1);
}

void SessionControllerIntegrationTest::rotationCannotChangeSelection()
{
    struct SelectionCase {
        QString responseModel;
        QString responseTier;
    };
    // The backend reports no tier, so a response tier cannot substitute the
    // locally selected one; only a substituted model is a selection change.
    const QList<SelectionCase> cases = {
        {QStringLiteral("lucy-vton-3.6"), QStringLiteral("standard")}
    };
    for (const auto &testCase : cases) {
        Fixture fixture;
        auto &controller = fixture.controller;
        controller.setBootstrap(bootstrapAllowing(
            {QStringLiteral("lucy-2.6"), QStringLiteral("lucy-vton-3.6")},
            QStringLiteral("lucy-2.6")));
        const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
        const QString endPath = QStringLiteral("/api/v1/streaming/end");
        const QString intent = QStringLiteral("rotation-selection-intent");
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QSignalSpy stoppedSpy(&controller, &SessionController::sessionStopped);
        QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);
        QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {},
                                        QStringLiteral("standard")));
        const quint64 initialOperation = controller.m_startOperation;
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);
        finishIntent(fixture, initialOperation, intent, QStringLiteral("credential-one"));
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

        controller.reconnect();
        controller.reconnect();
        const quint64 rotationOperation = controller.m_startOperation;
        QVERIFY(rotationOperation > 0);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 2, 2000);
        ApiResult response = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                          rotationOperation, intent,
                                          QStringLiteral("substituted-credential"));
        response.data.insert(QStringLiteral("model"), testCase.responseModel);
        response.data.insert(QStringLiteral("tier"), testCase.responseTier);
        emit fixture.api.requestFinished(rotationOperation, response);

        QCOMPARE(controller.state(), SessionController::State::Error);
        QCOMPARE(controller.errorCode(), QStringLiteral("invalid_response"));
        QVERIFY(!controller.isActive());
        QVERIFY(!controller.m_startPending);
        QCOMPARE(controller.m_startOperation, quint64(0));
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        QVERIFY(controller.sessionId().isEmpty());
        QCOMPARE(controller.model(), QStringLiteral("lucy-2.6"));
        QCOMPARE(controller.tier(), QStringLiteral("standard"));
        QCOMPARE(readySpy.count(), 1);
        QCOMPARE(stoppedSpy.count(), 1);
        QCOMPARE(stoppedSpy.first().first().toString(), QStringLiteral("invalid_intent"));
        QCOMPARE(errorSpy.count(), 1);
        QCOMPARE(fixture.fake->configs().size(), 1);
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(endPath), 1, 2000);
        QCOMPARE(requestBody(fixture.rest.requestsFor(endPath).first())
                     .value(QStringLiteral("session_id")).toString(), intent);
        QCoreApplication::processEvents();
        QCOMPARE(fixture.rest.count(startPath), 2);
        QCOMPARE(fixture.fake->configs().size(), 1);
    }
}


void SessionControllerIntegrationTest::untrustedRealtimeUrlRejected()
{
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    const QString endPath = QStringLiteral("/api/v1/streaming/end");
    const QStringList untrustedUrls = {
        QStringLiteral("wss://backend.test/api/v1/realtime"),
        QStringLiteral("wss://backend.test:443/api/v1/realtime"),
        QStringLiteral("ws://backend.test/api/v1/realtime"),
        QStringLiteral("wss://127.0.0.1:9/api/v1/realtime"),
        QStringLiteral("ws://localhost:9/api/v1/realtime"),
        QStringLiteral("https://127.0.0.1:9/api/v1/realtime"),
        QStringLiteral("ws://[::1]:9/api/v1/realtime"),
        QStringLiteral("wss://localhost/api/v1/realtime")
    };
    for (const QString &untrustedUrl : untrustedUrls) {
        Fixture fixture;
        auto &controller = fixture.controller;
        QSignalSpy errorSpy(&controller, &SessionController::errorOccurred);
        QVERIFY2(controller.startSession(), qPrintable(untrustedUrl));
        const quint64 operation = controller.m_startOperation;
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);
        ApiResult untrusted = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                           operation, QStringLiteral("untrusted-intent"),
                                           QStringLiteral("unused-credential"));
        untrusted.data.insert(QStringLiteral("realtime_base_url"), untrustedUrl);
        emit fixture.api.requestFinished(operation, untrusted);
        QVERIFY2(controller.state() == SessionController::State::Error,
                 qPrintable(untrustedUrl));
        QCOMPARE(controller.errorCode(), QStringLiteral("untrusted_realtime_url"));
        QVERIFY(!controller.isActive());
        QVERIFY(controller.m_realtimeCredential.isEmpty());
        QVERIFY(controller.sessionId().isEmpty());
        QVERIFY(!controller.m_dialActive);
        QVERIFY(!controller.m_handshakeTimer.isActive());
        QVERIFY(controller.m_handshakeExpiry.isNull());
        QCOMPARE(controller.m_realtimeUrl, QString());
        // No dial and no credential spend: an untrusted origin never reaches
        // the transport.
        QCOMPARE(fixture.fake->configs().size(), 0);
        // The unspent intent is ended instead of being left dangling.
        QTRY_VERIFY_WITH_TIMEOUT(
            fixture.rest.requestsFor(endPath).size() == 1
                && requestBody(fixture.rest.requestsFor(endPath).first())
                       .value(QStringLiteral("session_id")).toString()
                       == QStringLiteral("untrusted-intent"),
            2000);
        QCOMPARE(errorSpy.count(), 1);
        controller.clearError();
    }
}

void SessionControllerIntegrationTest::sameOriginRealtimeUrlAccepted()
{
    struct OriginCase {
        QString apiOrigin;
        QString realtimeUrl;
    };
    // Only these shapes can be trusted: the realtime origin must be the scheme
    // partner of the configured API origin, with the same host and effective
    // port. Loopback aliases match each other, but only under equal ports.
    const QList<OriginCase> cases = {
        {QStringLiteral("http://127.0.0.1:3875"),
         QStringLiteral("ws://127.0.0.1:3875/api/v1/realtime")},
        {QStringLiteral("http://localhost:3875"),
         QStringLiteral("ws://127.0.0.1:3875/api/v1/realtime")},
        {QStringLiteral("http://localhost:3875"),
         QStringLiteral("ws://localhost:3875/api/v1/realtime")},
        {QStringLiteral("http://127.0.0.1"),
         QStringLiteral("ws://127.0.0.1/api/v1/realtime")},
        {QStringLiteral("http://127.0.0.1:80"),
         QStringLiteral("ws://127.0.0.1/api/v1/realtime")},
        {QStringLiteral("http://127.0.0.1:3875"),
         QStringLiteral("ws://127.0.0.1:3875/tenant-a/edge/realtime")},
        {QStringLiteral("https://127.0.0.1:8443"),
         QStringLiteral("wss://127.0.0.1:8443/api/v1/realtime")}
    };
    for (int index = 0; index < cases.size(); ++index) {
        const OriginCase &testCase = cases.at(index);
        Fixture fixture;
        auto &controller = fixture.controller;
        QVERIFY2(fixture.api.setBaseUrl(testCase.apiOrigin), qPrintable(testCase.apiOrigin));
        controller.setAccessToken(kJwt);
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QVERIFY2(controller.startSession(), qPrintable(testCase.realtimeUrl));
        const quint64 operation = controller.m_startOperation;
        QVERIFY(operation > 0);
        const QString intent = QStringLiteral("trusted-intent-%1").arg(index);
        ApiResult trusted = intentResult(testCase.realtimeUrl, operation, intent,
                                         QStringLiteral("trusted-credential-%1").arg(index));
        emit fixture.api.requestFinished(operation, trusted);
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QCOMPARE(controller.state(), SessionController::State::Connected);
        QCOMPARE(controller.sessionId(), intent);
        QCOMPARE(controller.m_realtimeUrl, testCase.realtimeUrl);
        QCOMPARE(fixture.fake->configs().size(), 1);
        QCOMPARE(fixture.fake->configs().first().baseUrl, testCase.realtimeUrl);
        QCOMPARE(fixture.fake->configs().first().intentId, intent);
        controller.stopSession(QStringLiteral("trusted-test"));
        QVERIFY(!controller.isActive());
    }

    // A secure API origin also accepts the https spelling, normalized to wss.
    {
        Fixture fixture;
        auto &controller = fixture.controller;
        QVERIFY(fixture.api.setBaseUrl(QStringLiteral("https://127.0.0.1:8443")));
        controller.setAccessToken(kJwt);
        QSignalSpy readySpy(&controller, &SessionController::sessionReady);
        QVERIFY(controller.startSession());
        const quint64 operation = controller.m_startOperation;
        const QString httpsUrl = QStringLiteral("https://127.0.0.1:8443/api/v1/realtime");
        ApiResult trusted = intentResult(httpsUrl, operation,
                                         QStringLiteral("trusted-https-intent"),
                                         QStringLiteral("trusted-https-credential"));
        emit fixture.api.requestFinished(operation, trusted);
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        QCOMPARE(controller.m_realtimeUrl,
                 QStringLiteral("wss://127.0.0.1:8443/api/v1/realtime"));
        QCOMPARE(fixture.fake->configs().size(), 1);
        QCOMPARE(fixture.fake->configs().first().baseUrl,
                 QStringLiteral("wss://127.0.0.1:8443/api/v1/realtime"));
    }
}

void SessionControllerIntegrationTest::handshakeExpiryRotatesCredentialBeforeExpiry()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    const QString intent = QStringLiteral("handshake-expiry-intent");
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QVERIFY(controller.startSession());
    const quint64 initialOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);

    ApiResult initial = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                     initialOperation, intent,
                                     QStringLiteral("expiry-credential-one"));
    const QDateTime expiry = QDateTime::currentDateTimeUtc().addSecs(300);
    initial.data.insert(QStringLiteral("handshake_expires_at"),
                        expiry.toString(Qt::ISODateWithMs));
    emit fixture.api.requestFinished(initialOperation, initial);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

    QVERIFY(controller.m_handshakeTimer.isActive());
    QVERIFY(controller.m_handshakeExpiry.isValid());
    QVERIFY2(controller.m_handshakeTimer.interval() <= 240000
                 && controller.m_handshakeTimer.interval() > 180000,
             qPrintable(QString::number(controller.m_handshakeTimer.interval())));

    QMetaObject::invokeMethod(&controller.m_handshakeTimer, "timeout", Qt::DirectConnection);
    QVERIFY(controller.m_startPending);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 2, 2000);
    const auto rotationRequest = fixture.rest.requestsFor(startPath).at(1);
    QCOMPARE(requestBody(rotationRequest).value(QStringLiteral("session_id")).toString(), intent);

    const quint64 rotationOperation = controller.m_startOperation;
    QVERIFY(rotationOperation > 0);
    ApiResult rotated = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                     rotationOperation, intent,
                                     QStringLiteral("expiry-credential-two"));
    emit fixture.api.requestFinished(rotationOperation, rotated);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QCOMPARE(fixture.fake->configs().size(), 2);
    QCOMPARE(fixture.fake->configs().last().credential, QStringLiteral("expiry-credential-two"));
    QCOMPARE(fixture.fake->configs().last().intentId, intent);

    // The rotated response carries no further expiry, so the rotation stops.
    QVERIFY(!controller.m_handshakeTimer.isActive());
    QVERIFY(!controller.m_handshakeExpiry.isValid());
    QCoreApplication::processEvents();
    QCOMPARE(fixture.rest.count(startPath), 2);
    controller.stopSession(QStringLiteral("expiry-test"));
    QVERIFY(!controller.m_handshakeTimer.isActive());
}

void SessionControllerIntegrationTest::absentHandshakeExpiryCreatesNoTimer()
{
    struct ExpiryCase {
        QString label;
        QString value;
    };
    const QList<ExpiryCase> cases = {
        {QStringLiteral("absent"), QString()},
        {QStringLiteral("empty"), QString()},
        {QStringLiteral("garbage"), QStringLiteral("not-a-timestamp")},
        {QStringLiteral("impossible"), QStringLiteral("2026-13-99T99:99:99Z")},
        {QStringLiteral("elapsed"),
         QDateTime::currentDateTimeUtc().addSecs(-60).toString(Qt::ISODateWithMs)}
    };
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    for (const auto &testCase : cases) {
        Fixture fixture;
        auto &controller = fixture.controller;
        QVERIFY(controller.startSession());
        const quint64 operation = controller.m_startOperation;
        QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);
        ApiResult result = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                        operation, QStringLiteral("no-expiry-intent"),
                                        QStringLiteral("no-expiry-credential"));
        if (!testCase.value.isNull())
            result.data.insert(QStringLiteral("handshake_expires_at"), testCase.value);
        emit fixture.api.requestFinished(operation, result);
        QTRY_COMPARE_WITH_TIMEOUT(controller.state(), SessionController::State::Connected, 5000);
        QVERIFY2(!controller.m_handshakeTimer.isActive(), qPrintable(testCase.label));
        QVERIFY2(!controller.m_handshakeExpiry.isValid(), qPrintable(testCase.label));
        QCoreApplication::processEvents();
        QCOMPARE(fixture.rest.count(startPath), 1);
        controller.stopSession(QStringLiteral("no-expiry-test"));
    }
}

void SessionControllerIntegrationTest::handshakeRotationDuringDialIsDeferred()
{
    Fixture fixture;
    auto &controller = fixture.controller;
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    const QString intent = QStringLiteral("handshake-defer-intent");
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QVERIFY(controller.startSession());
    const quint64 initialOperation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);

    ApiResult initial = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                     initialOperation, intent,
                                     QStringLiteral("defer-credential-one"));
    initial.data.insert(QStringLiteral("handshake_expires_at"),
                        QDateTime::currentDateTimeUtc().addSecs(300)
                            .toString(Qt::ISODateWithMs));
    emit fixture.api.requestFinished(initialOperation, initial);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
    QVERIFY(controller.m_handshakeTimer.isActive());

    // A dial owns the credential: the pending rotation must be rearmed rather
    // than dropped.
    controller.m_dialActive = true;
    QMetaObject::invokeMethod(&controller.m_handshakeTimer, "timeout", Qt::DirectConnection);
    QVERIFY(!controller.m_startPending);
    QCOMPARE(fixture.rest.count(startPath), 1);
    QVERIFY(controller.m_handshakeTimer.isActive());

    controller.m_dialActive = false;
    QMetaObject::invokeMethod(&controller.m_handshakeTimer, "timeout", Qt::DirectConnection);
    QVERIFY(controller.m_startPending);
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 2, 2000);
    const auto rotationRequest = fixture.rest.requestsFor(startPath).at(1);
    QCOMPARE(requestBody(rotationRequest).value(QStringLiteral("session_id")).toString(), intent);

    const quint64 rotationOperation = controller.m_startOperation;
    ApiResult rotated = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                     rotationOperation, intent,
                                     QStringLiteral("defer-credential-two"));
    emit fixture.api.requestFinished(rotationOperation, rotated);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 2, 5000);
    QVERIFY(!controller.m_handshakeTimer.isActive());
}

void SessionControllerIntegrationTest::dialedRealtimeUrlForwardsModelOnce()
{
    auto realtime = std::make_shared<LoopbackRealtime>();
    QVERIFY(realtime->start());
    auto driver = std::make_shared<LoopbackDialDriver>(realtime->port());
    Fixture fixture;
    fixture.signaling.setDriverFactory([driver]() { return driver; });
    auto &controller = fixture.controller;
    const QString startPath = QStringLiteral("/api/v1/streaming/session-start");
    QSignalSpy readySpy(&controller, &SessionController::sessionReady);
    QVERIFY(controller.startSession(QStringLiteral("lucy-2.6"), {}, QStringLiteral("hd")));
    const quint64 operation = controller.m_startOperation;
    QTRY_COMPARE_WITH_TIMEOUT(fixture.rest.count(startPath), 1, 2000);
    ApiResult result = intentResult(sameOriginRealtimeUrl(fixture.rest.serverPort()),
                                    operation, QStringLiteral("model-query-intent"),
                                    QStringLiteral("model-query-credential"));
    emit fixture.api.requestFinished(operation, result);
    QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);

    QTRY_COMPARE_WITH_TIMEOUT(realtime->targets.size(), 1, 5000);
    const QString dialed = realtime->targets.constFirst();
    const QUrl dialedUrl(dialed);
    QVERIFY2(dialedUrl.path().endsWith(QStringLiteral("/v1/stream")), qPrintable(dialed));
    const QList<QPair<QString, QString>> items = QUrlQuery(dialedUrl.query()).queryItems();
    QCOMPARE(items.size(), 2);
    QCOMPARE(items.constFirst().first, QStringLiteral("api_key"));
    QCOMPARE(items.constFirst().second, QStringLiteral("model-query-credential"));
    QCOMPARE(items.constLast().first, QStringLiteral("model"));
    QCOMPARE(items.constLast().second, QStringLiteral("lucy-2.6"));
    QVERIFY(items.constLast().second.startsWith(QLatin1String("lucy-2.")));

    int modelItems = 0;
    for (const auto &item : items) {
        if (item.first == QLatin1String("model"))
            ++modelItems;
    }
    QCOMPARE(modelItems, 1);
    controller.stopSession(QStringLiteral("model-query-test"));
}

QTEST_MAIN(SessionControllerIntegrationTest)
