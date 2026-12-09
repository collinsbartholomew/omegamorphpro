#pragma once

#include <QObject>
#include <QPointer>
#include <QString>
#include <QTimer>
#include <QUrl>
#include <QVariantMap>

class QJsonObject;
class QWebSocket;

struct BalanceWebSocketTiming {
    int connectTimeoutMs = 10000;
    int helloTimeoutMs = 10000;
    int pingIntervalMs = 30000;
    int pongTimeoutMs = 90000;
    int reconnectBaseDelayMs = 1000;
    int reconnectMaxDelayMs = 30000;
    double reconnectJitterRatio = 0.25;
};

/** Authenticated client for the backend's balance-only /api/v1/ws channel.
 *
 * This service is deliberately independent of Decart/LiveKit signaling. The
 * bearer is sent only in the Authorization header; product identity is carried
 * by the product and frontend_id query aliases. A valid force_disconnect
 * suppresses automatic retries until reconnect() or a bearer rotation.
 */
class BalanceWebSocketClient final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(BalanceWebSocketClient)

    Q_PROPERTY(bool active READ isActive NOTIFY activeChanged)
    Q_PROPERTY(bool connected READ isConnected NOTIFY connectedChanged)
    Q_PROPERTY(bool ready READ isReady NOTIFY readyChanged)
    Q_PROPERTY(QString connectionState READ connectionState NOTIFY connectionStateChanged)
    Q_PROPERTY(QString productId READ productId NOTIFY productIdChanged)
    Q_PROPERTY(QString userId READ userId NOTIFY userIdChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY lastErrorChanged)
    Q_PROPERTY(QString lastErrorCode READ lastErrorCode NOTIFY lastErrorChanged)
    Q_PROPERTY(QString forceDisconnectReason READ forceDisconnectReason
                   NOTIFY forceDisconnectReasonChanged)
    Q_PROPERTY(int reconnectAttempt READ reconnectAttempt NOTIFY reconnectAttemptChanged)

public:
    explicit BalanceWebSocketClient(QObject *parent = nullptr);
    ~BalanceWebSocketClient() override;

    bool isActive() const { return m_active; }
    bool isConnected() const { return m_connected; }
    bool isReady() const { return m_ready; }
    QString connectionState() const { return m_connectionState; }
    QString productId() const { return m_productId; }
    QString userId() const { return m_userId; }
    QString lastError() const { return m_lastError; }
    QString lastErrorCode() const { return m_lastErrorCode; }
    QString forceDisconnectReason() const { return m_forceDisconnectReason; }
    int reconnectAttempt() const { return m_reconnectAttempt; }
    QUrl serverUrl() const { return m_serverUrl; }

    BalanceWebSocketTiming timing() const { return m_timing; }
    bool setTiming(const BalanceWebSocketTiming &timing);

public slots:
    bool start(const QUrl &apiBaseOrWebSocketUrl, const QString &productId,
               const QString &accessToken);
    void stop();
    void reconnect();
    void setAccessToken(const QString &accessToken);

signals:
    void activeChanged();
    void connectedChanged();
    void readyChanged();
    void connectionStateChanged();
    void productIdChanged();
    void userIdChanged();
    void lastErrorChanged();
    void forceDisconnectReasonChanged();
    void reconnectAttemptChanged();

    void helloReceived(const QString &configRevision, const QString &publicBaseUrl);
    void balanceUpdated(const QVariantMap &balance);
    void configUpdateReceived(const QString &configRevision, const QString &action);
    void bootstrapRefreshRequested(const QString &configRevision);
    void forceDisconnectReceived(const QString &reason);
    void reconnecting(int attempt, int delayMs);
    void pongReceived();
    void protocolWarning(const QString &reason);
    void errorOccurred(const QString &message, const QString &code);

private:
    void openSocket();
    void closeSocket(bool abortSocket = true);
    void scheduleReconnect();
    void failConnection(QWebSocket *socket, quint64 generation,
                        const QString &message, const QString &code);
    void handleTextMessage(QWebSocket *socket, quint64 generation, const QString &message);
    void handleHello(QWebSocket *socket, quint64 generation, const QJsonObject &object);
    void handleBalance(const QJsonObject &object);
    void handleConfigUpdate(QWebSocket *socket, quint64 generation, const QJsonObject &object);
    void handleForceDisconnect(QWebSocket *socket, quint64 generation, const QJsonObject &object);
    void handleRevocationClose(QWebSocket *socket, quint64 generation, const QString &reason);
    bool validateEnvelope(const QJsonObject &object, bool hello = false);
    bool isCurrentConnection(const QWebSocket *socket, quint64 generation) const;
    void sendPing();
    void warnProtocol(const QString &reason);

    void setActive(bool active);
    void setConnected(bool connected);
    void setReady(bool ready);
    void setConnectionState(const QString &state);
    void setUserId(const QString &userId);
    void setError(const QString &message, const QString &code);
    void clearError();
    void setForceDisconnectReason(const QString &reason);
    void setReconnectAttempt(int attempt);

    QUrl m_serverUrl;
    QString m_productId = QStringLiteral("secondary");
    QString m_accessToken;
    QString m_connectionState = QStringLiteral("disconnected");
    QString m_userId;
    QString m_lastError;
    QString m_lastErrorCode;
    QString m_forceDisconnectReason;

    QPointer<QWebSocket> m_socket;
    quint64 m_generation = 0;
    bool m_destroying = false;
    bool m_active = false;
    bool m_connected = false;
    bool m_ready = false;
    bool m_forceDisconnectLatched = false;
    int m_reconnectAttempt = 0;

    BalanceWebSocketTiming m_timing;
    QTimer m_reconnectTimer;
    QTimer m_connectTimer;
    QTimer m_pingTimer;
    QTimer m_pongTimer;
};
