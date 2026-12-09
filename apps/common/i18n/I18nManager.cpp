#include "I18nManager.h"

#include <QCoreApplication>
#include <QStandardPaths>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSaveFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>
#include <QXmlStreamReader>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QSet>
#include <QUrl>
#include <QUrlQuery>
#include <QSettings>
#include <QLocale>
#include <QQmlEngine>
#include <QTimer>
#include <QCryptographicHash>
#include <QDateTime>
#include <QRegularExpression>
#include <QHostAddress>

#ifndef LIVEMORPH_TRANSLATE_ENDPOINT
#define LIVEMORPH_TRANSLATE_ENDPOINT "https://clients5.google.com/translate_a/t"
#endif

static const QStringList kLanguages = {
    QStringLiteral("en"), QStringLiteral("es"), QStringLiteral("fr"),
    QStringLiteral("de"), QStringLiteral("pt"), QStringLiteral("it"),
    QStringLiteral("nl"), QStringLiteral("pl"), QStringLiteral("sv"),
    QStringLiteral("tr"), QStringLiteral("ru"), QStringLiteral("uk"),
    QStringLiteral("ar"), QStringLiteral("hi"), QStringLiteral("id"),
    QStringLiteral("vi"), QStringLiteral("th"), QStringLiteral("zh"),
    QStringLiteral("ja"), QStringLiteral("ko"),
};

// The translate_a/t endpoint returns one entry per q= item, but the nesting
// differs by client (dict-chrome-ex: [["Hola","Hello",...]], gtx:
// [[["Hola","Hello",...]],...]). Return the first string found at any depth so
// the translated text is extracted regardless of the wire shape.
static QString firstStringDeep(const QJsonValue &v, int depth = 0)
{
    if (v.isString())
        return v.toString();
    if (v.isArray() && depth < 4) {
        const QJsonArray a = v.toArray();
        for (int i = 0; i < a.size(); ++i) {
            const QString s = firstStringDeep(a[i], depth + 1);
            if (!s.isEmpty())
                return s;
        }
    }
    return {};
}

static int translationQueryCost(const QString &text)
{
    // "q=" plus the percent-encoded value. Counting the encoded value keeps
    // every batch inside the endpoint's URL budget.
    return QUrl::toPercentEncoding(text).size() + 3;
}

static int translationBatchCount(const QStringList &texts, int maximumItems, int maximumBytes)
{
    // Mirror pumpNextBatch() exactly: a batch is limited by both item count
    // and encoded-query bytes. Adding the independent byte/item estimates is
    // not sufficient for greedy packing and can undercount the real batches.
    int batches = 0;
    int items = 0;
    int bytes = 0;
    for (const QString &text : texts) {
        const int cost = translationQueryCost(text);
        if (items > 0 && (items >= maximumItems
                          || bytes + cost > maximumBytes)) {
            ++batches;
            items = 0;
            bytes = 0;
        }
        ++items;
        bytes += cost;
    }
    if (items > 0)
        ++batches;
    return batches;
}

static bool isUsableTranslationCache(const QJsonObject &json)
{
    bool hasTranslation = false;
    for (auto contextIt = json.constBegin(); contextIt != json.constEnd(); ++contextIt) {
        if (!contextIt.value().isObject())
            return false;
        const QJsonObject context = contextIt.value().toObject();
        for (auto sourceIt = context.constBegin(); sourceIt != context.constEnd(); ++sourceIt) {
            if (!sourceIt.value().isString())
                return false;
            if (!sourceIt.value().toString().isEmpty())
                hasTranslation = true;
        }
    }
    return hasTranslation;
}

I18nManager::I18nManager(QQmlEngine *engine,
                         const QString &appName,
                         const QString &catalogResource,
                         QObject *parent)
    : QObject(parent)
    , m_engine(engine)
    , m_appName(appName)
    , m_catalogResource(catalogResource)
    , m_language(QStringLiteral("en"))
{
    m_nam = new QNetworkAccessManager(this);

    parseCatalog();

    QSettings s(m_appName, m_appName);
    const QString saved = s.value(QStringLiteral("ui/language")).toString();
    const QString initial = saved.isEmpty()
                                ? QLocale::system().name().left(2)
                                : saved;
    const QString lang = initial.isEmpty() ? QStringLiteral("en") : initial;

    QTimer::singleShot(0, this, [this, lang]() {
        // A caller may select a language while the QML tree is being created,
        // before this zero-delay startup action runs. In that case the explicit
        // selection wins and the captured startup preference is ignored.
        if (!m_initialLanguagePending)
            return;
        m_initialLanguagePending = false;
        setLanguage(lang);
    });
}

