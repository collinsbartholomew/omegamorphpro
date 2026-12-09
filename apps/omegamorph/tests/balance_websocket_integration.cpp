#include "services/BalanceWebSocketClient.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QList>
#include <QPointer>
#include <QSignalSpy>
#include <QTest>
#include <QUrlQuery>
#include <QWebSocket>
#include <QWebSocketServer>

#include <memory>

namespace {
constexpr int kWaitMs = 4000;

BalanceWebSocketTiming testTiming()
{
    BalanceWebSocketTiming timing;
    timing.connectTimeoutMs = 300;
    timing.helloTimeoutMs = 120;
    timing.pingIntervalMs = 35;
    timing.pongTimeoutMs = 180;
    timing.reconnectBaseDelayMs = 40;
    timing.reconnectMaxDelayMs = 80;
    timing.reconnectJitterRatio = 0.0;
#if defined(__SANITIZE_THREAD__) || defined(__has_feature)
#if defined(__has_feature)
#if __has_feature(thread_sanitizer)
    timing.helloTimeoutMs = 2000;
    timing.pingIntervalMs = 500;
    timing.pongTimeoutMs = 4000;
    timing.reconnectBaseDelayMs = 200;
    timing.reconnectMaxDelayMs = 400;
#endif
#else
    timing.helloTimeoutMs = 2000;
    timing.pingIntervalMs = 500;
    timing.pongTimeoutMs = 4000;
    timing.reconnectBaseDelayMs = 200;
    timing.reconnectMaxDelayMs = 400;
#endif
#endif
    return timing;
}

QJsonObject message(const QString &type, const QString &product = QStringLiteral("secondary"),
                    const QString &userId = QStringLiteral("user-1"))
{
    return {
        {QStringLiteral("type"), type},
        {QStringLiteral("product"), product},
        {QStringLiteral("user_id"), userId},
    };
}

QJsonObject balanceMessage()
{
    auto object = message(QStringLiteral("balance_update"));
    object.insert(QStringLiteral("credit_balance"), 125.5);
    object.insert(QStringLiteral("bonus_balance"), 20.0);
    object.insert(QStringLiteral("total"), 145.5);
    object.insert(QStringLiteral("credits"), 145.5);
    object.insert(QStringLiteral("plan"), QStringLiteral("pro"));
    return object;
}

class LoopbackBalanceServer
{
public:
    LoopbackBalanceServer()
        : server(QStringLiteral("balance-loopback"), QWebSocketServer::NonSecureMode)
    {
        QObject::connect(&server, &QWebSocketServer::newConnection, [this]() {
            while (server.hasPendingConnections()) {
                QWebSocket *socket = server.nextPendingConnection();
                if (!socket)
                    continue;
                socket->setParent(&server);
                sockets.append(socket);
                records.append({socket->requestUrl(),
                                socket->request().rawHeader("Authorization"),
                                socket->request().rawHeader("X-Frontend-Id")});
                QObject::connect(socket, &QWebSocket::textMessageReceived,
                                 [this, socket](const QString &text) {
                    const QJsonDocument document = QJsonDocument::fromJson(text.toUtf8());
                    if (!document.isObject())
                        return;
                    const QJsonObject object = document.object();
                    received.append(object);
                    if (object.value(QStringLiteral("type")).toString() == QLatin1String("ping")
                        && autoPong) {
                        send(socket, message(QStringLiteral("pong")));
                    }
                });
                if (autoHello)
                    QTimer::singleShot(0, socket, [this, socket]() { sendHello(socket); });
            }
        });
    }

    ~LoopbackBalanceServer()
    {
        for (const auto &socket : sockets) {
            if (socket)
                socket->abort();
        }
        server.close();
    }

    bool listen() { return server.listen(QHostAddress::LocalHost, 0); }
    QUrl baseUrl() const { return server.serverUrl(); }
    int connectionCount() const { return records.size(); }

    void send(QWebSocket *socket, const QJsonObject &object)
    {
        if (socket && socket->state() == QAbstractSocket::ConnectedState)
            socket->sendTextMessage(QString::fromUtf8(QJsonDocument(object).toJson(QJsonDocument::Compact)));
    }

    void sendAt(int index, const QJsonObject &object)
    {
        QVERIFY(index >= 0 && index < sockets.size());
        send(sockets.at(index), object);
    }

    void sendTextAt(int index, const QString &text)
    {
        QVERIFY(index >= 0 && index < sockets.size());
        QWebSocket *socket = sockets.at(index);
        if (socket && socket->state() == QAbstractSocket::ConnectedState)
            socket->sendTextMessage(text);
    }

