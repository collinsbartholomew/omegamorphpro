#pragma once

#include <QHash>
#include <QHostAddress>
#include <QJsonDocument>
#include <QJsonObject>
#include <QObject>
#include <QPointer>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>
#include <QUrl>

#include <functional>

struct LicenseMockResponse {
    int status = 200;
    QByteArray body = QByteArrayLiteral("{}");
    int delayMs = 0;
};

struct LicenseRecordedRequest {
    QString method;
    QString target;
    QString path;
    QHash<QString, QByteArray> headers;
    QByteArray body;
};

// Minimal HTTP/1.1 loopback peer. Every test uses an ephemeral LocalHost port;
// no external network, production credential, or third-party test service is
// involved.
class LicenseLoopbackApi final : public QObject
{
public:
    explicit LicenseLoopbackApi(QObject *parent = nullptr)
        : QObject(parent)
    {
        connect(&m_server, &QTcpServer::newConnection, this, [this] {
            while (QTcpSocket *socket = m_server.nextPendingConnection()) {
                socket->setParent(this);
                socket->setProperty("buffer", QByteArray());
                connect(socket, &QTcpSocket::readyRead, this,
                        [this, socket] { consume(socket); });
                connect(socket, &QTcpSocket::disconnected, this, [socket] {
                    socket->deleteLater();
                });
            }
        });
    }

    bool start()
    {
        return m_server.listen(QHostAddress::LocalHost, 0);
    }

    QString baseUrl() const
    {
        return QStringLiteral("http://127.0.0.1:%1").arg(m_server.serverPort());
    }

    QList<LicenseRecordedRequest> requestsFor(const QString &path) const
    {
        QList<LicenseRecordedRequest> result;
        for (const LicenseRecordedRequest &request : m_requests) {
            if (request.path == path)
                result.append(request);
        }
        return result;
    }

    std::function<LicenseMockResponse(const LicenseRecordedRequest &)> responder;

private:
    void consume(QTcpSocket *socket)
    {
        QByteArray buffer = socket->property("buffer").toByteArray();
        buffer.append(socket->readAll());
        const int headerEnd = buffer.indexOf("\r\n\r\n");
        if (headerEnd < 0) {
            if (buffer.size() > 64 * 1024) {
                socket->disconnectFromHost();
            } else {
                socket->setProperty("buffer", buffer);
            }
            return;
        }

        const QList<QByteArray> lines = buffer.left(headerEnd).split('\n');
        const QList<QByteArray> requestLine = lines.first().trimmed().split(' ');
        if (requestLine.size() != 3) {
            socket->disconnectFromHost();
            return;
        }
        LicenseRecordedRequest request;
        request.method = QString::fromLatin1(requestLine.at(0));
        request.target = QString::fromLatin1(requestLine.at(1));
        request.path = QUrl(request.target).path();
        for (qsizetype index = 1; index < lines.size(); ++index) {
            const QByteArray line = lines.at(index).trimmed();
            const qsizetype colon = line.indexOf(':');
            if (colon > 0) {
                request.headers.insert(QString::fromLatin1(line.left(colon)).toLower(),
                                       line.mid(colon + 1).trimmed());
            }
        }
        bool lengthOk = false;
        const int contentLength = request.headers.value(QStringLiteral("content-length"), "0")
                                      .toInt(&lengthOk);
        if (!lengthOk || contentLength < 0 || contentLength > 256 * 1024) {
            socket->disconnectFromHost();
            return;
        }
        if (buffer.size() < headerEnd + 4 + contentLength) {
            socket->setProperty("buffer", buffer);
            return;
        }
        request.body = buffer.mid(headerEnd + 4, contentLength);
        socket->setProperty("buffer", QByteArray());
        m_requests.append(request);

        const LicenseMockResponse response = responder ? responder(request)
                                                       : LicenseMockResponse{};
        QPointer<QTcpSocket> guard(socket);
        QTimer::singleShot(response.delayMs, this, [guard, response] {
            if (!guard)
                return;
            static const QHash<int, QByteArray> reasons = {
                {200, "OK"}, {201, "Created"}, {204, "No Content"},
                {400, "Bad Request"}, {401, "Unauthorized"}, {403, "Forbidden"},
                {404, "Not Found"}, {409, "Conflict"}, {429, "Too Many Requests"},
                {500, "Internal Server Error"},
            };
            const QByteArray raw = "HTTP/1.1 " + QByteArray::number(response.status) + " "
                                   + reasons.value(response.status, "Response")
                                   + "\r\nContent-Type: application/json\r\nContent-Length: "
                                   + QByteArray::number(response.body.size())
                                   + "\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                                   + response.body;
            guard->write(raw);
            guard->disconnectFromHost();
        });
    }

    QTcpServer m_server;
    QList<LicenseRecordedRequest> m_requests;
};

class LicenseControllerIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void activation_and_secret_lifecycle();
    void activation_secret_native_clipboard_lifecycle();
    void status_expiry_and_device_mismatch();
    void malformed_and_failure_redaction();
    void stale_results_and_shutdown();
};
