// Hermetic non-English production-UI regression harness for OmegaMorph.
//
// Built and executed by ``tests/check_i18n_production.py`` (never by the app
// build system, so no production CMake file has to change).
//
// What this proves, end to end and without touching the network:
//
//   * the *real* production translation catalog (``i18n/omegamorph_en.ts``) is
//     embedded through the same Qt resource mechanism the application uses
//     (``qt_add_resources(... PREFIX "/i18n" ...)`` -> ``:/i18n/omegamorph_en.ts``)
//     and is byte-identical to the file in the repository,
//   * the *real* production translation manager (``apps/common/i18n/I18nManager``)
//     parses that catalog and requests exactly the catalog's source strings,
//   * a *real* production QML component (``qml/components/ErrorState.qml``)
//     renders the translated strings, in a non-English language,
//   * a stale (TTL-expired) cache still commits the language instantly while
//     exactly one background refresh repopulates it,
//   * a poisoned on-disk cache can only contribute plain text (tags are
//     stripped at the install choke point) and a structurally unusable cache
//     never commits a language,
//   * the translation arrives either from a hermetic on-disk cache or from a
//     hermetic loopback HTTP endpoint -- never from an external network.
//
// The harness never mutates the repository: the cache is written below the
// caller-provided scratch directory and the catalog is only read.

#include <QByteArray>
#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QHash>
#include <QHostAddress>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QSet>
#include <QStandardPaths>
#include <QStringList>
#include <QTextStream>
#include <QThread>
#include <QTimer>
#include <QTcpServer>
#include <QTcpSocket>
#include <QUrl>
#include <QUrlQuery>
#include <QXmlStreamReader>

#include "I18nManager.h"

namespace {

QTextStream &out()
{
    static QTextStream stream(stdout);
    return stream;
}

int g_checks = 0;
int g_failures = 0;

void check(bool ok, const QString &what, const QString &detail = QString())
{
    ++g_checks;
    out() << (ok ? "PASS " : "FAIL ") << what;
    if (!detail.isEmpty())
        out() << " | " << detail;
    out() << "\n";
    out().flush();
    if (!ok)
        ++g_failures;
}

void note(const QString &text)
{
    out() << "NOTE " << text << "\n";
    out().flush();
}

// Real Spanish renderings for the production strings the regression asserts on.
// Everything else gets a deterministic, obviously non-English placeholder so
// the whole catalog can be translated without inventing content.
QString spanishFor(const QString &source)
{
    static const QHash<QString, QString> known = {
        {QStringLiteral("Something went wrong"), QStringLiteral("Algo salió mal")},
        {QStringLiteral("Try again"), QStringLiteral("Reintentar")},
        {QStringLiteral("Busy"), QStringLiteral("Ocupado")},
    };
    const auto it = known.constFind(source);
    if (it != known.constEnd())
        return it.value();
    return QStringLiteral("[es] ") + source;
}

struct CatalogEntry
{
    QString context;
    QString source;
};

bool operator==(const CatalogEntry &left, const CatalogEntry &right)
{
    return left.context == right.context && left.source == right.source;
}

// Mirrors the production parser in apps/common/i18n/I18nManager.cpp so the
// harness can compare its own view of the catalog with the manager's.
QList<CatalogEntry> parseCatalog(const QByteArray &xml,
                                  QSet<QString> *uniqueSources,
                                  int *contextCount,
                                  int *messageCount)
{
    QList<CatalogEntry> entries;
    QSet<QString> seenPairs;
    QSet<QString> seenSources;
    QString currentContext;
    bool inNumerus = false;
    QString currentSource;
    int contexts = 0;
    int messages = 0;

    QXmlStreamReader reader(xml);
    while (!reader.atEnd()) {
        reader.readNext();
        if (!reader.isStartElement())
            continue;
        if (reader.name() == QLatin1String("name")) {
            currentContext = reader.readElementText();
            ++contexts;
        } else if (reader.name() == QLatin1String("message")) {
            inNumerus = reader.attributes().value(QLatin1String("numerus"))
                    == QLatin1String("yes");
            currentSource.clear();
            ++messages;
        } else if (reader.name() == QLatin1String("source") && !currentContext.isEmpty()) {
            currentSource = reader.readElementText();
            if (currentSource.isEmpty())
                continue;
            const QString pairKey = currentContext + QChar(0x1F) + currentSource;
            if (!seenPairs.contains(pairKey)) {
                seenPairs.insert(pairKey);
                entries.append({currentContext, currentSource});
            }
            if (!seenSources.contains(currentSource)) {
                seenSources.insert(currentSource);
                uniqueSources->insert(currentSource);
            }
        } else if (reader.name() == QLatin1String("comment") && inNumerus
                   && !currentContext.isEmpty()) {
            const QString plural = reader.readElementText();
            if (!plural.isEmpty() && plural != currentSource) {
                const QString pairKey = currentContext + QChar(0x1F) + plural;
                if (!seenPairs.contains(pairKey)) {
                    seenPairs.insert(pairKey);
                    entries.append({currentContext, plural});
                }
                if (!seenSources.contains(plural)) {
                    seenSources.insert(plural);
                    uniqueSources->insert(plural);
                }
            }
        }
    }
    if (contextCount)
        *contextCount = contexts;
    if (messageCount)
        *messageCount = messages;
    return entries;
}

// A minimal HTTP server that answers the production translation protocol
// (client=dict-chrome-ex&sl=en&tl=<lang>&q=<text>...) with one translated
// entry per requested text.  It binds the loopback interface only.
class LoopbackServer : public QObject
{
public:
    LoopbackServer(quint16 port, const QSet<QString> &knownSources,
                   QObject *parent = nullptr)
        : QObject(parent)
        , m_known(knownSources)
    {
        m_server = new QTcpServer(this);
        connect(m_server, &QTcpServer::newConnection, this,
                &LoopbackServer::onNewConnection);
        m_server->listen(QHostAddress::LocalHost, port);
    }