    void closeAt(int index, QWebSocketProtocol::CloseCode code, const QString &reason)
    {
        QVERIFY(index >= 0 && index < sockets.size());
        QWebSocket *socket = sockets.at(index);
        if (socket && socket->state() == QAbstractSocket::ConnectedState)
            socket->close(code, reason);
    }

    void sendHello(QWebSocket *socket, const QString &revision = QStringLiteral("1.8.0"))
    {
        auto hello = message(QStringLiteral("hello"));
        if (!revision.isNull())
            hello.insert(QStringLiteral("config_revision"), revision);
        hello.insert(QStringLiteral("public_base_url"), QStringLiteral("https://unit.test"));
        send(socket, hello);
    }

    int pingCount() const
    {
        int count = 0;
        for (const auto &object : received) {
            if (object.value(QStringLiteral("type")).toString() == QLatin1String("ping"))
                ++count;
        }
        return count;
    }

    struct Record {
        QUrl url;
        QByteArray authorization;
        QByteArray frontendId;
    };

    QWebSocketServer server;
    QList<QPointer<QWebSocket>> sockets;
    QList<Record> records;
    QList<QJsonObject> received;
    bool autoHello = true;
    bool autoPong = true;
};

int childSocketCount(const BalanceWebSocketClient &client)
{
    return static_cast<int>(client.findChildren<QWebSocket *>(Qt::FindDirectChildrenOnly).size());
}

void startReady(BalanceWebSocketClient &client, LoopbackBalanceServer &server,
                const QString &token = QStringLiteral("jwt-one"))
{
    const int previousConnections = server.connectionCount();
    QVERIFY(client.setTiming(testTiming()));
    QVERIFY(client.start(server.baseUrl(), QStringLiteral("secondary"), token));
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    QCOMPARE(server.connectionCount(), previousConnections + 1);
}
} // namespace

class BalanceWebSocketIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void handshakeHelloBalanceAndPingPong();
    void bearerRotationUsesFreshHeaderAndStopsOnEmptyToken();
    void malformedAndOutOfOrderMessagesAreRejected();
    void forceDisconnectRequiresExplicitRearm();
    void timeoutBackoffAndTeardownAreDeterministic();
    void pongTimeoutAndConfigurationValidation();
    void reconnectFromConnectingKeepsSingleSocket();
    void deletionFromConnectingDoesNotOpenOrLeakSocket();
    void observerTeardownDoesNotResurrectLifecycle();
    void configRevisionAcceptsBackendStringAndNumberForms();
    void policyRevocationCloseLatchesUntilExplicitRearm();
    void revocationCloseMatchesReasonAndPolicyCode();
};

