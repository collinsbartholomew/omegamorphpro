#pragma once

#include <QByteArray>
#include <QHash>
#include <QHostAddress>
#include <QList>
#include <QObject>
#include <QPair>
#include <QPointer>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>
#include <QUrl>

#include <functional>
#include <optional>

struct LoopbackResponse
{
    LoopbackResponse() = default;
    LoopbackResponse(int statusValue, const QByteArray &bodyValue)
        : status(statusValue)
        , body(bodyValue)
    {
    }

    int status = 200;
    QByteArray body = QByteArrayLiteral("{}");
    int delayMs = 0;
    QByteArray contentType = QByteArrayLiteral("application/json");
    QList<QPair<QByteArray, QByteArray>> extraHeaders;
    std::optional<qint64> declaredContentLength;
    bool omitContentLength = false;
    bool keepOpen = false;
};

struct RecordedApiRequest
{
    QString method;
    QString target;
    QString path;
    QHash<QString, QByteArray> headers;
    QByteArray body;
};

class LoopbackApi final : public QObject
{
public:
    explicit LoopbackApi(QObject *parent = nullptr)
        : QObject(parent)
    {
        connect(&m_server, &QTcpServer::newConnection, this, [this] {
            while (QTcpSocket *socket = m_server.nextPendingConnection()) {
                socket->setParent(this);
                socket->setProperty("buffer", QByteArray());
                connect(socket, &QTcpSocket::readyRead, this,
                        [this, socket] { consume(socket); });
                connect(socket, &QTcpSocket::disconnected, this, [this, socket] {
                    m_sockets.removeAll(socket);
                    socket->deleteLater();
                });
                m_sockets.append(socket);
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

    const QList<RecordedApiRequest> &requests() const
    {
        return m_requests;
    }

    QList<RecordedApiRequest> requestsFor(const QString &path) const
    {
        QList<RecordedApiRequest> matches;
        for (const RecordedApiRequest &request : m_requests) {
            if (request.path == path)
                matches.append(request);
        }
        return matches;
    }

    std::function<LoopbackResponse(const RecordedApiRequest &)> responder;

private:
    void consume(QTcpSocket *socket)
    {
        QByteArray buffer = socket->property("buffer").toByteArray();
        buffer.append(socket->readAll());
        const qsizetype headerEnd = buffer.indexOf("\r\n\r\n");
        if (headerEnd < 0) {
            if (buffer.size() > 64 * 1024) {
                socket->abort();
            } else {
                socket->setProperty("buffer", buffer);
            }
            return;
        }

        const QList<QByteArray> lines = buffer.left(headerEnd).split('\n');
        const QList<QByteArray> requestLine = lines.constFirst().trimmed().split(' ');
        if (requestLine.size() != 3) {
            socket->abort();
            return;
        }

        RecordedApiRequest request;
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
        const qint64 contentLength = request.headers.value(QStringLiteral("content-length"), "0")
                                         .toLongLong(&lengthOk);
        if (!lengthOk || contentLength < 0 || contentLength > 1024 * 1024) {
            socket->abort();
            return;
        }
        const qint64 requestSize = headerEnd + 4 + contentLength;
        if (buffer.size() < requestSize) {
            socket->setProperty("buffer", buffer);
            return;
        }
        request.body = buffer.mid(headerEnd + 4, contentLength);
        m_requests.append(request);
        socket->setProperty("buffer", QByteArray());

        const LoopbackResponse response = responder ? responder(request) : LoopbackResponse{};
        QPointer<QTcpSocket> guardedSocket(socket);
        QTimer::singleShot(response.delayMs, this, [guardedSocket, response] {
            if (!guardedSocket)
                return;
            static const QHash<int, QByteArray> reasons = {
                {200, "OK"}, {201, "Created"}, {204, "No Content"},
                {205, "Reset Content"}, {302, "Found"}, {400, "Bad Request"},
                {401, "Unauthorized"}, {402, "Payment Required"}, {403, "Forbidden"},
                {404, "Not Found"}, {409, "Conflict"}, {418, "I'm a Teapot"},
                {429, "Too Many Requests"}, {500, "Internal Server Error"},
                {503, "Service Unavailable"},
            };
            QByteArray raw = "HTTP/1.1 " + QByteArray::number(response.status) + " "
                             + reasons.value(response.status, "Response") + "\r\n";
            if (!response.contentType.isEmpty())
                raw += "Content-Type: " + response.contentType + "\r\n";
            if (!response.omitContentLength) {
                const qint64 length = response.declaredContentLength.value_or(response.body.size());
                raw += "Content-Length: " + QByteArray::number(length) + "\r\n";
            }
            for (const auto &[name, value] : response.extraHeaders)
                raw += name + ": " + value + "\r\n";
            raw += "Connection: close\r\n\r\n";
            raw += response.body;
            guardedSocket->write(raw);
            if (!response.keepOpen)
                guardedSocket->disconnectFromHost();
        });
    }

    QTcpServer m_server;
    QList<QTcpSocket *> m_sockets;
    QList<RecordedApiRequest> m_requests;
};

class ApiClientIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void restContracts_data();
    void restContracts();
    void configurationAndValidation();
    void authenticationIsRequiredOnlyForProtectedRoutes();
    void responseParsing_data();
    void responseParsing();
    void noContentIsTheOnlyEmptySuccess();
    void responseSizeLimits();
    void domainFailureIsNotReportedAsSuccess();
    void httpErrorMetadataAndRetryAfter_data();
    void httpErrorMetadataAndRetryAfter();
    void internalErrorsUseSafeLocalMessage();
    void redirectsAreRejected();
    void transportFailureIsSafe();
    void requestContextIsCapturedAtEnqueue();
    void refreshIsSingleFlightAndRetriesWithNewToken();
    void refreshFailureReleasesAllWaiters();
    void repeatedUnauthorizedDoesNotLoop();
    void sameTokenDoesNotResolveRefresh();
    void tokenChangeBeforeUnauthorizedRetriesWithoutRefresh();
    void cancellationFencesLateResponse();
    void cancelAllClearsRefreshWaiters();
    void staleCharacterResponseCannotBeatMutation();
    void staleOrderResponseCannotBeatCancellation();
    void secretsAreNotLogged();
    void timeoutAfterResponseHeadersIsTyped();
};