QStringList I18nManager::availableLanguages() const { return kLanguages; }

I18nManager::~I18nManager()
{
    // The translator is a child object and dies with this manager. Leaving it
    // installed would leave QCoreApplication's translator list holding a
    // dangling pointer: every later tr()/qsTr() call would dereference freed
    // memory. Uninstall first; QObject destruction then deletes the child.
    if (m_translator)
        QCoreApplication::removeTranslator(m_translator);
}

bool I18nManager::isAllowedTranslationEndpoint(const QUrl &url)
{
    if (!url.isValid() || url.isRelative() || url.host().isEmpty()
        || !url.userInfo().isEmpty() || url.hasQuery() || url.hasFragment()
        || url.path().isEmpty() || !url.path().startsWith(QLatin1Char('/'))
        || url.toString(QUrl::FullyEncoded).size() > 2048)
        return false;
    const QString scheme = url.scheme().toLower();
    if (scheme == QLatin1String("https"))
        return true;
    if (scheme != QLatin1String("http"))
        return false;
    const QString host = url.host();
    const QHostAddress address(host);
    return host.compare(QLatin1String("localhost"), Qt::CaseInsensitive) == 0
        || (!address.isNull() && address.isLoopback());
}

QUrl I18nManager::configuredTranslationEndpoint()
{
    static const QUrl endpoint = []() {
        const QUrl configured(QStringLiteral(LIVEMORPH_TRANSLATE_ENDPOINT), QUrl::StrictMode);
        if (isAllowedTranslationEndpoint(configured))
            return configured;
        // Do not log the injected value: a downstream build may have ignored
        // the no-credentials/no-query rule and embedded a secret in it.
        qWarning() << "I18nManager: invalid build-time translation endpoint; using secure default";
        return QUrl(QStringLiteral("https://clients5.google.com/translate_a/t"));
    }();
    return endpoint;
}

QString I18nManager::languageDisplayName(const QString &code) const
{
    const QString c = code.trimmed().toLower();
    const QLocale loc(c);
    const QString native = loc.nativeLanguageName();
    if (native.isEmpty())
        return c.toUpper();
    QString label = native;
    if (!label.isEmpty())
        label[0] = label[0].toUpper();
    return label + QStringLiteral(" (") + c.toUpper() + QLatin1Char(')');
}

void I18nManager::setLanguage(const QString &lang)
{
    m_initialLanguagePending = false;
    QString code = lang.trimmed().toLower();
    // Normalize locale tags ("pt-BR", "zh_CN", "en-US") to the bare 2-letter code.
    if (code.contains(QLatin1Char('_')) || code.contains(QLatin1Char('-')))
        code = code.left(2);
    if (code.isEmpty())
        code = QLatin1String("en");
    // Validate against the known language list — the code builds a cache file
    // path, so an unvalidated value from the config file would be path traversal.
    if (!availableLanguages().contains(code))
        code = QLatin1String("en");

    // Re-selecting the target that is already downloading is a no-op. This
    // avoids restarting the same network job while it is still in flight.
    if (m_isTranslating && m_pendingLang == code)
        return;

    // Re-selecting the language already displayed is normally a no-op. If a
    // different target is still being downloaded, however, this selection is
    // an explicit request to stay on the displayed language and must cancel
    // that pending job (for example, English while Spanish is downloading).
    if (code == m_language) {
        if (m_isTranslating && m_pendingLang != code)
            abortPendingTranslation();
        return;
    }

    // Abort any in-flight translation batch: a stale reply must never
    // overwrite the language the user just switched to.
    abortPendingTranslation();

    if (code == QLatin1String("en")) {
        if (m_translator) {
            QCoreApplication::removeTranslator(m_translator);
            delete m_translator;
            m_translator = nullptr;
        }
        m_language = code;
        QSettings s(m_appName, m_appName);
        s.setValue(QStringLiteral("ui/language"), m_language);
        if (m_engine) m_engine->retranslate();
        emit languageChanged();
        return;
    }

    bool refreshRequired = false;
    if (loadAndMaybeRefresh(code, &refreshRequired)) {
        // Commit the language only when a translator was actually installed —
        // otherwise a corrupt cache would set m_language with an English UI.
        m_language = code;
        QSettings s(m_appName, m_appName);
        s.setValue(QStringLiteral("ui/language"), m_language);
        // A stale cache is usable immediately, but still gets one background
        // refresh. Starting it here keeps exactly one translation job active.
        if (refreshRequired)
            startTranslation(code);
        if (m_engine) m_engine->retranslate();
        emit languageChanged();
        return;
    }

    startTranslation(code);
}