    bool isListening() const { return m_server->isListening(); }
    int requestCount() const { return m_requests; }
    int queryCount() const { return m_queries; }
    QSet<QString> received() const { return m_received; }
    QSet<QString> unknown() const { return m_unknown; }
    QStringList orderedReceived() const { return m_ordered; }

private:
    void onNewConnection()
    {
        QTcpSocket *socket = nullptr;
        while ((socket = m_server->nextPendingConnection()) != nullptr) {
            connect(socket, &QTcpSocket::readyRead, this,
                    [this, socket] { serve(socket); });
            connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
            serve(socket);
        }
    }

    void serve(QTcpSocket *socket)
    {
        QByteArray buffer = m_buffers.value(socket);
        buffer += socket->readAll();
        const int headerEnd = buffer.indexOf("\r\n\r\n");
        if (headerEnd < 0) {
            m_buffers.insert(socket, buffer);
            return;
        }
        const QByteArray requestLine = buffer.left(headerEnd).split('\n').first().trimmed();
        buffer.remove(0, headerEnd + 4);
        m_buffers.insert(socket, buffer);
        ++m_requests;

        const QList<QByteArray> parts = requestLine.split(' ');
        QUrl url;
        if (parts.size() >= 2)
            url = QUrl::fromEncoded(parts.at(1));
        const QUrlQuery query(url);
        const QList<QPair<QString, QString>> items = query.queryItems(QUrl::FullyDecoded);

        QJsonArray translations;
        for (const auto &item : items) {
            if (item.first != QLatin1String("q"))
                continue;
            const QString source = item.second;
            ++m_queries;
            m_received.insert(source);
            m_ordered.append(source);
            if (!m_known.contains(source))
                m_unknown.insert(source);
            QJsonArray pair;
            pair.append(spanishFor(source));
            pair.append(source);
            QJsonArray single;
            single.append(pair);
            translations.append(single);
        }

        const QByteArray body = QJsonDocument(translations).toJson(QJsonDocument::Compact);
        QByteArray response;
        response += "HTTP/1.1 200 OK\r\n";
        response += "Content-Type: application/json; charset=utf-8\r\n";
        response += "Content-Length: " + QByteArray::number(body.size()) + "\r\n";
        response += "Connection: close\r\n\r\n";
        response += body;
        socket->write(response);
        socket->flush();
        socket->disconnectFromHost();
    }

