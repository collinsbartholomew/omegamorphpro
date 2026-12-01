#include <QtTest/QtTest>
#include <QHostAddress>
#include <QSettings>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryFile>
#include <QUrlQuery>

#include "I18nManager.h"

class TranslationLoopback : public QObject
{
public:
    bool listen(quint16 port)
    {
        QObject::connect(&m_server, &QTcpServer::newConnection, this, [this]() {
            while (QTcpSocket *socket = m_server.nextPendingConnection()) {
                socket->setParent(this);
                socket->setProperty("buffer", QByteArray());
                QObject::connect(socket, &QTcpSocket::readyRead, this, [this, socket]() {
                    QByteArray buffer = socket->property("buffer").toByteArray();
                    buffer.append(socket->readAll());
                    const int end = buffer.indexOf("\r\n\r\n");
                    if (end < 0) {
                        socket->setProperty("buffer", buffer);
                        return;
                    }
                    const QList<QByteArray> firstLine = buffer.left(end).split('\n').first().trimmed().split(' ');
                    if (firstLine.size() >= 2)
                        targets.append(QString::fromLatin1(firstLine.at(1)));
                    const bool fail = requestsHandled++ < failuresBeforeSuccess;
                    const QByteArray body = fail ? QByteArrayLiteral("[]")
                                                 : QByteArrayLiteral("[[\"Hola\",\"Hello\"]]");
                    socket->write(fail ? "HTTP/1.1 500 Internal Server Error\r\n" : "HTTP/1.1 200 OK\r\n");
                    socket->write("Content-Type: application/json\r\nContent-Length: "
                                  + QByteArray::number(body.size()) + "\r\nConnection: close\r\n\r\n" + body);
                    socket->disconnectFromHost();
                });
            }
        });
        return m_server.listen(QHostAddress::LocalHost, port);
    }

    QStringList targets;
    int failuresBeforeSuccess = 0;

private:
    QTcpServer m_server;
    int requestsHandled = 0;
};

class I18nEndpointRemediationTest : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase()
    {
        QStandardPaths::setTestModeEnabled(true);
    }

    void configured_endpoint_obeys_build_time_policy()
    {
        const QUrl configured = I18nManager::configuredTranslationEndpoint();
        QVERIFY(I18nManager::isAllowedTranslationEndpoint(configured));
        QCOMPARE(configured.toString(), QStringLiteral(LIVEMORPH_TRANSLATE_ENDPOINT));

        QVERIFY(I18nManager::isAllowedTranslationEndpoint(
            QUrl(QStringLiteral("https://clients5.google.com/translate_a/t"), QUrl::StrictMode)));
        QVERIFY(I18nManager::isAllowedTranslationEndpoint(
            QUrl(QStringLiteral("https://translate.example.com/custom/path"), QUrl::StrictMode)));
        QVERIFY(I18nManager::isAllowedTranslationEndpoint(
            QUrl(QStringLiteral("http://127.0.0.1:8080/translate"), QUrl::StrictMode)));
        QVERIFY(I18nManager::isAllowedTranslationEndpoint(
            QUrl(QStringLiteral("http://[::1]:8080/translate"), QUrl::StrictMode)));

        const QStringList rejected = {
            QStringLiteral("http://translate.example.com/translate"),
            QStringLiteral("https://user:password@translate.example.com/translate"),
            QStringLiteral("https://translate.example.com/translate?key=secret"),
            QStringLiteral("https://translate.example.com/translate#secret"),
            QStringLiteral("file:///tmp/translate"),
            QStringLiteral("https://translate.example.com"),
            QStringLiteral("/translate"),
        };
        for (const QString &value : rejected)
            QVERIFY2(!I18nManager::isAllowedTranslationEndpoint(QUrl(value, QUrl::StrictMode)), qPrintable(value));
    }

    void loopback_translation_executes_without_external_network()
    {
        const QUrl endpoint = I18nManager::configuredTranslationEndpoint();
        if (endpoint.scheme() != QLatin1String("http")
            || (endpoint.host().compare(QLatin1String("127.0.0.1"), Qt::CaseInsensitive) != 0
                && endpoint.host().compare(QLatin1String("localhost"), Qt::CaseInsensitive) != 0)) {
            QSKIP("Configure LIVEMORPH_TRANSLATE_URL with a free 127.0.0.1 port to execute this loopback test");
        }
        const int port = endpoint.port();
        if (port <= 0)
            QSKIP("Loopback execution test requires an explicit non-privileged port");

        TranslationLoopback server;
        server.failuresBeforeSuccess = 1; // execute the retry/cursor path, not only the happy path
        QVERIFY2(server.listen(static_cast<quint16>(port)), "Configured loopback translation port is unavailable");

        QTemporaryFile catalog(QDir::tempPath() + QStringLiteral("/lm_i18n_endpoint_XXXXXX.ts"));
        QVERIFY(catalog.open());
        catalog.write(QByteArrayLiteral(
            "<?xml version=\"1.0\" encoding=\"utf-8\"?><TS version=\"2.1\">"
            "<context><name>EndpointCtx</name><message><source>Hello</source>"
            "<translation type=\"unfinished\"></translation></message></context></TS>"));
        catalog.flush();

        const QString appName = QStringLiteral("LiveMorphI18nEndpointTest");
        QSettings settings(appName, appName);
        settings.clear();
        settings.setValue(QStringLiteral("ui/language"), QStringLiteral("en"));
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppConfigLocation)
             + QStringLiteral("/translations")).removeRecursively();
        I18nManager manager(nullptr, appName, catalog.fileName());
        QCOMPARE(manager.catalogSize(), 1);
        manager.setLanguage(QStringLiteral("es"));
        QTRY_COMPARE_WITH_TIMEOUT(server.targets.size(), 2, 5000);
        QTRY_COMPARE_WITH_TIMEOUT(manager.language(), QStringLiteral("es"), 5000);
        QCOMPARE(QCoreApplication::translate("EndpointCtx", "Hello"), QStringLiteral("Hola"));

        const QUrl requestTarget(server.targets.last());
        QCOMPARE(requestTarget.path(), endpoint.path());
        const QUrlQuery query(requestTarget);
        QCOMPARE(query.queryItemValue(QStringLiteral("sl")), QStringLiteral("en"));
        QCOMPARE(query.queryItemValue(QStringLiteral("tl")), QStringLiteral("es"));
        QCOMPARE(query.allQueryItemValues(QStringLiteral("q")), QStringList{QStringLiteral("Hello")});
        manager.setLanguage(QStringLiteral("en"));
        settings.clear();
    }
};

QTEST_GUILESS_MAIN(I18nEndpointRemediationTest)
#include "i18n_endpoint_remediation.moc"