void BalanceWebSocketIntegrationTest::handshakeHelloBalanceAndPingPong()
{
    LoopbackBalanceServer server;
    QVERIFY(server.listen());
    BalanceWebSocketClient client;
    QVERIFY(client.setTiming(testTiming()));
    QSignalSpy hello(&client, &BalanceWebSocketClient::helloReceived);
    QSignalSpy bootstrap(&client, &BalanceWebSocketClient::bootstrapRefreshRequested);
    QSignalSpy balances(&client, &BalanceWebSocketClient::balanceUpdated);
    QSignalSpy pongs(&client, &BalanceWebSocketClient::pongReceived);

    QUrl httpBase = server.baseUrl();
    httpBase.setScheme(QStringLiteral("http"));
    httpBase.setPath(QStringLiteral("/ignored"));
    httpBase.setQuery(QStringLiteral("token=query-secret"));
    QVERIFY(client.start(httpBase, QStringLiteral("secondary"), QStringLiteral("jwt-one")));
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    QCOMPARE(server.connectionCount(), 1);
    QCOMPARE(client.userId(), QStringLiteral("user-1"));
    QCOMPARE(hello.size(), 1);
    QCOMPARE(hello.constFirst().at(0).toString(), QStringLiteral("1.8.0"));
    QCOMPARE(hello.constFirst().at(1).toString(), QStringLiteral("https://unit.test"));
    QCOMPARE(bootstrap.size(), 1);

    const auto &record = server.records.constFirst();
    QCOMPARE(record.url.path(), QStringLiteral("/api/v1/ws"));
    const QUrlQuery query(record.url);
    QCOMPARE(query.queryItemValue(QStringLiteral("product")), QStringLiteral("secondary"));
    QCOMPARE(query.queryItemValue(QStringLiteral("frontend_id")), QStringLiteral("secondary"));
    QVERIFY(!query.hasQueryItem(QStringLiteral("token")));
    QVERIFY(!record.url.toString().contains(QStringLiteral("jwt-one")));
    QVERIFY(!record.url.toString().contains(QStringLiteral("query-secret")));
    QCOMPARE(record.authorization, QByteArrayLiteral("Bearer jwt-one"));
    QCOMPARE(record.frontendId, QByteArrayLiteral("secondary"));

    server.sendAt(0, balanceMessage());
    QTRY_COMPARE_WITH_TIMEOUT(balances.size(), 1, kWaitMs);
    const QVariantMap balance = balances.constFirst().constFirst().toMap();
    QCOMPARE(balance.value(QStringLiteral("credit_balance")).toDouble(), 125.5);
    QCOMPARE(balance.value(QStringLiteral("bonus_balance")).toDouble(), 20.0);
    QCOMPARE(balance.value(QStringLiteral("total")).toDouble(), 145.5);
    QCOMPARE(balance.value(QStringLiteral("credits")).toDouble(), 145.5);
    QCOMPARE(balance.value(QStringLiteral("plan")).toString(), QStringLiteral("pro"));

    QTRY_VERIFY_WITH_TIMEOUT(server.pingCount() >= 1, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(pongs.size() >= 1, kWaitMs);
    client.stop();
    QVERIFY(!client.isActive());
    QVERIFY(!client.isConnected());
    QVERIFY(!client.isReady());
    QVERIFY(client.userId().isEmpty());
    QCOMPARE(client.connectionState(), QStringLiteral("disconnected"));
    QTest::qWait(120);
    QCOMPARE(server.connectionCount(), 1);
}

void BalanceWebSocketIntegrationTest::bearerRotationUsesFreshHeaderAndStopsOnEmptyToken()
{
    LoopbackBalanceServer server;
    QVERIFY(server.listen());
    BalanceWebSocketClient client;
    startReady(client, server);
    client.setAccessToken(QStringLiteral("jwt-one"));
    QTest::qWait(60);
    QCOMPARE(server.connectionCount(), 1);

    client.setAccessToken(QStringLiteral("jwt-two"));
    QTRY_COMPARE_WITH_TIMEOUT(server.connectionCount(), 2, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    QCOMPARE(server.records.at(0).authorization, QByteArrayLiteral("Bearer jwt-one"));
    QCOMPARE(server.records.at(1).authorization, QByteArrayLiteral("Bearer jwt-two"));
    QVERIFY(!server.records.at(1).url.toString().contains(QStringLiteral("jwt-two")));

    QSignalSpy balances(&client, &BalanceWebSocketClient::balanceUpdated);
    server.sendAt(0, balanceMessage());
    server.sendAt(1, balanceMessage());
    QTRY_COMPARE_WITH_TIMEOUT(balances.size(), 1, kWaitMs);
    client.setAccessToken(QString());
    QVERIFY(!client.isActive());
    QVERIFY(!client.isConnected());
    QTest::qWait(120);
    QCOMPARE(server.connectionCount(), 2);
}

void BalanceWebSocketIntegrationTest::malformedAndOutOfOrderMessagesAreRejected()
{
    LoopbackBalanceServer server;
    server.autoHello = false;
    QVERIFY(server.listen());
    BalanceWebSocketClient client;
    auto timing = testTiming();
    timing.helloTimeoutMs = 1000;
    QVERIFY(client.setTiming(timing));
    QSignalSpy balances(&client, &BalanceWebSocketClient::balanceUpdated);
    QSignalSpy configs(&client, &BalanceWebSocketClient::configUpdateReceived);
    QSignalSpy warnings(&client, &BalanceWebSocketClient::protocolWarning);
    QVERIFY(client.start(server.baseUrl(), QStringLiteral("secondary"), QStringLiteral("jwt-one")));
    QTRY_VERIFY_WITH_TIMEOUT(client.isConnected(), kWaitMs);
    QVERIFY(!client.isReady());

    server.sendAt(0, balanceMessage());
    server.sendTextAt(0, QStringLiteral("not json"));
    server.sendTextAt(0, QStringLiteral("[]"));
    auto unknown = message(QStringLiteral("future_message"));
    server.sendAt(0, unknown);
    auto wrongHello = message(QStringLiteral("hello"), QStringLiteral("livemorph"));
    server.sendAt(0, wrongHello);
    QTest::qWait(80);
    QCOMPARE(balances.size(), 0);
    QVERIFY(!client.isReady());
    QVERIFY(warnings.size() >= 4);

    server.sendHello(server.sockets.at(0));
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    const int warningCount = warnings.size();
    auto wrongProduct = balanceMessage();
    wrongProduct.insert(QStringLiteral("product"), QStringLiteral("livemorph"));
    server.sendAt(0, wrongProduct);
    auto wrongUser = balanceMessage();
    wrongUser.insert(QStringLiteral("user_id"), QStringLiteral("other-user"));
    server.sendAt(0, wrongUser);
    auto invalidCredit = balanceMessage();
    invalidCredit.insert(QStringLiteral("credit_balance"), QStringLiteral("125.5"));
    server.sendAt(0, invalidCredit);
    auto invalidBonus = balanceMessage();
    invalidBonus.insert(QStringLiteral("bonus_balance"), QStringLiteral("twenty"));
    server.sendAt(0, invalidBonus);
    auto duplicateHello = message(QStringLiteral("hello"), QStringLiteral("secondary"),
                                  QStringLiteral("other-user"));
    server.sendAt(0, duplicateHello);
    auto oversized = balanceMessage();
    oversized.insert(QStringLiteral("padding"), QString(70 * 1024, QLatin1Char('x')));
    server.sendAt(0, oversized);
    QTest::qWait(100);
    QCOMPARE(balances.size(), 0);
    QCOMPARE(client.userId(), QStringLiteral("user-1"));
    QVERIFY(warnings.size() >= warningCount + 6);

    auto config = message(QStringLiteral("config_update"));
    config.insert(QStringLiteral("config_revision"), QStringLiteral("1.9.0"));
    config.insert(QStringLiteral("action"), QStringLiteral("refetch_bootstrap"));
    server.sendAt(0, config);
    QTRY_COMPARE_WITH_TIMEOUT(configs.size(), 1, kWaitMs);
    QCOMPARE(configs.constFirst().at(0).toString(), QStringLiteral("1.9.0"));
    QCOMPARE(configs.constFirst().at(1).toString(), QStringLiteral("refetch_bootstrap"));
    server.sendAt(0, balanceMessage());
    QTRY_COMPARE_WITH_TIMEOUT(balances.size(), 1, kWaitMs);
    client.stop();
}

void BalanceWebSocketIntegrationTest::forceDisconnectRequiresExplicitRearm()
{
    LoopbackBalanceServer server;
    QVERIFY(server.listen());
    BalanceWebSocketClient client;
    startReady(client, server);
    QSignalSpy forced(&client, &BalanceWebSocketClient::forceDisconnectReceived);

    auto wrongUser = message(QStringLiteral("force_disconnect"), QStringLiteral("secondary"),
                             QStringLiteral("other-user"));
    wrongUser.insert(QStringLiteral("reason"), QStringLiteral("admin"));
    server.sendAt(0, wrongUser);
    QTest::qWait(60);
    QCOMPARE(forced.size(), 0);
    QVERIFY(client.isReady());

    auto forcedMessage = message(QStringLiteral("force_disconnect"));
    forcedMessage.insert(QStringLiteral("reason"), QStringLiteral("credits_depleted"));
    server.sendAt(0, forcedMessage);
    QTRY_COMPARE_WITH_TIMEOUT(forced.size(), 1, kWaitMs);
    QCOMPARE(client.forceDisconnectReason(), QStringLiteral("credits_depleted"));
    QCOMPARE(client.connectionState(), QStringLiteral("force_disconnected"));
    QVERIFY(!client.isConnected());
    QTest::qWait(160);
    QCOMPARE(server.connectionCount(), 1);

    client.reconnect();
    QTRY_COMPARE_WITH_TIMEOUT(server.connectionCount(), 2, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    QVERIFY(client.forceDisconnectReason().isEmpty());

    forcedMessage.insert(QStringLiteral("reason"), QStringLiteral("platform_budget_exhausted"));
    server.sendAt(1, forcedMessage);
    QTRY_COMPARE_WITH_TIMEOUT(forced.size(), 2, kWaitMs);
    client.setAccessToken(QStringLiteral("jwt-two"));
    QTRY_COMPARE_WITH_TIMEOUT(server.connectionCount(), 3, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    QCOMPARE(server.records.at(2).authorization, QByteArrayLiteral("Bearer jwt-two"));
    client.stop();
}

void BalanceWebSocketIntegrationTest::timeoutBackoffAndTeardownAreDeterministic()
{
    LoopbackBalanceServer server;
    server.autoHello = false;
    QVERIFY(server.listen());
    BalanceWebSocketClient client;
    QVERIFY(client.setTiming(testTiming()));
    QSignalSpy errors(&client, &BalanceWebSocketClient::errorOccurred);
    QSignalSpy retries(&client, &BalanceWebSocketClient::reconnecting);
    QVERIFY(client.start(server.baseUrl(), QStringLiteral("secondary"), QStringLiteral("jwt-one")));
    QTRY_VERIFY_WITH_TIMEOUT(client.lastErrorCode() == QLatin1String("hello_timeout"), kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(server.connectionCount(), 2, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(retries.size() >= 1, kWaitMs);
    const BalanceWebSocketTiming timing = testTiming();
    QCOMPARE(retries.at(0).at(0).toInt(), 1);
    QCOMPARE(retries.at(0).at(1).toInt(), timing.reconnectBaseDelayMs);

    QTRY_VERIFY_WITH_TIMEOUT(retries.size() >= 2, kWaitMs);
    QCOMPARE(retries.at(1).at(0).toInt(), 2);
    QCOMPARE(retries.at(1).at(1).toInt(), timing.reconnectMaxDelayMs);
    server.autoHello = true;
    QTRY_COMPARE_WITH_TIMEOUT(server.connectionCount(), 3, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    QCOMPARE(client.reconnectAttempt(), 0);
    QVERIFY(errors.size() >= 2);

    server.sockets.at(2)->close(QWebSocketProtocol::CloseCodeNormal);
    QTRY_COMPARE_WITH_TIMEOUT(retries.size(), 3, kWaitMs);
    client.stop();
    QTest::qWait(140);
    QCOMPARE(server.connectionCount(), 3);

    auto dynamic = std::make_unique<BalanceWebSocketClient>();
    startReady(*dynamic, server);
    const int connections = server.connectionCount();
    dynamic.reset();
    QTest::qWait(140);
    QCOMPARE(server.connectionCount(), connections);
}

void BalanceWebSocketIntegrationTest::pongTimeoutAndConfigurationValidation()
{
    LoopbackBalanceServer server;
    server.autoPong = false;
    QVERIFY(server.listen());
    BalanceWebSocketClient client;
    startReady(client, server);
    QTRY_VERIFY_WITH_TIMEOUT(client.lastErrorCode() == QLatin1String("pong_timeout"),
                             testTiming().pongTimeoutMs * 2);
    client.stop();

    QVERIFY(!client.start(QUrl(QStringLiteral("ws://example.com")), QStringLiteral("secondary"),
                          QStringLiteral("jwt-one")));
    QCOMPARE(client.lastErrorCode(), QStringLiteral("insecure_url"));
    QVERIFY(!client.start(QUrl(QStringLiteral("ftp://127.0.0.1")), QStringLiteral("secondary"),
                          QStringLiteral("jwt-one")));
    QCOMPARE(client.lastErrorCode(), QStringLiteral("invalid_url"));
    QVERIFY(!client.start(server.baseUrl(), QStringLiteral("bad product"), QStringLiteral("jwt-one")));
    QCOMPARE(client.lastErrorCode(), QStringLiteral("invalid_product"));
    QVERIFY(!client.start(server.baseUrl(), QStringLiteral("secondary"), QString()));
    QCOMPARE(client.lastErrorCode(), QStringLiteral("missing_token"));
    QVERIFY(!client.start(server.baseUrl(), QStringLiteral("secondary"),
                          QStringLiteral("bad\r\nAuthorization: injected")));
    QCOMPARE(client.lastErrorCode(), QStringLiteral("invalid_token"));

    auto invalidTiming = testTiming();
    invalidTiming.reconnectJitterRatio = 2.0;
    QVERIFY(!client.setTiming(invalidTiming));
    const QMetaObject &meta = BalanceWebSocketClient::staticMetaObject;
    QVERIFY(meta.indexOfMethod("sendOffer(QString)") < 0);
    QVERIFY(meta.indexOfMethod("sendIceCandidate(QJsonObject)") < 0);
    QCOMPARE(server.connectionCount(), 1);
}

void BalanceWebSocketIntegrationTest::reconnectFromConnectingKeepsSingleSocket()
{
    LoopbackBalanceServer server;
    QVERIFY(server.listen());
    BalanceWebSocketClient client;
    QVERIFY(client.setTiming(testTiming()));
    bool reentered = false;
    int connectingSignals = 0;
    connect(&client, &BalanceWebSocketClient::connectionStateChanged, [&]() {
        if (client.connectionState() != QLatin1String("connecting"))
            return;
        ++connectingSignals;
        if (!reentered) {
            reentered = true;
            client.reconnect();
        }
    });

    QVERIFY(client.start(server.baseUrl(), QStringLiteral("secondary"), QStringLiteral("jwt-one")));
    QVERIFY(reentered);
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    QTRY_COMPARE_WITH_TIMEOUT(childSocketCount(client), 1, kWaitMs);
    QCOMPARE(server.connectionCount(), 1);
    QCOMPARE(connectingSignals, 1);
    QCOMPARE(server.records.constFirst().authorization, QByteArrayLiteral("Bearer jwt-one"));
    QTest::qWait(120);
    QCOMPARE(childSocketCount(client), 1);
    QCOMPARE(server.connectionCount(), 1);
    client.stop();
    QTRY_COMPARE_WITH_TIMEOUT(childSocketCount(client), 0, kWaitMs);
    QCOMPARE(server.connectionCount(), 1);
}

void BalanceWebSocketIntegrationTest::deletionFromConnectingDoesNotOpenOrLeakSocket()
{
    LoopbackBalanceServer server;
    QVERIFY(server.listen());
    auto client = std::make_unique<BalanceWebSocketClient>();
    QVERIFY(client->setTiming(testTiming()));
    BalanceWebSocketClient *raw = client.get();
    QPointer<BalanceWebSocketClient> lifetime(raw);
    bool deleted = false;
    connect(raw, &BalanceWebSocketClient::connectionStateChanged, [&, raw]() {
        if (deleted || raw->connectionState() != QLatin1String("connecting"))
            return;
        deleted = true;
        client.reset();
    });

    QVERIFY(raw->start(server.baseUrl(), QStringLiteral("secondary"), QStringLiteral("jwt-one")));
    QVERIFY(deleted);
    QVERIFY(!client);
    QVERIFY(lifetime.isNull());
    QTest::qWait(120);
    QCOMPARE(server.connectionCount(), 0);
}

void BalanceWebSocketIntegrationTest::observerTeardownDoesNotResurrectLifecycle()
{
    {
        LoopbackBalanceServer server;
        server.autoHello = false;
        QVERIFY(server.listen());
        BalanceWebSocketClient client;
        QVERIFY(client.setTiming(testTiming()));
        bool stopped = false;
        connect(&client, &BalanceWebSocketClient::connectedChanged, [&]() {
            if (client.isConnected()) {
                stopped = true;
                client.stop();
            }
        });
        QVERIFY(client.start(server.baseUrl(), QStringLiteral("secondary"), QStringLiteral("jwt-one")));
        QTRY_VERIFY_WITH_TIMEOUT(stopped, kWaitMs);
        QVERIFY(!client.isActive());
        QCOMPARE(client.connectionState(), QStringLiteral("disconnected"));
        QTest::qWait(160);
        QCOMPARE(server.connectionCount(), 1);
    }

    {
        LoopbackBalanceServer server;
        QVERIFY(server.listen());
        BalanceWebSocketClient client;
        QVERIFY(client.setTiming(testTiming()));
        QSignalSpy hello(&client, &BalanceWebSocketClient::helloReceived);
        bool stopped = false;
        connect(&client, &BalanceWebSocketClient::readyChanged, [&]() {
            if (client.isReady()) {
                stopped = true;
                client.stop();
            }
        });
        QVERIFY(client.start(server.baseUrl(), QStringLiteral("secondary"), QStringLiteral("jwt-one")));
        QTRY_VERIFY_WITH_TIMEOUT(stopped, kWaitMs);
        QVERIFY(!client.isActive());
        QCOMPARE(client.connectionState(), QStringLiteral("disconnected"));
        QCOMPARE(hello.size(), 0);
        QTest::qWait(120);
        QCOMPARE(server.connectionCount(), 1);
    }

    {
        LoopbackBalanceServer server;
        QVERIFY(server.listen());
        BalanceWebSocketClient client;
        startReady(client, server);
        bool stopped = false;
        connect(&client, &BalanceWebSocketClient::errorOccurred,
                [&](const QString &, const QString &code) {
            if (code == QLatin1String("force_disconnect")) {
                stopped = true;
                client.stop();
            }
        });
        auto forced = message(QStringLiteral("force_disconnect"));
        forced.insert(QStringLiteral("reason"), QStringLiteral("admin"));
        server.sendAt(0, forced);
        QTRY_VERIFY_WITH_TIMEOUT(stopped, kWaitMs);
        QVERIFY(!client.isActive());
        QCOMPARE(client.connectionState(), QStringLiteral("disconnected"));
        QTest::qWait(120);
        QCOMPARE(server.connectionCount(), 1);
    }
}

void BalanceWebSocketIntegrationTest::configRevisionAcceptsBackendStringAndNumberForms()
{
    {
        LoopbackBalanceServer server;
        QVERIFY(server.listen());
        BalanceWebSocketClient client;
        QVERIFY(client.setTiming(testTiming()));
        QSignalSpy hello(&client, &BalanceWebSocketClient::helloReceived);
        QSignalSpy bootstrap(&client, &BalanceWebSocketClient::bootstrapRefreshRequested);
        QVERIFY(client.start(server.baseUrl(), QStringLiteral("secondary"), QStringLiteral("jwt-one")));
        QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
        QCOMPARE(hello.size(), 1);
        QCOMPARE(hello.constFirst().at(0).toString(), QStringLiteral("1.8.0"));
        QCOMPARE(bootstrap.size(), 1);
        client.stop();
    }
    {
        LoopbackBalanceServer server;
        server.autoHello = false;
        QVERIFY(server.listen());
        BalanceWebSocketClient client;
        QVERIFY(client.setTiming(testTiming()));
        QSignalSpy hello(&client, &BalanceWebSocketClient::helloReceived);
        QVERIFY(client.start(server.baseUrl(), QStringLiteral("secondary"), QStringLiteral("jwt-one")));
        QTRY_VERIFY_WITH_TIMEOUT(client.isConnected(), kWaitMs);
        auto numeric = message(QStringLiteral("hello"));
        numeric.insert(QStringLiteral("config_revision"), 7);
        server.sendAt(0, numeric);
        QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
        QCOMPARE(hello.size(), 1);
        QCOMPARE(hello.constFirst().at(0).toString(), QStringLiteral("7"));
        client.stop();
    }
    {
        LoopbackBalanceServer server;
        server.autoHello = false;
        QVERIFY(server.listen());
        BalanceWebSocketClient client;
        QVERIFY(client.setTiming(testTiming()));
        QSignalSpy hello(&client, &BalanceWebSocketClient::helloReceived);
        QSignalSpy configs(&client, &BalanceWebSocketClient::configUpdateReceived);
        QSignalSpy warnings(&client, &BalanceWebSocketClient::protocolWarning);
        QVERIFY(client.start(server.baseUrl(), QStringLiteral("secondary"), QStringLiteral("jwt-one")));
        QTRY_VERIFY_WITH_TIMEOUT(client.isConnected(), kWaitMs);
        server.sendHello(server.sockets.at(0), QString());
        QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
        QCOMPARE(hello.size(), 1);
        QVERIFY(hello.constFirst().at(0).toString().isEmpty());

        server.sendAt(0, message(QStringLiteral("config_update")));
        QTest::qWait(80);
        QCOMPARE(configs.size(), 0);
        QVERIFY(warnings.size() >= 1);

        auto emptyRevision = message(QStringLiteral("config_update"));
        emptyRevision.insert(QStringLiteral("config_revision"), QString());
        server.sendAt(0, emptyRevision);
        const QList<QJsonValue> invalidRevisions{QJsonValue(true), QJsonValue(QJsonArray()),
                                                 QJsonValue(QJsonObject()),
                                                 QJsonValue(QString(257, QLatin1Char('r')))};
        for (const auto &revision : invalidRevisions) {
            auto invalid = message(QStringLiteral("config_update"));
            invalid.insert(QStringLiteral("config_revision"), revision);
            server.sendAt(0, invalid);
        }
        QTest::qWait(150);
        QCOMPARE(configs.size(), 0);

        auto valid = message(QStringLiteral("config_update"));
        valid.insert(QStringLiteral("config_revision"), QStringLiteral("sha256:abcdef"));
        server.sendAt(0, valid);
        QTRY_COMPARE_WITH_TIMEOUT(configs.size(), 1, kWaitMs);
        QCOMPARE(configs.constFirst().at(0).toString(), QStringLiteral("sha256:abcdef"));
        QCOMPARE(configs.constFirst().at(1).toString(), QStringLiteral("refetch_bootstrap"));
        client.stop();
    }
}

void BalanceWebSocketIntegrationTest::policyRevocationCloseLatchesUntilExplicitRearm()
{
    LoopbackBalanceServer server;
    QVERIFY(server.listen());
    BalanceWebSocketClient client;
    startReady(client, server);
    QSignalSpy forced(&client, &BalanceWebSocketClient::forceDisconnectReceived);
    QSignalSpy errors(&client, &BalanceWebSocketClient::errorOccurred);
    QSignalSpy warnings(&client, &BalanceWebSocketClient::protocolWarning);
    QSignalSpy retries(&client, &BalanceWebSocketClient::reconnecting);

    server.closeAt(0, QWebSocketProtocol::CloseCodePolicyViolated, QStringLiteral("session revoked"));
    QTRY_COMPARE_WITH_TIMEOUT(forced.size(), 1, kWaitMs);
    QCOMPARE(forced.constFirst().constFirst().toString(), QStringLiteral("session revoked"));
    QCOMPARE(client.forceDisconnectReason(), QStringLiteral("session revoked"));
    QCOMPARE(client.connectionState(), QStringLiteral("force_disconnected"));
    QVERIFY(!client.isConnected());
    QVERIFY(!client.isReady());
    QCOMPARE(client.lastErrorCode(), QStringLiteral("session_revoked"));
    QVERIFY(warnings.size() >= 1);
    QCOMPARE(warnings.constFirst().constFirst().toString(), QStringLiteral("session_revoked"));
    QVERIFY(errors.size() >= 1);
    QCOMPARE(errors.constFirst().at(1).toString(), QStringLiteral("session_revoked"));
    QTest::qWait(200);
    QCOMPARE(server.connectionCount(), 1);
    QCOMPARE(retries.size(), 0);

    client.reconnect();
    QTRY_COMPARE_WITH_TIMEOUT(server.connectionCount(), 2, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    QVERIFY(client.forceDisconnectReason().isEmpty());
    QCOMPARE(client.connectionState(), QStringLiteral("connected"));

    server.closeAt(1, QWebSocketProtocol::CloseCodePolicyViolated, QStringLiteral("session revoked"));
    QTRY_COMPARE_WITH_TIMEOUT(forced.size(), 2, kWaitMs);
    client.setAccessToken(QStringLiteral("jwt-two"));
    QTRY_COMPARE_WITH_TIMEOUT(server.connectionCount(), 3, kWaitMs);
    QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
    QCOMPARE(server.records.at(2).authorization, QByteArrayLiteral("Bearer jwt-two"));
    QVERIFY(client.forceDisconnectReason().isEmpty());
    client.stop();
}

void BalanceWebSocketIntegrationTest::revocationCloseMatchesReasonAndPolicyCode()
{
    {
        LoopbackBalanceServer server;
        QVERIFY(server.listen());
        BalanceWebSocketClient client;
        startReady(client, server);
        QSignalSpy retries(&client, &BalanceWebSocketClient::reconnecting);

        server.closeAt(0, QWebSocketProtocol::CloseCodeNormal, QStringLiteral("session revoked"));
        QTRY_COMPARE_WITH_TIMEOUT(client.forceDisconnectReason(),
                                  QStringLiteral("session revoked"), kWaitMs);
        QCOMPARE(client.connectionState(), QStringLiteral("force_disconnected"));
        QTest::qWait(200);
        QCOMPARE(server.connectionCount(), 1);
        QCOMPARE(retries.size(), 0);
        client.stop();
    }
    {
        LoopbackBalanceServer server;
        QVERIFY(server.listen());
        BalanceWebSocketClient client;
        startReady(client, server);
        QSignalSpy retries(&client, &BalanceWebSocketClient::reconnecting);

        server.closeAt(0, QWebSocketProtocol::CloseCodePolicyViolated, QString());
        QTRY_COMPARE_WITH_TIMEOUT(client.forceDisconnectReason(),
                                  QStringLiteral("session_revoked"), kWaitMs);
        QCOMPARE(client.connectionState(), QStringLiteral("force_disconnected"));
        QTest::qWait(200);
        QCOMPARE(server.connectionCount(), 1);
        QCOMPARE(retries.size(), 0);
        client.stop();
    }
    {
        LoopbackBalanceServer server;
        QVERIFY(server.listen());
        BalanceWebSocketClient client;
        startReady(client, server);

        server.closeAt(0, QWebSocketProtocol::CloseCodeGoingAway, QStringLiteral("bye"));
        QTRY_COMPARE_WITH_TIMEOUT(server.connectionCount(), 2, kWaitMs);
        QTRY_VERIFY_WITH_TIMEOUT(client.isReady(), kWaitMs);
        QVERIFY(client.forceDisconnectReason().isEmpty());
        QCOMPARE(client.connectionState(), QStringLiteral("connected"));
        client.stop();
    }
}

QTEST_MAIN(BalanceWebSocketIntegrationTest)
#include "balance_websocket_integration.moc"