void I18nManager::parseCatalog()
{
    QFile file(m_catalogResource);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return;

    QXmlStreamReader xml(&file);
    QString currentContext;
    // Dedup catalog entries by (context, source): the SAME source string in two
    // components lives in two contexts and BOTH must be translated — deduping
    // by source alone silently dropped all but the first context, leaving the
    // other components stuck in English after a language switch.
    QSet<QString> seenPairs;
    QSet<QString> seenSources; // translation-request list stays source-unique
    bool inNumerus = false;
    QString currentSource;

    while (!xml.atEnd()) {
        xml.readNext();
        if (!xml.isStartElement())
            continue;
        if (xml.name() == QLatin1String("name")) {
            currentContext = xml.readElementText();
        } else if (xml.name() == QLatin1String("message")) {
            inNumerus = xml.attributes().value(QLatin1String("numerus")) == QLatin1String("yes");
            currentSource.clear();
        } else if (xml.name() == QLatin1String("source") && !currentContext.isEmpty()) {
            // Source text is an exact lookup key. Leading/trailing whitespace
            // is significant to QML (for example, " employees"), so preserve it
            // instead of trimming it into a key that can never be translated.
            currentSource = xml.readElementText();
            if (currentSource.isEmpty())
                continue;
            const QString pairKey = currentContext + QChar(0x1F) + currentSource;
            // QSet::insert returns an iterator in Qt6 — test contains() first.
            if (!seenPairs.contains(pairKey)) {
                seenPairs.insert(pairKey);
                m_catalog.append({currentContext, currentSource});
            }
            if (!seenSources.contains(currentSource)) {
                seenSources.insert(currentSource);
                m_uniqueSources.append(currentSource);
            }
        } else if (xml.name() == QLatin1String("comment") && inNumerus && !currentContext.isEmpty()) {
            // Plural source (qsTr("singular", "plural", n)): translate it too so
            // JsonTranslator can pick the plural form at lookup time.
            const QString plural = xml.readElementText();
            if (!plural.isEmpty() && plural != currentSource) {
                const QString pairKey = currentContext + QChar(0x1F) + plural;
                if (!seenPairs.contains(pairKey)) {
                    seenPairs.insert(pairKey);
                    m_catalog.append({currentContext, plural});
                }
                if (!seenSources.contains(plural)) {
                    seenSources.insert(plural);
                    m_uniqueSources.append(plural);
                }
            }
        }
    }
}

QString I18nManager::cachePath(const QString &lang) const
{
    const QString base = QStandardPaths::writableLocation(QStandardPaths::AppConfigLocation);
    return base.isEmpty() ? QString()
                          : base + QStringLiteral("/translations/") + lang + QStringLiteral(".json");
}

bool I18nManager::loadFromCache(const QString &lang)
{
    const QString path = cachePath(lang);
    if (path.isEmpty())
        return false;
    QFile file(path);
    if (!file.exists() || !file.open(QIODevice::ReadOnly))
        return false;
    // Cap the read (like the catalog's 4 MiB cap) so a tampered/huge cache
    // file isn't parsed wholesale.
    if (file.size() > 4 * 1024 * 1024)
        return false;

    QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    if (doc.isNull() || !doc.isObject())
        return false;

    const QJsonObject json = doc.object();
    // An empty or structurally invalid object is not a usable translation
    // cache. Treating it as one would switch the language while every visible
    // string still fell back to English.
    if (!isUsableTranslationCache(json))
        return false;

    m_loadedCache = json;
    m_loadedCacheLang = lang;
    installFromJson(json);
    return true;
}