    QTcpServer *m_server = nullptr;
    QHash<QTcpSocket *, QByteArray> m_buffers;
    QSet<QString> m_known;
    QSet<QString> m_received;
    QSet<QString> m_unknown;
    QStringList m_ordered;
    int m_requests = 0;
    int m_queries = 0;
};

QObject *findTextItem(QObject *root, const QString &needle)
{
    if (!root)
        return nullptr;
    const QList<QObject *> children = root->findChildren<QObject *>();
    for (QObject *child : children) {
        if (child->metaObject()->className() != QLatin1String("QQuickText"))
            continue;
        if (child->property("text").toString() == needle)
            return child;
    }
    return nullptr;
}

QString textOf(QObject *item)
{
    return item ? item->property("text").toString() : QString();
}

// Pump the event loop until the QML text item reaches the expected value.
bool waitForText(QObject *item, const QString &expected, int timeoutMs = 8000)
{
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < timeoutMs) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
        if (textOf(item) == expected)
            return true;
        QThread::msleep(5);
    }
    return textOf(item) == expected;
}

// Pump the event loop until the manager is no longer translating (used to wait
// for a background cache refresh to finish).
bool waitForNotTranslating(I18nManager *mgr, int timeoutMs = 60000)
{
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < timeoutMs) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
        if (!mgr->isTranslating())
            return true;
        QThread::msleep(5);
    }
    return !mgr->isTranslating();
}

QJsonObject buildCacheJson(const QList<CatalogEntry> &entries)
{
    QJsonObject contexts;
    for (const CatalogEntry &entry : entries) {
        QJsonObject context = contexts.value(entry.context).toObject();
        context.insert(entry.source, spanishFor(entry.source));
        contexts.insert(entry.context, context);
    }
    return contexts;
}

bool writeJsonFile(const QString &path, const QJsonObject &json)
{
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate))
        return false;
    const QByteArray payload = QJsonDocument(json).toJson(QJsonDocument::Compact);
    return file.write(payload) == payload.size();
}

} // namespace

