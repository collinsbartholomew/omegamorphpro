#pragma once

#include <QByteArray>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>
#include <QUrl>

#include <functional>

struct AuthLoopbackRequest
{
    QByteArray method;
    QString path;
    QHash<QByteArray, QByteArray> headers;
    QByteArray rawBody;
    QJsonObject body;

    QByteArray header(const QByteArray &name) const
    {
        return headers.value(name.toLower());
    }
};

struct AuthLoopbackResponse
{
    int status = 200;
    QByteArray body;
    QByteArray contentType = QByteArray("application/json");
    QHash<QByteArray, QByteArray> headers;
    int delayMs = 0;

    static AuthLoopbackResponse json(const QJsonObject &object, int statusCode = 200)
    {
        AuthLoopbackResponse response;
        response.status = statusCode;
        response.body = QJsonDocument(object).toJson(QJsonDocument::Compact);
        return response;
    }

    static AuthLoopbackResponse json(const QJsonArray &array, int statusCode = 200)
    {
        AuthLoopbackResponse response;
        response.status = statusCode;
        response.body = QJsonDocument(array).toJson(QJsonDocument::Compact);
        return response;
    }

    static AuthLoopbackResponse error(int statusCode, const QString &code,
                                      const QString &message)
    {
        return json({{QStringLiteral("error"), code},
                     {QStringLiteral("message"), message}}, statusCode);
    }

    AuthLoopbackResponse &after(int milliseconds)
    {
        delayMs = milliseconds;
        return *this;
    }
};

class AuthLoopbackServer final : public QObject
{
public:
    using Handler = std::function<AuthLoopbackResponse(const AuthLoopbackRequest &)>;

    explicit AuthLoopbackServer(QObject *parent = nullptr)
        : QObject(parent)
    {
        connect(&m_server, &QTcpServer::newConnection, this, [this] { acceptConnections(); });
    }

    ~AuthLoopbackServer() override
    {
        m_server.close();
    }

    bool listen()
    {
        return m_server.listen(QHostAddress::LocalHost, 0);
    }

    QUrl origin() const
    {
        return QUrl(QStringLiteral("http://127.0.0.1:%1").arg(m_server.serverPort()));
    }

    void setHandler(Handler handler)
    {
        m_handler = std::move(handler);
    }

    QList<AuthLoopbackRequest> requests(const QString &path = {}) const
    {
        QList<AuthLoopbackRequest> result;
        for (const AuthLoopbackRequest &request : m_requests) {
            if (path.isEmpty() || request.path == path)
                result.append(request);
        }
        return result;
    }

    int requestCount(const QString &path) const
    {
        return static_cast<int>(requests(path).size());
    }

    void clearHistory()
    {
        m_requests.clear();
    }

private:
    void acceptConnections()
    {
        while (QTcpSocket *socket = m_server.nextPendingConnection()) {
            socket->setParent(this);
            connect(socket, &QTcpSocket::readyRead, this,
                    [this, socket] { readRequest(socket); });
            connect(socket, &QTcpSocket::disconnected, this, [this, socket] {
                m_buffers.remove(socket);
                socket->deleteLater();
            });
        }
    }

    void readRequest(QTcpSocket *socket)
    {
        QByteArray &buffer = m_buffers[socket];
        buffer.append(socket->readAll());
        const qsizetype headerEnd = buffer.indexOf("\r\n\r\n");
        if (headerEnd < 0) {
            if (buffer.size() > 64 * 1024)
                socket->disconnectFromHost();
            return;
        }

        const QList<QByteArray> lines = buffer.left(headerEnd).split('\n');
        if (lines.isEmpty()) {
            socket->disconnectFromHost();
            return;
        }
        const QList<QByteArray> requestLine = lines.constFirst().trimmed().split(' ');
        if (requestLine.size() != 3) {
            socket->disconnectFromHost();
            return;
        }

        AuthLoopbackRequest request;
        request.method = requestLine.at(0);
        request.path = QString::fromLatin1(requestLine.at(1));
        qint64 contentLength = 0;
        for (qsizetype index = 1; index < lines.size(); ++index) {
            const QByteArray line = lines.at(index).trimmed();
            const qsizetype colon = line.indexOf(':');
            if (colon <= 0)
                continue;
            const QByteArray name = line.left(colon).trimmed().toLower();
            const QByteArray value = line.mid(colon + 1).trimmed();
            request.headers.insert(name, value);
            if (name == QByteArray("content-length"))
                contentLength = value.toLongLong();
        }
        if (contentLength < 0 || contentLength > 256 * 1024) {
            socket->disconnectFromHost();
            return;
        }
        const qsizetype messageSize = headerEnd + 4 + static_cast<qsizetype>(contentLength);
        if (buffer.size() < messageSize)
            return;

        request.rawBody = buffer.mid(headerEnd + 4, static_cast<qsizetype>(contentLength));
        if (!request.rawBody.isEmpty()) {
            const QJsonDocument document = QJsonDocument::fromJson(request.rawBody);
            if (document.isObject())
                request.body = document.object();
        }
        m_buffers.remove(socket);
        m_requests.append(request);

        AuthLoopbackResponse response = m_handler
            ? m_handler(request)
            : AuthLoopbackResponse::error(404, QStringLiteral("not_found"),
                                          QStringLiteral("No loopback route"));
        const QPointer<QTcpSocket> guardedSocket(socket);
        QTimer::singleShot(response.delayMs, this, [guardedSocket, response] {
            if (guardedSocket)
                writeResponse(guardedSocket, response);
        });
    }

    static QByteArray reasonPhrase(int status)
    {
        switch (status) {
        case 200: return QByteArray("OK");
        case 201: return QByteArray("Created");
        case 400: return QByteArray("Bad Request");
        case 401: return QByteArray("Unauthorized");
        case 403: return QByteArray("Forbidden");
        case 404: return QByteArray("Not Found");
        case 409: return QByteArray("Conflict");
        case 410: return QByteArray("Gone");
        case 418: return QByteArray("I'm a teapot");
        case 429: return QByteArray("Too Many Requests");
        case 500: return QByteArray("Internal Server Error");
        case 503: return QByteArray("Service Unavailable");
        default: return QByteArray("Loopback Response");
        }
    }

    static void writeResponse(QTcpSocket *socket, const AuthLoopbackResponse &response)
    {
        if (socket->state() != QAbstractSocket::ConnectedState)
            return;
        QByteArray message = "HTTP/1.1 " + QByteArray::number(response.status) + ' '
            + reasonPhrase(response.status) + "\r\n";
        message += "Content-Type: " + response.contentType + "\r\n";
        message += "Content-Length: " + QByteArray::number(response.body.size()) + "\r\n";
        message += QByteArray("Cache-Control: no-store\r\nConnection: close\r\n");
        for (auto it = response.headers.constBegin(); it != response.headers.constEnd(); ++it)
            message += it.key() + ": " + it.value() + "\r\n";
        message += "\r\n" + response.body;
        socket->write(message);
        socket->flush();
        socket->disconnectFromHost();
    }

    QTcpServer m_server;
    Handler m_handler;
    QHash<QTcpSocket *, QByteArray> m_buffers;
    QList<AuthLoopbackRequest> m_requests;
};