bool I18nManager::loadAndMaybeRefresh(const QString &lang, bool *refreshRequired)
{
    if (refreshRequired)
        *refreshRequired = false;
    const QString path = cachePath(lang);
    QFileInfo fi(path);
    if (!fi.exists() || fi.size() < 4)
        return false;
    if (fi.lastModified().daysTo(QDateTime::currentDateTime()) > kCacheTtlDays) {
        // Stale — the readable copy is installed instantly and the caller
        // starts exactly one background refresh after committing the language.
        if (refreshRequired)
            *refreshRequired = true;
    }
    return loadFromCache(lang);
}

void I18nManager::startTranslation(const QString &lang)
{
    m_pendingLang = lang;
    m_pendingTexts = m_uniqueSources;
    // Keep a usable stale cache as the fallback for any batch that fails
    // during refresh. A partial refresh must not erase translations that are
    // already available offline.
    m_pendingCacheFallback = (m_loadedCacheLang == lang) ? m_loadedCache : QJsonObject();
    // Count batches with the same greedy item/byte limits used by
    // pumpNextBatch(), so progress cannot jump past 100 or stall below it.
    m_pendingBatchesTotal = qMax(1, translationBatchCount(m_pendingTexts,
                                                            kBatchSize,
                                                            kUrlByteBudget));
    // Initialize the cursor only after all non-const iteration over the shared
    // QStringList. Such iteration may detach it; an earlier cursor dangles and
    // a transient HTTP failure turns the retry path into use-after-free.
    m_pendingCursor = m_pendingTexts.constBegin();
    m_pendingBatchesDone = 0;
    m_translationResults.clear();
    m_retryCount = 0;
    m_lastPumpedBatch.clear();
    m_isTranslating = true;
    m_translationProgress = 0;
    emit isTranslatingChanged();
    emit translationProgressChanged();
    pumpNextBatch();
}

void I18nManager::abortPendingTranslation()
{
    ++m_translationGeneration;
    if (m_pendingReply) {
        m_pendingReply->abort();
        m_pendingReply->deleteLater();
        m_pendingReply = nullptr;
    }
    if (m_isTranslating) {
        m_isTranslating = false;
        m_translationProgress = 0;
        emit isTranslatingChanged();
        emit translationProgressChanged();
    }
}