int main(int argc, char **argv)
{
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorph"));
    QCoreApplication::setApplicationName(QStringLiteral("OmegaMorph"));

    if (argc < 2) {
        out() << "FAIL harness requires the app root as first argument\n";
        out().flush();
        return 2;
    }
    const QString appRoot = QString::fromLocal8Bit(argv[1]);
    const QString importRoot = argc > 2 ? QString::fromLocal8Bit(argv[2])
                                        : appRoot + QStringLiteral("/qml");
    const QString catalogPath = appRoot + QStringLiteral("/i18n/omegamorph_en.ts");
    const QString componentPath = appRoot + QStringLiteral("/qml/components/ErrorState.qml");

    // -- provenance ---------------------------------------------------------
#ifdef OMEGAMORPH_I18N_MANAGER_SOURCE
    {
        const QString managerSource = QStringLiteral(OMEGAMORPH_I18N_MANAGER_SOURCE);
        QFile file(managerSource);
        const bool readable = file.open(QIODevice::ReadOnly | QIODevice::Text);
        const QByteArray text = readable ? file.readAll() : QByteArray();
        const QString headerSource = managerSource.left(
                managerSource.lastIndexOf(QLatin1Char('/')))
                + QStringLiteral("/I18nManager.h");
        QFile header(headerSource);
        const bool headerReadable = header.open(QIODevice::ReadOnly | QIODevice::Text);
        const QByteArray headerText = headerReadable ? header.readAll() : QByteArray();
        check(readable && text.contains("LIVEMORPH_TRANSLATE_ENDPOINT")
                  && text.contains("I18nManager::I18nManager")
                  && headerReadable && headerText.contains("class I18nManager"),
              "PROVENANCE production I18nManager source is compiled in",
              managerSource);
    }
#else
    check(false, "PROVENANCE production I18nManager source is compiled in",
          "OMEGAMORPH_I18N_MANAGER_SOURCE was not defined");
#endif

    // -- the real embedded catalog ------------------------------------------
    QFile embedded(QStringLiteral(":/i18n/omegamorph_en.ts"));
    const bool embeddedReadable = embedded.open(QIODevice::ReadOnly);
    const QByteArray embeddedBytes = embeddedReadable ? embedded.readAll() : QByteArray();
    check(embeddedReadable && !embeddedBytes.isEmpty(),
          "CATALOG-EMBEDDED :/i18n/omegamorph_en.ts is embedded in the test binary",
          QString::number(embeddedBytes.size()) + " bytes");

    QFile onDisk(catalogPath);
    const bool diskReadable = onDisk.open(QIODevice::ReadOnly);
    const QByteArray diskBytes = diskReadable ? onDisk.readAll() : QByteArray();
    check(diskReadable && embeddedBytes == diskBytes,
          "CATALOG-IDENTICAL embedded catalog is byte-identical to "
          "i18n/omegamorph_en.ts",
          catalogPath);

    QSet<QString> uniqueSources;
    int contextCount = 0;
    int messageCount = 0;
    const QList<CatalogEntry> catalog =
            parseCatalog(embeddedBytes, &uniqueSources, &contextCount, &messageCount);
    check(messageCount > 0 && contextCount > 0 && !uniqueSources.isEmpty(),
          "CATALOG-PARSED embedded catalog parses into contexts/messages",
          QStringLiteral("contexts=%1 messages=%2 uniqueSources=%3")
                  .arg(contextCount).arg(messageCount).arg(uniqueSources.size()));

    // -- the production manager ---------------------------------------------
    const QUrl endpoint = I18nManager::configuredTranslationEndpoint();
    const QHostAddress endpointAddress(endpoint.host());
    const bool loopback = endpoint.scheme() == QLatin1String("http")
            && (endpoint.host() == QLatin1String("localhost")
                || (!endpointAddress.isNull() && endpointAddress.isLoopback()));
    check(loopback, "ENDPOINT-LOOPBACK translation endpoint is the hermetic "
                    "loopback server", endpoint.toString());

    QQmlEngine engine;
    engine.addImportPath(importRoot);

    // The module definition used by the engine must be the production one.
    {
        QFile productionDir(appRoot + QStringLiteral("/qml/qmldir"));
        QFile moduleDir(importRoot + QStringLiteral("/OmegaMorph/qmldir"));
        const bool a = productionDir.open(QIODevice::ReadOnly);
        const bool b = moduleDir.open(QIODevice::ReadOnly);
        const QByteArray productionBytes = a ? productionDir.readAll() : QByteArray();
        const QByteArray moduleBytes = b ? moduleDir.readAll() : QByteArray();
        check(a && b && productionBytes == moduleBytes,
              "MODULE-DEFINITION the engine uses the production qml/qmldir "
              "module definition",
              importRoot + QStringLiteral("/OmegaMorph/qmldir"));
    }

    I18nManager *manager = new I18nManager(&engine, QStringLiteral("OmegaMorph"),
                                           QStringLiteral(":/i18n/omegamorph_en.ts"));
    check(manager->catalogSize() == catalog.size(),
          "MANAGER-CATALOG-SIZE production manager parsed the embedded catalog",
          QStringLiteral("manager=%1 harness=%2").arg(manager->catalogSize())
                  .arg(catalog.size()));

    // -- the production QML component ---------------------------------------
    QQmlComponent component(&engine, QUrl::fromLocalFile(componentPath));
    QObject *root = nullptr;
    if (component.isError()) {
        check(false, "COMPONENT-LOADED production QML component loads",
              component.errorString().trimmed());
    } else {
        root = component.create();
        check(root != nullptr, "COMPONENT-LOADED production QML component loads",
              componentPath);
    }
    if (!root)
        return 1;

    QObject *titleItem = findTextItem(root, QStringLiteral("Something went wrong"));
    QObject *retryItem = findTextItem(root, QStringLiteral("Try again"));
    check(titleItem != nullptr && retryItem != nullptr,
          "BASELINE-ENGLISH production component renders its English source "
          "strings",
          QStringLiteral("title=%1 retry=%2")
                  .arg(textOf(titleItem), textOf(retryItem)));

    const bool catalogCoversTitle =
            catalog.contains(CatalogEntry{QStringLiteral("ErrorState"),
                                          QStringLiteral("Something went wrong")});
    const bool catalogCoversRetry =
            catalog.contains(CatalogEntry{QStringLiteral("ErrorState"),
                                          QStringLiteral("Try again")});
    check(catalogCoversTitle && catalogCoversRetry,
          "CATALOG-COVERS-UI the embedded catalog contains the production UI "
          "strings under their QML context",
          QStringLiteral("context=ErrorState"));

    // -- scenario A: hermetic cache, no network ------------------------------
    const QString configRoot =
            QStandardPaths::writableLocation(QStandardPaths::AppConfigLocation);
    const QString cachePath = configRoot + QStringLiteral("/translations/es.json");
    note(QStringLiteral("cache path: %1").arg(cachePath));

    QJsonObject cacheJson = buildCacheJson(catalog);
    // Decoy: the same source text under a context the UI must never use.
    QJsonObject decoyContext;
    decoyContext.insert(QStringLiteral("Something went wrong"),
                        QStringLiteral("Decoy context must not be used"));
    cacheJson.insert(QStringLiteral("DecoyContext"), decoyContext);
    check(writeJsonFile(cachePath, cacheJson),
          "CACHE-WRITTEN hermetic translation cache is written",
          cachePath);

    manager->setLanguage(QStringLiteral("es"));
    const bool titleTranslated = waitForText(titleItem, QStringLiteral("Algo salió mal"));
    const bool retryTranslated = waitForText(retryItem, QStringLiteral("Reintentar"));
    check(manager->language() == QLatin1String("es") && !manager->isTranslating(),
          "CACHE-STATE manager committed the non-English language from the cache",
          QStringLiteral("language=%1 translating=%2")
                  .arg(manager->language()).arg(manager->isTranslating() ? "yes" : "no"));
    check(titleTranslated && retryTranslated,
          "CACHE-RENDER production UI renders the translated (non-English) strings",
          QStringLiteral("title='%1' retry='%2'")
                  .arg(textOf(titleItem), textOf(retryItem)));
    check(textOf(titleItem) != QLatin1String("Decoy context must not be used"),
          "CACHE-CONTEXT the translation was resolved through the production "
          "QML context");

    // -- scenario B: hermetic loopback translation endpoint ------------------
    QFile::remove(cachePath);
    manager->setLanguage(QStringLiteral("en"));
    waitForText(titleItem, QStringLiteral("Something went wrong"));
    check(textOf(titleItem) == QLatin1String("Something went wrong"),
          "RESET-ENGLISH switching back to English restores the source strings",
          textOf(titleItem));

    const quint16 port = static_cast<quint16>(endpoint.port());
    LoopbackServer server(port, uniqueSources);
    check(server.isListening(), "LOOPBACK-LISTEN hermetic translation server is "
                                "listening on loopback",
          QStringLiteral("%1:%2").arg(endpoint.host()).arg(port));
    QElapsedTimer networkTimer;
    networkTimer.start();

    QEventLoop loop;
    QObject::connect(manager, &I18nManager::isTranslatingChanged, &loop, [&] {
        if (!manager->isTranslating() && manager->language() == QLatin1String("es"))
            loop.quit();
    });
    QTimer::singleShot(0, &loop, [&] { manager->setLanguage(QStringLiteral("es")); });
    QTimer::singleShot(180000, &loop, &QEventLoop::quit);
    loop.exec();
    note(QStringLiteral("network phase finished after %1 ms, requests=%2")
                 .arg(networkTimer.elapsed()).arg(server.requestCount()));

    check(!manager->isTranslating() && manager->language() == QLatin1String("es"),
          "NETWORK-STATE the non-English language was committed after the "
          "loopback translation finished",
          QStringLiteral("language=%1 translating=%2")
                  .arg(manager->language()).arg(manager->isTranslating() ? "yes" : "no"));
    check(server.requestCount() > 0,
          "NETWORK-REQUEST the production manager talked to the hermetic "
          "loopback endpoint",
          QStringLiteral("requests=%1 queries=%2").arg(server.requestCount())
                  .arg(server.queryCount()));
    check(server.unknown().isEmpty(),
          "NETWORK-CATALOG-SOURCES every requested text is a source string of "
          "the embedded catalog",
          server.unknown().isEmpty()
                  ? QStringLiteral("%1 unique texts").arg(server.received().size())
                  : QStringLiteral("unknown=%1").arg(server.unknown().size()));
    check(server.received() == uniqueSources,
          "NETWORK-CATALOG-COMPLETE the loopback endpoint received exactly the "
          "catalog's source strings",
          QStringLiteral("received=%1 catalog=%2").arg(server.received().size())
                  .arg(uniqueSources.size()));

    const bool networkTitle = waitForText(titleItem, QStringLiteral("Algo salió mal"));
    const bool networkRetry = waitForText(retryItem, QStringLiteral("Reintentar"));
    check(networkTitle && networkRetry,
          "NETWORK-RENDER production UI renders the translated (non-English) "
          "strings that came from the loopback response",
          QStringLiteral("title='%1' retry='%2'")
                  .arg(textOf(titleItem), textOf(retryItem)));

    QFile writtenCache(cachePath);
    const bool cacheWritten = writtenCache.open(QIODevice::ReadOnly);
    QJsonObject writtenJson;
    if (cacheWritten) {
        const QJsonDocument doc = QJsonDocument::fromJson(writtenCache.readAll());
        writtenJson = doc.object();
    }
    const QString persisted = writtenJson.value(QStringLiteral("ErrorState")).toObject()
            .value(QStringLiteral("Something went wrong")).toString();
    check(cacheWritten && persisted == QStringLiteral("Algo salió mal"),
          "CACHE-WRITTEN-BY-PRODUCTION the loopback translation was persisted to "
          "the hermetic cache",
          QStringLiteral("path=%1 open=%2 error=%3 size=%4 contexts=%5 value='%6'")
                  .arg(cachePath)
                  .arg(cacheWritten ? "yes" : "no")
                  .arg(writtenCache.errorString())
                  .arg(writtenCache.size())
                  .arg(writtenJson.size())
                  .arg(persisted));

    // -- scenario C: the written cache reloads without any network traffic ----
    delete manager;
    engine.retranslate();
    waitForText(titleItem, QStringLiteral("Something went wrong"));
    check(textOf(titleItem) == QLatin1String("Something went wrong"),
          "TRANSLATOR-REMOVED removing the manager removes the translation",
          textOf(titleItem));

    I18nManager *reloaded = new I18nManager(&engine, QStringLiteral("OmegaMorph"),
                                             QStringLiteral(":/i18n/omegamorph_en.ts"));
    const int requestsBefore = server.requestCount();
    reloaded->setLanguage(QStringLiteral("es"));
    const bool reloadTitle = waitForText(titleItem, QStringLiteral("Algo salió mal"));
    const bool reloadRetry = waitForText(retryItem, QStringLiteral("Reintentar"));
    check(reloadTitle && reloadRetry,
          "CACHE-RELOAD-RENDER a fresh manager renders the translated strings "
          "from the persisted cache",
          QStringLiteral("title='%1' retry='%2'")
                  .arg(textOf(titleItem), textOf(retryItem)));
    check(server.requestCount() == requestsBefore,
          "CACHE-RELOAD-NO-NETWORK reloading the cache performed no network "
          "request",
          QStringLiteral("requests before=%1 after=%2")
                  .arg(requestsBefore).arg(server.requestCount()));
    delete reloaded;

    // -- scenario D: a stale cache installs instantly and refreshes -------------
    // A cache older than the TTL must be used immediately (the UI never blocks
    // on the network) while exactly one background refresh repopulates it.
    {
        QFile aged(cachePath);
        const QDateTime thirtyDaysAgo =
                QDateTime::currentDateTime().addDays(-30);
        const bool opened = aged.open(QIODevice::ReadOnly);
        check(opened && aged.setFileTime(thirtyDaysAgo,
                                         QFileDevice::FileModificationTime),
              "STALE-CACHE-AGED the on-disk cache was aged beyond the TTL",
              cachePath);
        aged.close();

        I18nManager *stale = new I18nManager(&engine,
                                             QStringLiteral("OmegaMorph"),
                                             QStringLiteral(":/i18n/omegamorph_en.ts"));
        const int requestsBeforeRefresh = server.requestCount();
        stale->setLanguage(QStringLiteral("es"));
        // Committed synchronously from the stale cache, translation in flight.
        check(stale->language() == QLatin1String("es") && stale->isTranslating(),
              "STALE-CACHE-STALE-FALLBACK the stale cache commits the language "
              "immediately and starts a background refresh",
              QStringLiteral("language=%1 translating=%2")
                      .arg(stale->language())
                      .arg(stale->isTranslating() ? "yes" : "no"));
        const bool staleTitle = waitForText(titleItem, QStringLiteral("Algo salió mal"));
        const bool staleRetry = waitForText(retryItem, QStringLiteral("Reintentar"));
        check(staleTitle && staleRetry,
              "STALE-CACHE-RENDER the UI renders from the stale cache while the "
              "refresh is still running",
              QStringLiteral("title='%1' retry='%2'")
                      .arg(textOf(titleItem), textOf(retryItem)));
        const bool refreshed = waitForNotTranslating(stale);
        check(refreshed && stale->language() == QLatin1String("es"),
              "STALE-CACHE-REFRESHED the background refresh finished and the "
              "language stayed committed",
              QStringLiteral("language=%1 translating=%2")
                      .arg(stale->language())
                      .arg(stale->isTranslating() ? "yes" : "no"));
        check(server.requestCount() > requestsBeforeRefresh,
              "STALE-CACHE-REFRESH-REQUESTS the stale cache triggered a "
              "background translation over the loopback endpoint",
              QStringLiteral("requests before=%1 after=%2")
                      .arg(requestsBeforeRefresh).arg(server.requestCount()));
        // The refresh rewrote the cache, so its modification time is fresh.
        QFileInfo agedInfo(cachePath);
        check(agedInfo.exists()
                      && agedInfo.lastModified().daysTo(
                             QDateTime::currentDateTime()) <= 0,
              "STALE-CACHE-REWRITTEN the refresh persisted a fresh cache",
              cachePath);
        delete stale;
        engine.retranslate();
        waitForText(titleItem, QStringLiteral("Something went wrong"));
    }

    // -- scenario E: a poisoned cache cannot inject markup ----------------------
    // A hostile on-disk cache (or endpoint response) may only contribute plain
    // text: every installed value is stripped of tags at the install choke
    // point, so a tracking pixel can never reach the QML Text renderer.
    {
        QJsonObject poisoned = buildCacheJson(catalog);
        QJsonObject poisonedContext = poisoned.value(QStringLiteral("ErrorState"))
                                              .toObject();
        poisonedContext.insert(QStringLiteral("Something went wrong"),
                               QStringLiteral("<img src=\"https://tracker.example/p.gif\">Algo salió mal"));
        poisoned.insert(QStringLiteral("ErrorState"), poisonedContext);
        check(writeJsonFile(cachePath, poisoned),
              "CACHE-POISONED-WRITTEN a cache carrying markup in a translation "
              "value was written",
              cachePath);

        I18nManager *poisonedManager = new I18nManager(
                &engine, QStringLiteral("OmegaMorph"),
                QStringLiteral(":/i18n/omegamorph_en.ts"));
        poisonedManager->setLanguage(QStringLiteral("es"));
        const bool poisonTitle = waitForText(titleItem, QStringLiteral("Algo salió mal"));
        check(poisonTitle,
              "CACHE-CONTAINMENT the poisoned translation rendered as plain "
              "text (tags stripped, no markup injection)",
              QStringLiteral("title='%1'").arg(textOf(titleItem)));
        delete poisonedManager;
        engine.retranslate();
        waitForText(titleItem, QStringLiteral("Something went wrong"));
    }

    // -- scenario F: a structurally unusable cache is refused --------------------
    // A cache whose values are not strings (or that carries no usable
    // translation at all) must not commit a language, otherwise the UI would
    // switch with every string still falling back to English.
    {
        QJsonObject unusable;
        QJsonObject brokenContext;
        brokenContext.insert(QStringLiteral("Something went wrong"), 42);
        unusable.insert(QStringLiteral("ErrorState"), brokenContext);
        check(writeJsonFile(cachePath, unusable),
              "CACHE-UNUSABLE-WRITTEN a cache with non-string values was "
              "written",
              cachePath);

        I18nManager *rejecting = new I18nManager(
                &engine, QStringLiteral("OmegaMorph"),
                QStringLiteral(":/i18n/omegamorph_en.ts"));
        rejecting->setLanguage(QStringLiteral("es"));
        check(rejecting->language() == QLatin1String("en")
                      && rejecting->isTranslating(),
              "CACHE-UNUSABLE-REJECTED the unusable cache did not commit the "
              "language; the manager fell back to an online translation",
              QStringLiteral("language=%1 translating=%2")
                      .arg(rejecting->language())
                      .arg(rejecting->isTranslating() ? "yes" : "no"));
        const bool recovered = waitForNotTranslating(rejecting);
        check(recovered && rejecting->language() == QLatin1String("es"),
              "CACHE-UNUSABLE-RECOVERED the online translation committed the "
              "language after the unusable cache was refused",
              QStringLiteral("language=%1 translating=%2")
                      .arg(rejecting->language())
                      .arg(rejecting->isTranslating() ? "yes" : "no"));
        delete rejecting;
        engine.retranslate();
        waitForText(titleItem, QStringLiteral("Something went wrong"));
    }

    out() << QStringLiteral("SUMMARY checks=%1 failures=%2").arg(g_checks).arg(g_failures)
          << "\n";
    out().flush();
    return g_failures == 0 ? 0 : 1;
}