void I18nManager::pumpNextBatch()
{
    if (m_pendingCursor == m_pendingTexts.constEnd()) {
        finishTranslation();
        return;
    }
    // Grab the next batch — GET with a byte budget: a fixed item count could
    // push a batch of long strings over the server's URL length limit, and
    // this endpoint rejects POST (429), so the query must stay short.
    QStringList batch;
    int budget = kUrlByteBudget;
    while (m_pendingCursor != m_pendingTexts.constEnd()
           && batch.size() < kBatchSize) {
        const QString &t = *m_pendingCursor;
        const int cost = translationQueryCost(t);
        if (!batch.isEmpty() && cost > budget)
            break;
        batch.append(t);
        budget -= cost;
        ++m_pendingCursor;
    }
    if (batch.isEmpty()) { finishTranslation(); return; }

    // Retry budget is per batch: a retry re-pumps the SAME batch (cursor was
    // pushed back), so only reset the counter when the batch actually changed.
    if (batch != m_lastPumpedBatch) {
        m_lastPumpedBatch = batch;
        m_retryCount = 0;
    }

    QUrlQuery query;
    query.addQueryItem(QStringLiteral("client"), QStringLiteral("dict-chrome-ex"));
    query.addQueryItem(QStringLiteral("sl"), QStringLiteral("en"));
    query.addQueryItem(QStringLiteral("tl"), m_pendingLang);
    for (const QString &t : batch)
        query.addQueryItem(QStringLiteral("q"), t);

    QUrl url(configuredTranslationEndpoint());
    url.setQuery(query);

    if (m_pendingReply) { m_pendingReply->abort(); m_pendingReply->deleteLater(); }
    QNetworkRequest req(url);
    // Translation text is application content, not public query data. Never
    // follow an endpoint redirect to a different host with that content.
    req.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                     QNetworkRequest::ManualRedirectPolicy);
    req.setTransferTimeout(15000);
    req.setHeader(QNetworkRequest::UserAgentHeader, "LiveMorph/1.8");
    QNetworkReply *reply = m_nam->get(req);
    m_pendingReply = reply;
    const int generation = m_translationGeneration;

    const QStringList batchCopy = batch;
    connect(reply, &QNetworkReply::finished, this, [this, reply, batchCopy, generation]() {
        // Stale reply (batch aborted by a language switch or superseded by a
        // newer pump): ignore it entirely — never touch shared state.
        if (reply != m_pendingReply || generation != m_translationGeneration)
            return;
        const bool ok = (reply->error() == QNetworkReply::NoError);
        const QByteArray raw = ok ? reply->readAll() : QByteArray();
        reply->deleteLater();
        m_pendingReply = nullptr;

        // Parse results FIRST so a 200 with an unexpected shape counts as a
        // (retryable) failure instead of a silent zero-entry batch.
        int parsed = 0;
        if (ok) {
            const QJsonDocument doc = QJsonDocument::fromJson(raw);
            const QJsonArray arr = doc.array();
            const int n = qMin(arr.size(), batchCopy.size());
            for (int i = 0; i < n; ++i) {
                const QString t = firstStringDeep(arr[i]);
                if (!t.isEmpty()) {
                    m_translationResults.insert(batchCopy[i], t);
                    ++parsed;
                }
            }
        }

        // A response must contain one translation for every requested item.
        // Treating a short response as success silently leaves those source
        // strings untranslated and prevents the retry path from running.
        const bool retryable = !ok || parsed != batchCopy.size();
        if (retryable) {
            m_retryCount++;
            emit translationProgressChanged();
            if (m_retryCount <= kMaxRetries) {
                // Pull the batch back — push the cursor back one batch
                for (int i = 0; i < batchCopy.size(); ++i)
                    --m_pendingCursor;
                // Back off before retrying: the endpoint rate-limits bursts with
                // 429, and immediate retries would burn the whole retry budget.
                const int backoffMs = 500 << (m_retryCount - 1); // 500, 1000, 2000, 4000
                QTimer::singleShot(backoffMs, this, [this, generation]() {
                    if (generation != m_translationGeneration)
                        return; // language switched while backing off
                    pumpNextBatch();
                });
                return;
            }
            // Give up on this batch (skip it) and continue with the next one
            m_retryCount = 0;
        } else {
            m_retryCount = 0;
        }

        m_pendingBatchesDone++;
        m_translationProgress = qMin(100, (m_pendingBatchesDone * 100) /
                                qMax(1, m_pendingBatchesTotal));
        emit translationProgressChanged();
        pumpNextBatch();
    });
}

void I18nManager::finishTranslation()
{
    // Nothing translated at all (offline / endpoint rejected POST): do NOT
    // switch language and do NOT write a near-empty cache that would shadow
    // the source strings with nothing.
    if (m_translationResults.isEmpty()) {
        m_isTranslating = false;
        m_translationProgress = 0;
        emit isTranslatingChanged();
        emit translationProgressChanged();
        return;
    }

    const QString lang = m_pendingLang;
    const QJsonObject contexts = buildCacheJson();
    if (contexts.isEmpty()) {
        m_isTranslating = false;
        m_translationProgress = 0;
        emit isTranslatingChanged();
        emit translationProgressChanged();
        return;
    }

    // Install the translations directly. A read-only or full configuration
    // directory must not discard a successful online response merely because
    // it could not be persisted.
    installFromJson(contexts);
    m_loadedCache = contexts;
    m_loadedCacheLang = lang;
    m_language = lang;
    QSettings s(m_appName, m_appName);
    s.setValue(QStringLiteral("ui/language"), m_language);

    // Cache persistence is best effort and happens after the in-memory install
    // so local-only use never depends on a successful disk write.
    writeCache(lang, contexts);

    m_isTranslating = false;
    m_translationProgress = 100;
    emit isTranslatingChanged();
    emit translationProgressChanged();
    if (m_engine) m_engine->retranslate();
    emit languageChanged();
}

// Translations render via QML Text (default textFormat AutoText = rich text),
// so a poisoned on-disk cache or a hostile endpoint response could inject
// markup (e.g. an <img> tracking pixel) into the UI. Strip all tags from every
// translation value at the single install choke point (covers both the network
// results and the on-disk cache).
static QString sanitizeTranslationValue(const QString &v)
{
    static const QRegularExpression tagRe(QStringLiteral("<[^>]*>"));
    QString s = v;
    s.remove(tagRe);
    s.replace(QLatin1Char('<'), QStringLiteral("&lt;"));
    return s;
}

static QJsonValue sanitizeJsonValue(const QJsonValue &v)
{
    if (v.isString())
        return QJsonValue(sanitizeTranslationValue(v.toString()));
    if (v.isObject()) {
        // Bind the object to a local first: iterating v.toObject().constBegin()
        // directly dangles (the temporary dies at the end of the init statement).
        const QJsonObject src = v.toObject();
        QJsonObject o;
        for (auto it = src.constBegin(); it != src.constEnd(); ++it)
            o.insert(it.key(), sanitizeJsonValue(it.value()));
        return o;
    }
    if (v.isArray()) {
        QJsonArray a;
        for (const auto &e : v.toArray())
            a.append(sanitizeJsonValue(e));
        return a;
    }
    return v;
}

void I18nManager::installFromJson(const QJsonObject &json)
{
    if (m_translator) {
        QCoreApplication::removeTranslator(m_translator);
        delete m_translator;
        m_translator = nullptr;
    }
    m_translator = new JsonTranslator(sanitizeJsonValue(json).toObject(), this);
    QCoreApplication::installTranslator(m_translator);
}

QJsonObject I18nManager::buildCacheJson() const
{
    QJsonObject contexts;
    for (const auto &entry : m_catalog) {
        QString translation;
        const auto result = m_translationResults.constFind(entry.source);
        if (result != m_translationResults.constEnd() && !result.value().isEmpty()) {
            translation = result.value();
        } else {
            // Preserve a usable stale-cache value when its refresh batch did
            // not complete. This prevents a partial refresh from degrading the
            // offline fallback that was already available.
            const auto contextIt = m_pendingCacheFallback.constFind(entry.context);
            if (contextIt != m_pendingCacheFallback.constEnd()
                && contextIt.value().isObject()) {
                const QJsonObject fallbackContext = contextIt.value().toObject();
                const auto sourceIt = fallbackContext.constFind(entry.source);
                if (sourceIt != fallbackContext.constEnd()
                    && sourceIt.value().isString()
                    && !sourceIt.value().toString().isEmpty()) {
                    translation = sourceIt.value().toString();
                }
            }
        }
        if (translation.isEmpty())
            continue;
        if (!contexts.contains(entry.context))
            contexts[entry.context] = QJsonObject();
        QJsonObject context = contexts[entry.context].toObject();
        context[entry.source] = translation;
        contexts[entry.context] = context;
    }
    return contexts;
}

void I18nManager::writeCache(const QString &lang, const QJsonObject &contexts)
{
    const QString path = cachePath(lang);
    if (path.isEmpty() || contexts.isEmpty())
        return;
    const QString directory = QFileInfo(path).absolutePath();
    if (!QDir().mkpath(directory)) {
        qWarning() << "I18nManager: failed to create translation cache directory:"
                   << directory;
        return;
    }

    const QByteArray payload = QJsonDocument(contexts).toJson();
    // QSaveFile: atomic temp+rename (a crash mid-write can never leave a
    // truncated cache with a fresh mtime) and it refuses to follow a
    // pre-existing symlink planted at the cache path.
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly)) {
        qWarning() << "I18nManager: failed to open translation cache for writing:"
                   << file.errorString();
        return;
    }
    if (file.write(payload) != payload.size()) {
        file.cancelWriting();
        qWarning() << "I18nManager: failed to write translation cache:"
                   << file.errorString();
        return;
    }
    if (!file.commit())
        qWarning() << "I18nManager: failed to commit translation cache:"
                   << file.errorString();
}
