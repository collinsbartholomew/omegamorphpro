#include "ApiClient.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QEvent>
#include <QHostAddress>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonParseError>
#include <QUrlQuery>
#include <QMetaType>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QSet>
#include <QSysInfo>
#include <QVariant>

#include <utility>

namespace {

QString normalizedProductId(const QString &productId)
{
    return productId.trimmed().toLower();
}

bool safeHeaderValue(const QString &value, qsizetype maximumLength)
{
    if (value.isEmpty() || value.size() > maximumLength)
        return false;
    for (const QChar character : value) {
        const ushort code = character.unicode();
        if (code < 0x20 || code == 0x7f)
            return false;
    }
    return true;
}

bool safeHttpHeaderValue(const QString &value, qsizetype maximumLength)
{
    if (!safeHeaderValue(value, maximumLength))
        return false;
    for (const QChar character : value) {
        if (character.unicode() > 0x7e)
            return false;
    }
    return true;
}

QString serverText(const QJsonObject &object, const QString &field, qsizetype maximumLength)
{
    const QJsonValue value = object.value(field);
    if (!value.isString())
        return {};
    QString text = value.toString();
    for (QChar &character : text) {
        const ushort code = character.unicode();
        if ((code < 0x20 && code != 0x09) || code == 0x7f)
            character = QLatin1Char(' ');
    }
    text = text.simplified();
    text.truncate(maximumLength);
    return text;
}

bool licenseSecretResult(const QString &operation, const QString &path)
{
    if (operation == QLatin1String("keys.validate") || operation == QLatin1String("keys.status")
        || operation == QLatin1String("keys.lookup")
        || operation.startsWith(QLatin1String("payments.orders."))) {
        return true;
    }
    if (path == QLatin1String("/api/v1/keys/validate")
        || path == QLatin1String("/api/v1/keys/status")
        || path == QLatin1String("/api/v1/keys/lookup")) {
        return true;
    }
    return path == QLatin1String("/api/v1/payments/orders")
           || path.startsWith(QLatin1String("/api/v1/payments/orders/"));
}

bool qmlSensitiveField(const QString &field, bool redactLicenseFields)
{
    static const QSet<QString> fields = {
        QStringLiteral("access_token"), QStringLiteral("accessToken"),
        QStringLiteral("refresh_token"), QStringLiteral("refreshToken"),
        QStringLiteral("token"), QStringLiteral("api_key"), QStringLiteral("apiKey"),
        QStringLiteral("accessKey"),
        QStringLiteral("license_key"), QStringLiteral("licenseKey"),
        QStringLiteral("engine_key"), QStringLiteral("engineKey"),
        QStringLiteral("credential"), QStringLiteral("credentials"),
        QStringLiteral("password"), QStringLiteral("passwd"),
        QStringLiteral("secret"), QStringLiteral("client_secret"), QStringLiteral("clientSecret"),
        QStringLiteral("authorization"),
        QStringLiteral("code_verifier"), QStringLiteral("codeVerifier"),
        QStringLiteral("verifier"), QStringLiteral("ticket"), QStringLiteral("state"),
        QStringLiteral("reset_token"), QStringLiteral("resetToken"),
        QStringLiteral("otp"), QStringLiteral("otp_code"), QStringLiteral("otpCode"),
        QStringLiteral("realtime_base_url"), QStringLiteral("realtimeBaseUrl"),
        QStringLiteral("realtime_url"), QStringLiteral("realtimeUrl"),
        QStringLiteral("livekit_room_info"), QStringLiteral("livekitRoomInfo"),
        QStringLiteral("livekit_url"), QStringLiteral("livekitUrl"),
        QStringLiteral("livekit_token"), QStringLiteral("livekitToken"),
        QStringLiteral("room_url"), QStringLiteral("roomUrl"),
        QStringLiteral("room_token"), QStringLiteral("roomToken"),
    };
    return fields.contains(field)
           || (redactLicenseFields
               && (field == QLatin1String("access_key") || field == QLatin1String("key")));
}

QVariant qmlSafeValue(const QVariant &value, bool redactLicenseFields);

QVariantMap qmlSafeMap(const QVariantMap &input, bool redactLicenseFields)
{
    QVariantMap output;
    for (auto it = input.cbegin(); it != input.cend(); ++it) {
        if (!qmlSensitiveField(it.key(), redactLicenseFields))
            output.insert(it.key(), qmlSafeValue(it.value(), redactLicenseFields));
    }
    return output;
}

QVariantList qmlSafeItems(const QVariantList &input, bool redactLicenseFields)
{
    QVariantList output;
    output.reserve(input.size());
    for (const QVariant &value : input)
        output.append(qmlSafeValue(value, redactLicenseFields));
    return output;
}

QVariant qmlSafeValue(const QVariant &value, bool redactLicenseFields)
{
    if (value.typeId() == QMetaType::QVariantMap)
        return qmlSafeMap(value.toMap(), redactLicenseFields);
    if (value.typeId() == QMetaType::QVariantList)
        return qmlSafeItems(value.toList(), redactLicenseFields);
    return value;
}

int parseRetryAfter(const QByteArray &header)
{
    const QByteArray value = header.trimmed();
    if (value.isEmpty())
        return 0;
    bool digits = true;
    int seconds = 0;
    for (const char character : value) {
        if (character < '0' || character > '9') {
            digits = false;
            break;
        }
        const int digit = character - '0';
        seconds = seconds > 86400 / 10
                      ? 86400
                      : qMin(86400, seconds * 10 + digit);
    }
    if (digits)
        return seconds;
    const QDateTime date = QDateTime::fromString(QString::fromLatin1(value), Qt::RFC2822Date);
    if (!date.isValid())
        return 0;
    const qint64 delay = QDateTime::currentDateTimeUtc().secsTo(date.toUTC());
    if (delay <= 0)
        return 0;
    return delay >= 86400 ? 86400 : static_cast<int>(delay);
}

bool loopbackHost(const QString &host)
{
    const QString normalized = host.trimmed().toLower();
    if (normalized == QLatin1String("localhost"))
        return true;
    QHostAddress address;
    return address.setAddress(normalized) && address.isLoopback();
}

QUrl normalizedBaseUrl(const QString &value)
{
    QUrl url(value.trimmed(), QUrl::StrictMode);
    if (!url.isValid() || url.isRelative() || url.host().isEmpty())
        return {};
    if (!url.userInfo().isEmpty() || url.hasQuery() || url.hasFragment())
        return {};
    const QString scheme = url.scheme().toLower();
    if (scheme != QLatin1String("https") && scheme != QLatin1String("http"))
        return {};
    if (scheme == QLatin1String("http") && !loopbackHost(url.host()))
        return {};
    const QString path = url.path();
    if (!path.isEmpty() && path != QLatin1String("/"))
        return {};
    url.setPath(QString());
    url.setScheme(scheme);
    return url;
}

constexpr qint64 maximumResponseBytes = 4LL * 1024 * 1024;
constexpr int maximumRequestBytes = 256 * 1024;
constexpr int maximumJsonDepth = 64;
constexpr int refreshTimeoutMs = 15000;

bool addJsonLowerBound(qsizetype &bytes, qsizetype amount)
{
    if (amount < 0 || bytes > static_cast<qsizetype>(maximumRequestBytes) - amount) {
        bytes = static_cast<qsizetype>(maximumRequestBytes) + 1;
        return false;
    }
    bytes += amount;
    return true;
}

// Compute a conservative lower bound without allocating a serialized JSON
// buffer. A QString's UTF-16 code-unit count never exceeds its UTF-8 byte
// count, and JSON escaping can only increase it. If this bound fits, the exact
// post-serialization check remains authoritative; if it does not, serialization
// cannot possibly make the request fit.
bool accumulateJsonLowerBound(const QJsonValue &value, int depth, qsizetype &bytes)
{
    const QJsonValue::Type type = value.type();
    if ((type == QJsonValue::Object || type == QJsonValue::Array) && depth > maximumJsonDepth)
        return false;

    switch (type) {
    case QJsonValue::Object: {
        if (!addJsonLowerBound(bytes, 2))
            return false;
        const QJsonObject object = value.toObject();
        bool first = true;
        for (auto it = object.constBegin(); it != object.constEnd(); ++it) {
            if (it.value().isUndefined())
                continue;
            if (!first && !addJsonLowerBound(bytes, 1))
                return false;
            first = false;
            if (!addJsonLowerBound(bytes, 3) || !addJsonLowerBound(bytes, it.key().size())
                || !accumulateJsonLowerBound(it.value(), depth + 1, bytes)) {
                return false;
            }
        }
        return true;
    }
    case QJsonValue::Array: {
        if (!addJsonLowerBound(bytes, 2))
            return false;
        const QJsonArray array = value.toArray();
        for (qsizetype index = 0; index < array.size(); ++index) {
            if (index > 0 && !addJsonLowerBound(bytes, 1))
                return false;
            if (!accumulateJsonLowerBound(array.at(index), depth + 1, bytes))
                return false;
        }
        return true;
    }
    case QJsonValue::String:
        return addJsonLowerBound(bytes, 2)
               && addJsonLowerBound(bytes, value.toString().size());
    case QJsonValue::Bool:
        return addJsonLowerBound(bytes, value.toBool() ? 4 : 5);
    case QJsonValue::Null:
        return addJsonLowerBound(bytes, 4);
    case QJsonValue::Double:
        return addJsonLowerBound(bytes, 1);
    case QJsonValue::Undefined:
        return true;
    }
    return true;
}

bool requestBodyDefinitelyExceedsLimits(const QJsonObject &body)
{
    qsizetype lowerBound = 0;
    return !accumulateJsonLowerBound(QJsonValue(body), 1, lowerBound);
}

bool boundedJsonDepth(const QByteArray &raw)
{
    int depth = 0;
    bool string = false;
    bool escaped = false;
    for (const char character : raw) {
        if (string) {
            if (escaped)
                escaped = false;
            else if (character == '\\')
                escaped = true;
            else if (character == '"')
                string = false;
            continue;
        }
        if (character == '"') {
            string = true;
        } else if (character == '{' || character == '[') {
            ++depth;
            if (depth > maximumJsonDepth)
                return false;
        } else if (character == '}' || character == ']') {
            --depth;
            if (depth < 0)
                return false;
        }
    }
    return depth == 0 && !string;
}

bool jsonContentType(const QNetworkReply *reply)
{
    QString type = reply->header(QNetworkRequest::ContentTypeHeader).toString()
                       .section(QLatin1Char(';'), 0, 0)
                       .trimmed()
                       .toLower();
    return type == QLatin1String("application/json")
           || (type.startsWith(QLatin1String("application/"))
               && type.endsWith(QLatin1String("+json")));
}

bool validIceUrl(const QString &value)
{
    if (value.isEmpty() || value.size() > 2048 || value.contains(QLatin1Char('@')))
        return false;
    for (const QChar character : value) {
        const ushort code = character.unicode();
        if (code <= 0x20 || code == 0x7f)
            return false;
    }
    const QUrl url(value, QUrl::StrictMode);
    if (!url.isValid() || !url.userInfo().isEmpty())
        return false;
    const QString scheme = url.scheme().toLower();
    return scheme == QLatin1String("stun") || scheme == QLatin1String("stuns")
           || scheme == QLatin1String("turn") || scheme == QLatin1String("turns");
}

}

QVariantMap ApiResult::qmlData() const
{
    return qmlSafeMap(data, licenseSecretResult(operation, path));
}

QVariantList ApiResult::qmlItems() const
{
    return qmlSafeItems(items, licenseSecretResult(operation, path));
}

ApiClient::ApiClient(QObject *parent)
    : ApiClient(QStringLiteral("secondary"), parent)
{
}

ApiClient::ApiClient(const QString &productId, QObject *parent)
    : QObject(parent)
{
    const QString product = normalizedProductId(productId);
    if (isValidProductId(product))
        m_productId = product;
    m_appVersion = QCoreApplication::applicationVersion().trimmed();
    if (!safeHttpHeaderValue(m_appVersion, 64))
        m_appVersion = QStringLiteral("0.0.0");
    m_refreshTimer.setSingleShot(true);
    connect(&m_refreshTimer, &QTimer::timeout, this, &ApiClient::failRefresh);
}

ApiClient::~ApiClient()
{
    shutdown();
}

QString ApiClient::baseUrl() const
{
    return m_baseUrl.toString(QUrl::FullyEncoded);
}

bool ApiClient::setBaseUrl(const QString &url)
{
    const QUrl normalized = normalizedBaseUrl(url);
    if (normalized.isEmpty())
        return false;
    if (normalized == m_baseUrl)
        return true;
    cancelAll();
    clearBearerToken();
    m_refreshPending = false;
    m_refreshTimer.stop();
    m_baseUrl = normalized;
    if (!m_iceServers.isEmpty()) {
        m_iceServers.clear();
        emit iceServersChanged();
    }
    emit baseUrlChanged(baseUrl());
    return true;
}

bool ApiClient::isValidBaseUrl(const QString &url)
{
    return !normalizedBaseUrl(url).isEmpty();
}

QString ApiClient::productId() const
{
    return m_productId;
}

bool ApiClient::setProductId(const QString &productId)
{
    const QString normalized = normalizedProductId(productId);
    if (!isValidProductId(normalized))
        return false;
    if (normalized == m_productId)
        return true;
    cancelAll();
    clearBearerToken();
    m_refreshPending = false;
    m_refreshTimer.stop();
    m_productId = normalized;
    m_iceServers.clear();
    emit iceServersChanged();
    emit productChanged(m_productId);
    return true;
}

bool ApiClient::isValidProductId(const QString &productId)
{
    const QString value = normalizedProductId(productId);
    if (value.size() > 64 || value.isEmpty())
        return false;
    if (value == QLatin1String("livemorph") || value == QLatin1String("lm")
        || value == QLatin1String("morph") || value == QLatin1String("live-morph"))
        return false;
    const auto chars = value.toLatin1();
    if (chars.at(0) < 'a' || chars.at(0) > 'z')
        return false;
    for (const char character : chars) {
        if ((character >= 'a' && character <= 'z')
            || (character >= '0' && character <= '9') || character == '_' || character == '-')
            continue;
        return false;
    }
    return true;
}

bool ApiClient::productIdentityMatches(const QString &requested, const QString &canonicalResponse)
{
    static const QSet<QString> primaryAliases = {
        QStringLiteral("livemorph"), QStringLiteral("lm"),
        QStringLiteral("morph"), QStringLiteral("live-morph"),
    };
    static const QSet<QString> secondaryAliases = {
        QStringLiteral("secondary"), QStringLiteral("sec"), QStringLiteral("second"),
        QStringLiteral("product2"), QStringLiteral("p2"),
    };

    const QString requestedId = normalizedProductId(requested);
    const QString canonicalId = normalizedProductId(canonicalResponse);
    const bool requestedPrimary = primaryAliases.contains(requestedId);
    const bool canonicalPrimary = primaryAliases.contains(canonicalId);
    if ((!requestedPrimary && !isValidProductId(requestedId))
        || (!canonicalPrimary && !isValidProductId(canonicalId))) {
        return false;
    }
    if (requestedId == canonicalId)
        return true;
    if (requestedPrimary)
        return canonicalPrimary;
    // Secondary aliases accept the deployment's canonical, possibly renamed,
    // non-primary slot. A backend fallback to the primary product is rejected.
    if (secondaryAliases.contains(requestedId))
        return !canonicalPrimary;
    // Custom products have no alias relationship to either well-known slot.
    return false;
}

QString ApiClient::deviceId() const
{
    return m_deviceId;
}

bool ApiClient::setDeviceId(const QString &deviceId)
{
    const QString normalized = deviceId.trimmed();
    if (!safeHttpHeaderValue(normalized, 128))
        return false;
    m_deviceId = normalized;
    return true;
}

QString ApiClient::appVersion() const
{
    return m_appVersion;
}

bool ApiClient::setAppVersion(const QString &appVersion)
{
    const QString normalized = appVersion.trimmed();
    if (!safeHttpHeaderValue(normalized, 64))
        return false;
    m_appVersion = normalized;
    return true;
}

void ApiClient::setBearerToken(const QString &token)
{
    const QString candidate = token.trimmed();
    bool valid = candidate.size() <= 16384;
    for (const QChar character : candidate) {
        const ushort code = character.unicode();
        if (code < 0x21 || code > 0x7e) {
            valid = false;
            break;
        }
    }
    const QString normalized = valid ? candidate : QString();
    if (normalized == m_bearerToken) {
        if (normalized.isEmpty())
            failRefresh();
        return;
    }
    m_bearerToken = normalized;
    ++m_tokenEpoch;
    if (m_tokenEpoch == 0)
        ++m_tokenEpoch;
    if (m_bearerToken.isEmpty()) {
        failRefresh();
        return;
    }
    if (m_refreshPending && m_tokenEpoch != m_refreshEpoch)
        resolveRefresh();
}

void ApiClient::clearBearerToken()
{
    setBearerToken(QString());
}

bool ApiClient::hasBearerToken() const
{
    return !m_bearerToken.isEmpty();
}

quint64 ApiClient::tokenEpoch() const
{
    return m_tokenEpoch;
}

bool ApiClient::refreshPending() const
{
    return m_refreshPending;
}

void ApiClient::failRefresh()
{
    if (!m_refreshPending)
        return;
    m_refreshPending = false;
    m_refreshTimer.stop();
    const QList<quint64> ids = m_operations.keys();
    for (const quint64 id : ids) {
        const auto it = m_operations.constFind(id);
        if (it == m_operations.cend() || !it.value()->awaitingRefresh)
            continue;
        ApiResult result = it.value()->unauthorizedResult;
        result.operationId = id;
        result.generation = it.value()->generation;
        result.operation = it.value()->spec.operation;
        result.path = it.value()->spec.path;
        result.ok = false;
        result.cancelled = false;
        result.stale = false;
        result.failure = ApiResult::Failure::Authentication;
        if (result.code.isEmpty())
            result.code = QStringLiteral("authentication_expired");
        result.message = tr("AUTHENTICATION EXPIRED — SIGN IN AGAIN");
        finish(id, result);
    }
}

void ApiClient::cancelOperation(quint64 operationId)
{
    const auto it = m_operations.constFind(operationId);
    if (it == m_operations.cend())
        return;
    const Operation *operation = it.value();
    ApiResult result;
    result.operationId = operationId;
    result.generation = operation->generation;
    result.operation = operation->spec.operation;
    result.path = operation->spec.path;
    result.failure = ApiResult::Failure::Cancelled;
    result.cancelled = true;
    result.code = QStringLiteral("cancelled");
    result.message = tr("REQUEST CANCELLED");
    finish(operationId, result);
}

void ApiClient::cancelResource(const QString &resource)
{
    if (resource.isEmpty())
        return;
    QList<quint64> ids;
    for (auto it = m_operations.cbegin(); it != m_operations.cend(); ++it) {
        if (it.value()->spec.resource == resource)
            ids.append(it.key());
    }
    for (const quint64 id : ids)
        cancelOperation(id);
}

void ApiClient::cancelAll()
{
    const QList<quint64> ids = m_operations.keys();
    for (const quint64 id : ids)
        cancelOperation(id);
    m_refreshPending = false;
    m_refreshTimer.stop();
}

quint64 ApiClient::currentGeneration(const QString &resource) const
{
    return m_generations.value(resource, 0);
}

QString ApiClient::endpointPath(const QString &suffix) const
{
    if (suffix.startsWith(QLatin1Char('/')))
        return QStringLiteral("/api/v1") + suffix;
    return QStringLiteral("/api/v1/") + suffix;
}

QString ApiClient::encodedSegment(const QString &value) const
{
    return QString::fromLatin1(QUrl::toPercentEncoding(value));
}

bool ApiClient::validImageUrl(const QString &value) const
{
    if (value.size() > 2000)
        return false;
    const QUrl url(value.trimmed(), QUrl::StrictMode);
    if (!url.isValid() || url.host().isEmpty() || !url.userInfo().isEmpty())
        return false;
    const QString scheme = url.scheme().toLower();
    if (scheme == QLatin1String("https"))
        return true;
    return scheme == QLatin1String("http") && loopbackHost(url.host());
}

void ApiClient::cacheIceServers(const QVariantList &servers)
{
    QList<IceServer> parsedServers;
    for (const QVariant &value : servers) {
        if (parsedServers.size() >= 32 || !value.canConvert<QVariantMap>())
            break;
        const QVariantMap entry = value.toMap();
        QStringList urls;
        const QVariant rawUrls = entry.value(QStringLiteral("urls"));
        if (rawUrls.typeId() == QMetaType::QString) {
            urls.append(rawUrls.toString());
        } else if (rawUrls.typeId() == QMetaType::QStringList) {
            urls = rawUrls.toStringList();
        } else if (rawUrls.canConvert<QVariantList>()) {
            const QVariantList values = rawUrls.toList();
            for (const QVariant &url : values) {
                if (url.typeId() == QMetaType::QString)
                    urls.append(url.toString());
            }
        }
        QStringList validUrls;
        bool turn = false;
        for (const QString &rawUrl : urls) {
            if (validUrls.size() >= 8)
                break;
            const QString url = rawUrl.trimmed();
            if (!validIceUrl(url))
                continue;
            validUrls.append(url);
            const QString scheme = QUrl(url).scheme().toLower();
            if (scheme == QLatin1String("turn") || scheme == QLatin1String("turns"))
                turn = true;
        }
        if (validUrls.isEmpty())
            continue;
        IceServer server;
        server.urls = validUrls;
        if (turn) {
            const QString username = entry.value(QStringLiteral("username")).toString();
            const QString credential = entry.value(QStringLiteral("credential")).toString();
            if (username.size() <= 512 && credential.size() <= 512
                && (username.isEmpty() || safeHeaderValue(username, 512))
                && (credential.isEmpty() || safeHeaderValue(credential, 512))) {
                server.username = username;
                server.credential = credential;
            }
        }
        parsedServers.append(server);
    }
    m_iceServers = parsedServers;
    emit iceServersChanged();
}

quint64 ApiClient::enqueue(RequestSpec spec)
{
    if (m_shuttingDown)
        return 0;
    const bool exceedsPreflightLimits = spec.hasBody && spec.validationError.isEmpty()
                                        && requestBodyDefinitelyExceedsLimits(spec.body);
    do {
        ++m_nextOperationId;
    } while (m_nextOperationId == 0 || m_operations.contains(m_nextOperationId));
    const quint64 id = m_nextOperationId;
    quint64 generation = 0;
    if (!spec.resource.isEmpty()) {
        generation = m_generations.value(spec.resource, 0) + 1;
        if (generation == 0)
            ++generation;
        m_generations.insert(spec.resource, generation);
        QList<quint64> staleIds;
        for (auto it = m_operations.cbegin(); it != m_operations.cend(); ++it) {
            if (it.value()->spec.resource == spec.resource)
                staleIds.append(it.key());
        }
        for (const quint64 staleId : staleIds)
            finishStale(staleId);
    }

    const bool nonResource = spec.resource.isEmpty();
    const bool backpressured = nonResource
                               && m_pendingNonResourceOperations
                                  >= maximumPendingNonResourceOperations;
    auto *operation = new Operation;
    operation->id = id;
    operation->generation = generation;
    spec.productId = m_productId;
    spec.deviceId = m_deviceId;
    spec.appVersion = m_appVersion;
    operation->spec = std::move(spec);
    operation->spec.timeoutMs = qBound(100, operation->spec.timeoutMs, 300000);
    m_operations.insert(id, operation);
    if (nonResource)
        ++m_pendingNonResourceOperations;

    if (!operation->spec.validationError.isEmpty()) {
        const QString validationError = operation->spec.validationError;
        if (operation->spec.operation == QLatin1String("support.tickets.create")) {
            QTimer::singleShot(0, this, [this, id, validationError]() {
                finishFailure(id, ApiResult::Failure::Validation, QStringLiteral("invalid_argument"),
                              validationError);
            });
        } else {
            finishFailure(id, ApiResult::Failure::Validation, QStringLiteral("invalid_argument"),
                          validationError);
        }
        return id;
    }
    if (exceedsPreflightLimits) {
        finishFailure(id, ApiResult::Failure::Validation, QStringLiteral("request_too_large"),
                      tr("REQUEST BODY IS TOO LARGE"));
        return id;
    }
    if (backpressured) {
        finishFailure(id, ApiResult::Failure::Validation, QStringLiteral("too_many_pending_requests"),
                      tr("TOO MANY REQUESTS ARE PENDING — PLEASE TRY AGAIN SHORTLY"));
        return id;
    }

    QTimer::singleShot(0, this, [this, id]() { dispatch(id); });
    return id;
}

void ApiClient::dispatch(quint64 operationId)
{
    if (m_shuttingDown)
        return;
    const auto it = m_operations.find(operationId);
    if (it == m_operations.end())
        return;
    Operation *operation = it.value();
    if (operation->awaitingRefresh)
        return;
    if (!operation->spec.resource.isEmpty()
        && operation->generation != m_generations.value(operation->spec.resource)) {
        finishStale(operationId);
        return;
    }
    if (!operation->spec.validationError.isEmpty()) {
        finishFailure(operationId, ApiResult::Failure::Validation,
                      QStringLiteral("invalid_argument"), operation->spec.validationError);
        return;
    }
    if (m_baseUrl.isEmpty() || !isValidProductId(operation->spec.productId)) {
        finishFailure(operationId, ApiResult::Failure::Configuration,
                      QStringLiteral("invalid_configuration"), tr("API CONFIGURATION IS INVALID"));
        return;
    }
    if (operation->spec.requiresAuth && m_bearerToken.isEmpty()) {
        ApiResult result = failureResult(operation, ApiResult::Failure::Authentication,
                                         QStringLiteral("authentication_required"),
                                         tr("AUTHENTICATION IS REQUIRED"));
        result.httpStatus = 401;
        finish(operationId, result);
        return;
    }
    if (!operation->spec.path.startsWith(QLatin1String("/api/v1/"))
        || operation->spec.path.contains(QLatin1Char('?'))
        || operation->spec.path.contains(QLatin1Char('#'))) {
        finishFailure(operationId, ApiResult::Failure::Configuration,
                      QStringLiteral("invalid_path"), tr("API REQUEST PATH IS INVALID"));
        return;
    }
    QByteArray body;
    if (operation->spec.hasBody) {
        body = QJsonDocument(operation->spec.body).toJson(QJsonDocument::Compact);
        if (body.size() > maximumRequestBytes || !boundedJsonDepth(body)) {
            finishFailure(operationId, ApiResult::Failure::Validation,
                          QStringLiteral("request_too_large"), tr("REQUEST BODY IS TOO LARGE"));
            return;
        }
    }
    QUrl url = m_baseUrl;
    url.setPath(operation->spec.path, QUrl::StrictMode);
    if (!operation->spec.query.isEmpty()) {
        // Query parameters attach through setQuery: a path carrying "?" is not
        // a valid QUrl path in strict mode.
        QUrlQuery query;
        for (const auto &pair : operation->spec.query)
            query.addQueryItem(pair.first, pair.second);
        url.setQuery(query);
    }
    if (!url.isValid()) {
        finishFailure(operationId, ApiResult::Failure::Configuration,
                      QStringLiteral("invalid_path"), tr("API REQUEST PATH IS INVALID"));
        return;
    }
    QNetworkRequest request(url);
    request.setRawHeader("Accept", "application/json");
    request.setRawHeader("X-Frontend-Id", operation->spec.productId.toUtf8());
    request.setRawHeader("X-Client-Product", operation->spec.productId.toUtf8());
    request.setRawHeader("X-Device-Id", operation->spec.deviceId.toUtf8());
    request.setRawHeader("X-App-Version", operation->spec.appVersion.toUtf8());
    request.setRawHeader("User-Agent", QByteArray("OmegaMorph/")
                                            + operation->spec.appVersion.toUtf8());
    request.setRawHeader("Cache-Control", "no-store");
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::ManualRedirectPolicy);
    request.setTransferTimeout(operation->spec.timeoutMs);
    if (operation->spec.hasBody)
        request.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/json"));
    operation->sentTokenEpoch = m_tokenEpoch;
    operation->sentWithToken = operation->spec.attachToken && !m_bearerToken.isEmpty();
    if (operation->sentWithToken)
        request.setRawHeader("Authorization", QByteArray("Bearer ") + m_bearerToken.toUtf8());
    if (operation->timer) {
        operation->timer->stop();
        operation->timer->deleteLater();
        operation->timer = nullptr;
    }
    operation->tooLarge = false;
    QNetworkReply *reply = nullptr;
    const QByteArray method = operation->spec.method.toUpper();
    if (method == QByteArray("GET")) {
        reply = m_network.get(request);
    } else if (method == QByteArray("POST")) {
        reply = m_network.post(request, body);
    } else if (method == QByteArray("PUT")) {
        reply = m_network.sendCustomRequest(request, method, body);
    } else if (method == QByteArray("DELETE")) {
        reply = m_network.sendCustomRequest(request, method);
    } else {
        finishFailure(operationId, ApiResult::Failure::Configuration,
                      QStringLiteral("invalid_method"), tr("HTTP METHOD IS NOT SUPPORTED"));
        return;
    }
    operation->reply = reply;
    connect(reply, &QNetworkReply::metaDataChanged, this,
            [this, operationId, reply]() { enforceResponseLimits(operationId, reply); });
    connect(reply, &QNetworkReply::readyRead, this,
            [this, operationId, reply]() { replyReadyRead(operationId, reply); });
    connect(reply, &QNetworkReply::finished, this,
            [this, operationId, reply]() { replyFinished(operationId, reply); });
    operation->timer = new QTimer(this);
    operation->timer->setSingleShot(true);
    connect(operation->timer, &QTimer::timeout, this,
            [this, operationId]() { requestTimedOut(operationId); });
    operation->timer->start(operation->spec.timeoutMs);
}

void ApiClient::replyReadyRead(quint64 operationId, QNetworkReply *reply)
{
    enforceResponseLimits(operationId, reply);
}

void ApiClient::enforceResponseLimits(quint64 operationId, QNetworkReply *reply)
{
    const auto it = m_operations.find(operationId);
    if (it == m_operations.end() || it.value()->reply != reply)
        return;
    Operation *operation = it.value();
    const qint64 declared = reply->header(QNetworkRequest::ContentLengthHeader).toLongLong();
    if (declared > maximumResponseBytes || reply->bytesAvailable() > maximumResponseBytes) {
        operation->tooLarge = true;
        reply->abort();
    }
}

void ApiClient::replyFinished(quint64 operationId, QNetworkReply *reply)
{
    const auto it = m_operations.find(operationId);
    if (it == m_operations.end() || it.value()->reply != reply)
        return;
    Operation *operation = it.value();
    if (operation->timer)
        operation->timer->stop();
    const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    const int networkError = static_cast<int>(reply->error());
    const qint64 declared = reply->header(QNetworkRequest::ContentLengthHeader).toLongLong();
    if (declared > maximumResponseBytes)
        operation->tooLarge = true;
    const QByteArray raw = operation->tooLarge ? QByteArray() : reply->readAll();
    if (!operation->spec.resource.isEmpty()
        && operation->generation != m_generations.value(operation->spec.resource)) {
        finishStale(operationId);
        return;
    }
    if (operation->tooLarge || raw.size() > maximumResponseBytes) {
        ApiResult result = failureResult(operation, ApiResult::Failure::InvalidResponse,
                                         QStringLiteral("response_too_large"),
                                         tr("SERVER RESPONSE IS TOO LARGE"));
        result.httpStatus = status;
        result.networkError = networkError;
        finish(operationId, result);
        return;
    }
    if (status == 401 && operation->spec.retryUnauthorized && operation->sentWithToken
        && !operation->retriedUnauthorized) {
        const ApiResult unauthorized = httpErrorResult(operation, reply, raw);
        operation->retriedUnauthorized = true;
        operation->reply = nullptr;
        QObject::disconnect(reply, nullptr, this, nullptr);
        reply->deleteLater();
        if (m_tokenEpoch != operation->sentTokenEpoch && !m_bearerToken.isEmpty())
            QTimer::singleShot(0, this, [this, operationId]() { dispatch(operationId); });
        else
            beginRefresh(operationId, unauthorized);
        return;
    }
    if (reply->error() == QNetworkReply::TimeoutError) {
        ApiResult result = failureResult(operation, ApiResult::Failure::Timeout,
                                         QStringLiteral("timeout"), tr("THE REQUEST TIMED OUT"));
        result.httpStatus = status;
        result.networkError = networkError;
        finish(operationId, result);
        return;
    }
    if (status == 0 && reply->error() != QNetworkReply::NoError) {
        ApiResult result = failureResult(operation, ApiResult::Failure::Transport,
                                         QStringLiteral("transport_error"),
                                         tr("THE BACKEND COULD NOT BE REACHED"));
        result.networkError = networkError;
        finish(operationId, result);
        return;
    }
    if (status < 200 || status >= 300) {
        ApiResult result = status > 0
                               ? httpErrorResult(operation, reply, raw)
                               : failureResult(operation, ApiResult::Failure::InvalidResponse,
                                               QStringLiteral("invalid_response"),
                                               tr("SERVER RETURNED AN INVALID RESPONSE"));
        if (status >= 300 && status < 400) {
            result.code = QStringLiteral("redirect_rejected");
            result.message = tr("REDIRECTS ARE NOT ACCEPTED FOR API REQUESTS");
        }
        result.httpStatus = status;
        result.networkError = networkError;
        if (status == 401 && operation->sentWithToken && operation->retriedUnauthorized)
            result.failure = ApiResult::Failure::Authentication;
        finish(operationId, result);
        return;
    }
    if (reply->error() != QNetworkReply::NoError) {
        ApiResult result = failureResult(operation, ApiResult::Failure::Transport,
                                         QStringLiteral("transport_error"),
                                         tr("THE RESPONSE WAS INTERRUPTED"));
        result.httpStatus = status;
        result.networkError = networkError;
        finish(operationId, result);
        return;
    }
    auto malformed = [&](const QString &code) {
        ApiResult result = failureResult(operation, ApiResult::Failure::InvalidResponse,
                                         code, tr("SERVER RETURNED AN INVALID RESPONSE"));
        result.httpStatus = status;
        result.networkError = networkError;
        finish(operationId, result);
    };
    if (raw.trimmed().isEmpty()) {
        const bool noContent = status == 204 || status == 205;
        if (!noContent || operation->spec.rootShape == RootShape::Array
            || !operation->spec.arrayField.isEmpty() || !operation->spec.objectField.isEmpty()) {
            malformed(QStringLiteral("malformed_response"));
            return;
        }
        ApiResult result = resultBase(operation);
        result.ok = true;
        result.httpStatus = status;
        result.networkError = networkError;
        finish(operationId, result);
        return;
    }
    if (!jsonContentType(reply)) {
        malformed(QStringLiteral("invalid_content_type"));
        return;
    }
    if (!boundedJsonDepth(raw)) {
        malformed(QStringLiteral("json_depth_exceeded"));
        return;
    }
    QJsonParseError parseError{};
    const QJsonDocument document = QJsonDocument::fromJson(raw, &parseError);
    if (parseError.error != QJsonParseError::NoError) {
        malformed(QStringLiteral("malformed_response"));
        return;
    }
    ApiResult result = resultBase(operation);
    result.ok = true;
    result.httpStatus = status;
    result.networkError = networkError;
    if (operation->spec.rootShape == RootShape::Array) {
        if (!document.isArray()) {
            malformed(QStringLiteral("unexpected_response_shape"));
            return;
        }
        result.payloadShape = ApiResult::PayloadShape::Array;
        result.items = document.array().toVariantList();
    } else {
        if (!document.isObject()) {
            malformed(QStringLiteral("unexpected_response_shape"));
            return;
        }
        const QJsonObject object = document.object();
        result.payloadShape = ApiResult::PayloadShape::Object;
        result.data = object.toVariantMap();
        result.serverMessage = serverText(object, QStringLiteral("message"), 2048);
        if (object.value(QStringLiteral("ok")).isBool()
            && !object.value(QStringLiteral("ok")).toBool()) {
            result.ok = false;
            result.failure = ApiResult::Failure::Http;
            result.code = serverText(object, QStringLiteral("error"), 128);
            if (result.code.isEmpty())
                result.code = QStringLiteral("request_failed");
            result.message = localizedError(result.code, status);
            finish(operationId, result);
            return;
        }
        if (!operation->spec.arrayField.isEmpty()) {
            const QJsonValue values = object.value(operation->spec.arrayField);
            if (!values.isArray()) {
                malformed(QStringLiteral("unexpected_response_shape"));
                return;
            }
            result.items = values.toArray().toVariantList();
        }
        if (!operation->spec.objectField.isEmpty()
            && !object.value(operation->spec.objectField).isObject()) {
            malformed(QStringLiteral("unexpected_response_shape"));
            return;
        }
    }
    if (operation->spec.path == endpointPath(QStringLiteral("/webrtc/ice-servers")))
        cacheIceServers(result.items);
    finish(operationId, result);
}

void ApiClient::requestTimedOut(quint64 operationId)
{
    const Operation *operation = m_operations.value(operationId);
    ApiResult result = failureResult(operation, ApiResult::Failure::Timeout,
                                     QStringLiteral("timeout"), tr("THE REQUEST TIMED OUT"));
    if (operation && operation->reply) {
        result.httpStatus = operation->reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    }
    result.networkError = static_cast<int>(QNetworkReply::TimeoutError);
    finish(operationId, result);
}

ApiResult ApiClient::resultBase(const Operation *operation) const
{
    ApiResult result;
    if (!operation)
        return result;
    result.operationId = operation->id;
    result.generation = operation->generation;
    result.operation = operation->spec.operation;
    result.path = operation->spec.path;
    return result;
}

ApiResult ApiClient::failureResult(const Operation *operation, ApiResult::Failure failure,
                                   const QString &code, const QString &message) const
{
    ApiResult result = resultBase(operation);
    result.failure = failure;
    result.code = code;
    result.message = message;
    return result;
}

ApiResult ApiClient::httpErrorResult(const Operation *operation, QNetworkReply *reply,
                                     const QByteArray &raw)
{
    const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    ApiResult result = resultBase(operation);
    result.failure = ApiResult::Failure::Http;
    result.httpStatus = status;
    result.networkError = static_cast<int>(reply->error());
    if (raw.size() <= maximumResponseBytes && jsonContentType(reply) && boundedJsonDepth(raw)) {
        QJsonParseError error{};
        const QJsonDocument document = QJsonDocument::fromJson(raw, &error);
        if (error.error == QJsonParseError::NoError && document.isObject()) {
            const QJsonObject object = document.object();
            result.payloadShape = ApiResult::PayloadShape::Object;
            result.data = object.toVariantMap();
            result.code = serverText(object, QStringLiteral("error"), 128);
            result.serverMessage = serverText(object, QStringLiteral("message"), 2048);
        } else if (error.error == QJsonParseError::NoError && document.isArray()) {
            result.payloadShape = ApiResult::PayloadShape::Array;
            result.items = document.array().toVariantList();
        }
    }
    if (result.code.isEmpty()) {
        if (status == 401)
            result.code = QStringLiteral("unauthorized");
        else if (status == 402)
            result.code = QStringLiteral("payment_required");
        else if (status == 403)
            result.code = QStringLiteral("forbidden");
        else if (status == 404)
            result.code = QStringLiteral("not_found");
        else if (status == 409)
            result.code = QStringLiteral("conflict");
        else if (status == 429)
            result.code = QStringLiteral("rate_limited");
        else if (status >= 500)
            result.code = QStringLiteral("internal");
        else
            result.code = QStringLiteral("http_error");
    }
    result.retryAfterSeconds = parseRetryAfter(reply->rawHeader("Retry-After"));
    result.message = localizedError(result.code, status);
    return result;
}

void ApiClient::setLicenseResultHandler(LicenseResultHandler handler)
{
    m_licenseResultHandler = std::move(handler);
}

void ApiClient::deliverLicenseResult(quint64 operationId, const ApiResult &result)
{
    if (m_licenseResultHandler)
        m_licenseResultHandler(operationId, result);
}

void ApiClient::finish(quint64 operationId, const ApiResult &result)
{
    Operation *operation = m_operations.take(operationId);
    if (!operation)
        return;
    if (operation->spec.resource.isEmpty()) {
        Q_ASSERT(m_pendingNonResourceOperations > 0);
        --m_pendingNonResourceOperations;
    }
    const bool licenseResult = operation->spec.operation == QStringLiteral("keys.validate")
                               || operation->spec.operation == QStringLiteral("keys.status")
                               || operation->spec.operation == QStringLiteral("keys.lookup");
    if (operation->reply) {
        QNetworkReply *reply = operation->reply;
        operation->reply = nullptr;
        QObject::disconnect(reply, nullptr, this, nullptr);
        reply->abort();
        reply->deleteLater();
    }
    if (operation->timer) {
        operation->timer->stop();
        operation->timer->deleteLater();
        operation->timer = nullptr;
    }
    delete operation;
    if (m_refreshPending) {
        bool hasRefreshWaiters = false;
        for (auto it = m_operations.cbegin(); it != m_operations.cend(); ++it) {
            if (it.value()->awaitingRefresh) {
                hasRefreshWaiters = true;
                break;
            }
        }
        if (!hasRefreshWaiters) {
            m_refreshPending = false;
            m_refreshTimer.stop();
        }
    }
    if (m_shuttingDown)
        return;
    if (licenseResult) {
        deliverLicenseResult(operationId, result);
        ApiResult sanitized = result;
        sanitized.data.remove(QStringLiteral("access_key"));
        sanitized.data.remove(QStringLiteral("key"));
        emit requestFinished(operationId, sanitized);
        return;
    }
    emit requestFinished(operationId, result);
}

void ApiClient::finishFailure(quint64 operationId, ApiResult::Failure failure,
                              const QString &code, const QString &message)
{
    const auto it = m_operations.constFind(operationId);
    if (it == m_operations.cend())
        return;
    finish(operationId, failureResult(it.value(), failure, code, message));
}

void ApiClient::finishStale(quint64 operationId)
{
    const auto it = m_operations.constFind(operationId);
    if (it == m_operations.cend())
        return;
    ApiResult result = failureResult(it.value(), ApiResult::Failure::Stale,
                                     QStringLiteral("stale_response"),
                                     tr("A NEWER REQUEST SUPERSEDED THIS RESPONSE"));
    result.stale = true;
    finish(operationId, result);
}

void ApiClient::beginRefresh(quint64 operationId, const ApiResult &unauthorizedResult)
{
    const auto it = m_operations.find(operationId);
    if (it == m_operations.end())
        return;
    Operation *operation = it.value();
    operation->awaitingRefresh = true;
    operation->unauthorizedResult = unauthorizedResult;
    if (m_refreshPending)
        return;
    m_refreshPending = true;
    m_refreshEpoch = m_tokenEpoch;
    m_refreshTimer.start(refreshTimeoutMs);
    emit refreshRequired(m_refreshEpoch);
}

void ApiClient::resolveRefresh()
{
    if (!m_refreshPending || m_bearerToken.isEmpty())
        return;
    m_refreshPending = false;
    m_refreshTimer.stop();
    const QList<quint64> ids = m_operations.keys();
    for (const quint64 id : ids) {
        const auto it = m_operations.find(id);
        if (it == m_operations.end() || !it.value()->awaitingRefresh)
            continue;
        it.value()->awaitingRefresh = false;
        QTimer::singleShot(0, this, [this, id]() { dispatch(id); });
    }
}

QString ApiClient::localizedError(const QString &code, int httpStatus) const
{
    if (code == QLatin1String("rate_limited") || httpStatus == 429)
        return tr("TOO MANY ATTEMPTS — PLEASE WAIT");
    if (code == QLatin1String("insufficient_credits") || httpStatus == 402)
        return tr("INSUFFICIENT CREDITS");
    if (code == QLatin1String("unauthorized") || httpStatus == 401)
        return tr("AUTHENTICATION FAILED");
    if (code == QLatin1String("forbidden") || httpStatus == 403)
        return tr("THIS ACTION IS NOT ALLOWED");
    if (code == QLatin1String("not_found") || httpStatus == 404)
        return tr("NOT FOUND");
    if (code == QLatin1String("bad_request") || httpStatus == 400)
        return tr("INVALID REQUEST");
    if (code == QLatin1String("conflict") || httpStatus == 409)
        return tr("CONFLICT — PLEASE TRY AGAIN");
    if (code == QLatin1String("internal") || httpStatus >= 500)
        return tr("SERVER ERROR — PLEASE TRY AGAIN LATER");
    return tr("REQUEST FAILED (HTTP %1)").arg(httpStatus);
}

void ApiClient::shutdown()
{
    if (m_shuttingDown)
        return;
    m_shuttingDown = true;
    m_refreshTimer.stop();
    m_refreshPending = false;
    const QList<quint64> ids = m_operations.keys();
    for (const quint64 id : ids) {
        Operation *operation = m_operations.take(id);
        if (!operation)
            continue;
        if (operation->reply) {
            QObject::disconnect(operation->reply, nullptr, this, nullptr);
            operation->reply->abort();
            operation->reply->deleteLater();
        }
        if (operation->timer) {
            operation->timer->stop();
            operation->timer->deleteLater();
        }
        if (operation->spec.resource.isEmpty()) {
            Q_ASSERT(m_pendingNonResourceOperations > 0);
            --m_pendingNonResourceOperations;
        }
        delete operation;
    }
    m_pendingNonResourceOperations = 0;
    m_network.clearConnectionCache();
    QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
    m_bearerToken.clear();
    m_iceServers.clear();
    m_generations.clear();
}

quint64 ApiClient::registerAccount(const QString &email, const QString &password,
                                   const QString &displayName, bool acceptedTerms,
                                   const QString &referralCode)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.register");
    spec.path = endpointPath(QStringLiteral("/auth/register"));
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.timeoutMs = 45000;
    spec.body = {
        {QStringLiteral("email"), email.trimmed().toLower()},
        {QStringLiteral("password"), password},
        {QStringLiteral("display_name"), displayName.trimmed()},
        {QStringLiteral("accepted_terms"), acceptedTerms},
        {QStringLiteral("device_id"), m_deviceId},
    };
    const QString referral = referralCode.trimmed().toUpper();
    if (!referral.isEmpty())
        spec.body.insert(QStringLiteral("referral_code"), referral);
    if (email.trimmed().isEmpty() || password.toUtf8().size() < 8
        || password.toUtf8().size() > 72 || !acceptedTerms)
        spec.validationError = tr("REGISTRATION DETAILS ARE INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::requestOtpCode(const QString &email)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.otp.request");
    spec.path = endpointPath(QStringLiteral("/auth/otp/request"));
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.timeoutMs = 45000;
    spec.body = {
        {QStringLiteral("email"), email.trimmed().toLower()},
    };
    if (email.trimmed().isEmpty())
        spec.validationError = tr("EMAIL IS REQUIRED");
    return enqueue(std::move(spec));
}

quint64 ApiClient::verifyOtpCode(const QString &email, const QString &code)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.otp.verify");
    spec.path = endpointPath(QStringLiteral("/auth/otp/verify"));
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.timeoutMs = 45000;
    spec.body = {
        {QStringLiteral("email"), email.trimmed().toLower()},
        {QStringLiteral("code"), code.trimmed()},
        {QStringLiteral("device_id"), m_deviceId},
    };
    if (email.trimmed().isEmpty() || code.trimmed().isEmpty())
        spec.validationError = tr("EMAIL AND CODE ARE REQUIRED");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchGoogleAuthStatus()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("auth.google.status");
    spec.path = endpointPath(QStringLiteral("/auth/oauth/google/status"));
    spec.hasBody = false;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.timeoutMs = 20000;
    return enqueue(std::move(spec));
}

quint64 ApiClient::startGoogleAuth()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("auth.google.start");
    spec.path = endpointPath(QStringLiteral("/auth/oauth/google/start"));
    spec.hasBody = false;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.timeoutMs = 20000;
    return enqueue(std::move(spec));
}

quint64 ApiClient::pollGoogleAuth(const QString &state)
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("auth.google.poll");
    spec.path = endpointPath(QStringLiteral("/auth/oauth/google/poll"));
    spec.query = {{QStringLiteral("state"), state.trimmed()}};
    spec.hasBody = false;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.timeoutMs = 20000;
    if (state.trimmed().isEmpty())
        spec.validationError = tr("GOOGLE SIGN-IN STATE IS REQUIRED");
    return enqueue(std::move(spec));
}

quint64 ApiClient::exchangeGoogleAuth(const QString &ticket, const QString &verifier)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.google.exchange");
    spec.path = endpointPath(QStringLiteral("/auth/oauth/google/exchange"));
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.timeoutMs = 45000;
    spec.body = {
        {QStringLiteral("ticket"), ticket.trimmed()},
        {QStringLiteral("verifier"), verifier.trimmed()},
        {QStringLiteral("device_id"), m_deviceId},
    };
    if (ticket.trimmed().isEmpty() || verifier.trimmed().isEmpty())
        spec.validationError = tr("GOOGLE SIGN-IN CREDENTIALS ARE REQUIRED");
    return enqueue(std::move(spec));
}

quint64 ApiClient::login(const QString &email, const QString &password)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.login");
    spec.path = endpointPath(QStringLiteral("/auth/login"));
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.timeoutMs = 45000;
    spec.body = {
        {QStringLiteral("email"), email.trimmed().toLower()},
        {QStringLiteral("password"), password},
        {QStringLiteral("device_id"), m_deviceId},
    };
    if (email.trimmed().isEmpty() || password.isEmpty())
        spec.validationError = tr("EMAIL AND PASSWORD ARE REQUIRED");
    return enqueue(std::move(spec));
}

quint64 ApiClient::refreshSession(const QString &refreshToken)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.refresh");
    spec.path = endpointPath(QStringLiteral("/auth/refresh"));
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.body = {{QStringLiteral("refresh_token"), refreshToken}};
    if (refreshToken.trimmed().isEmpty())
        spec.validationError = tr("REFRESH TOKEN IS REQUIRED");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchCurrentUser()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("auth.me");
    spec.path = endpointPath(QStringLiteral("/auth/me"));
    spec.resource = QStringLiteral("auth.me");
    return enqueue(std::move(spec));
}

quint64 ApiClient::requestPasswordReset(const QString &email)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.password_reset_request");
    spec.path = endpointPath(QStringLiteral("/auth/password-reset-request"));
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.body = {{QStringLiteral("email"), email.trimmed().toLower()}};
    if (email.trimmed().isEmpty())
        spec.validationError = tr("EMAIL IS REQUIRED");
    return enqueue(std::move(spec));
}

quint64 ApiClient::resetPassword(const QString &token, const QString &password,
                                 const QString &email)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.password_reset");
    spec.path = endpointPath(QStringLiteral("/auth/password-reset"));
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.body = {
        {QStringLiteral("token"), token},
        {QStringLiteral("password"), password},
    };
    if (!email.trimmed().isEmpty())
        spec.body.insert(QStringLiteral("email"), email.trimmed().toLower());
    if (token.trimmed().size() < 16 || password.toUtf8().size() < 8
        || password.toUtf8().size() > 72)
        spec.validationError = tr("PASSWORD RESET DETAILS ARE INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::logout(const QString &refreshToken)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.logout");
    spec.path = endpointPath(QStringLiteral("/auth/logout"));
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.body = {{QStringLiteral("refresh_token"), refreshToken}};
    if (refreshToken.trimmed().isEmpty())
        spec.validationError = tr("REFRESH TOKEN IS REQUIRED");
    return enqueue(std::move(spec));
}

quint64 ApiClient::logoutAll()
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.logout_all");
    spec.path = endpointPath(QStringLiteral("/auth/logout_all"));
    return enqueue(std::move(spec));
}

quint64 ApiClient::exportAccount()
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.export");
    spec.path = endpointPath(QStringLiteral("/auth/export"));
    spec.timeoutMs = 45000;
    return enqueue(std::move(spec));
}

quint64 ApiClient::deleteAccount()
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("auth.delete");
    spec.path = endpointPath(QStringLiteral("/auth/delete_account"));
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchBootstrap()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("bootstrap");
    spec.path = endpointPath(QStringLiteral("/bootstrap"));
    spec.resource = QStringLiteral("bootstrap");
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchHealth()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("health");
    spec.path = endpointPath(QStringLiteral("/health"));
    spec.resource = QStringLiteral("health");
    spec.timeoutMs = 15000;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::ping()
{
    return fetchHealth();
}

quint64 ApiClient::fetchPlatformSettings()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("settings.platform");
    spec.path = endpointPath(QStringLiteral("/settings/platform-settings"));
    spec.resource = QStringLiteral("settings.platform");
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchPaymentGatewaySettings()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("settings.payment_gateway");
    spec.path = endpointPath(QStringLiteral("/settings/payment-gateway"));
    spec.resource = QStringLiteral("settings.payment_gateway");
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchCryptoSettings()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("settings.crypto");
    spec.path = endpointPath(QStringLiteral("/settings/crypto"));
    spec.resource = QStringLiteral("settings.crypto");
    spec.arrayField = QStringLiteral("coins");
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchStreamingAvailability()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("settings.streaming_availability");
    spec.path = endpointPath(QStringLiteral("/settings/streaming-availability"));
    spec.resource = QStringLiteral("settings.streaming_availability");
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchEngineReadiness()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("settings.engine_readiness");
    spec.path = endpointPath(QStringLiteral("/settings/engine-key"));
    spec.resource = QStringLiteral("settings.engine_readiness");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchDashboardNotification()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("settings.dashboard_notification");
    spec.path = endpointPath(QStringLiteral("/settings/dashboard-notification"));
    spec.resource = QStringLiteral("settings.dashboard_notification");
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchPlans()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("settings.plans");
    spec.path = endpointPath(QStringLiteral("/settings/plans"));
    spec.resource = QStringLiteral("settings.plans");
    spec.arrayField = QStringLiteral("plans");
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchActivationPlans()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("settings.activation_plans");
    spec.path = endpointPath(QStringLiteral("/settings/activation-plans"));
    spec.resource = QStringLiteral("settings.activation_plans");
    spec.arrayField = QStringLiteral("plans");
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::checkUpdate(const QString &platform)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("update.check");
    spec.path = endpointPath(QStringLiteral("/update/check"));
    spec.resource = QStringLiteral("update.check");
    spec.hasBody = true;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    spec.body = {
        {QStringLiteral("version"), m_appVersion},
        {QStringLiteral("platform"), platform.trimmed().isEmpty()
                                         ? QSysInfo::productType()
                                         : platform.trimmed()},
    };
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchCatalog()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("catalog");
    spec.path = endpointPath(QStringLiteral("/catalog"));
    spec.resource = QStringLiteral("catalog");
    spec.rootShape = RootShape::Array;
    spec.timeoutMs = 15000;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchIceServers()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("webrtc.ice");
    spec.path = endpointPath(QStringLiteral("/webrtc/ice-servers"));
    spec.resource = QStringLiteral("webrtc.ice");
    spec.arrayField = QStringLiteral("iceServers");
    spec.timeoutMs = 15000;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchCharacters()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("characters.list");
    spec.path = endpointPath(QStringLiteral("/characters/mine"));
    spec.resource = QStringLiteral("characters.list");
    spec.arrayField = QStringLiteral("characters");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchCharacter(const QString &characterId)
{
    const QString normalizedId = characterId.trimmed();
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("characters.read");
    spec.path = endpointPath(QStringLiteral("/characters/mine/") + encodedSegment(normalizedId));
    spec.resource = QStringLiteral("characters.item.") + normalizedId;
    spec.objectField = QStringLiteral("character");
    if (normalizedId.isEmpty() || normalizedId.size() > 256)
        spec.validationError = tr("CHARACTER ID IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::createCharacter(const QString &name, const QString &prompt,
                                   const QString &imageUrl)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("characters.create");
    spec.path = endpointPath(QStringLiteral("/characters/mine"));
    spec.objectField = QStringLiteral("character");
    spec.hasBody = true;
    spec.body = {
        {QStringLiteral("name"), name.trimmed()},
        {QStringLiteral("prompt"), prompt.trimmed()},
    };
    const QString image = imageUrl.trimmed();
    if (!image.isEmpty())
        spec.body.insert(QStringLiteral("image_url"), image);
    if (name.trimmed().isEmpty() || name.trimmed().size() > 100
        || prompt.trimmed().isEmpty() || prompt.trimmed().size() > 4000
        || (!image.isEmpty() && !validImageUrl(image)))
        spec.validationError = tr("CHARACTER DETAILS ARE INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::updateCharacter(const QString &characterId, const QVariantMap &changes)
{
    const QString normalizedId = characterId.trimmed();
    RequestSpec spec;
    spec.method = QByteArray("PUT");
    spec.operation = QStringLiteral("characters.update");
    spec.path = endpointPath(QStringLiteral("/characters/mine/") + encodedSegment(normalizedId));
    spec.resource = QStringLiteral("characters.item.") + normalizedId;
    spec.objectField = QStringLiteral("character");
    spec.hasBody = true;
    bool valid = !normalizedId.isEmpty() && normalizedId.size() <= 256;
    bool hasChanges = false;
    for (const QString &field : {QStringLiteral("name"), QStringLiteral("prompt")}) {
        if (!changes.contains(field))
            continue;
        hasChanges = true;
        const QVariant value = changes.value(field);
        const QString text = value.toString().trimmed();
        const qsizetype maximum = field == QLatin1String("name") ? 100 : 4000;
        if (value.typeId() != QMetaType::QString || text.isEmpty() || text.size() > maximum)
            valid = false;
        else
            spec.body.insert(field, text);
    }
    if (changes.contains(QStringLiteral("is_favorite"))) {
        hasChanges = true;
        const QVariant value = changes.value(QStringLiteral("is_favorite"));
        if (value.typeId() != QMetaType::Bool)
            valid = false;
        else
            spec.body.insert(QStringLiteral("is_favorite"), value.toBool());
    }
    if (changes.contains(QStringLiteral("image_url"))) {
        hasChanges = true;
        const QVariant value = changes.value(QStringLiteral("image_url"));
        if (value.isNull() || !value.isValid()) {
            spec.body.insert(QStringLiteral("image_url"), QJsonValue::Null);
        } else {
            const QString image = value.toString().trimmed();
            if (value.typeId() != QMetaType::QString || !validImageUrl(image))
                valid = false;
            else
                spec.body.insert(QStringLiteral("image_url"), image);
        }
    }
    if (!valid || !hasChanges)
        spec.validationError = tr("CHARACTER CHANGES ARE INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::deleteCharacter(const QString &characterId)
{
    const QString normalizedId = characterId.trimmed();
    RequestSpec spec;
    spec.method = QByteArray("DELETE");
    spec.operation = QStringLiteral("characters.delete");
    spec.path = endpointPath(QStringLiteral("/characters/mine/") + encodedSegment(normalizedId));
    spec.resource = QStringLiteral("characters.item.") + normalizedId;
    if (normalizedId.isEmpty() || normalizedId.size() > 256)
        spec.validationError = tr("CHARACTER ID IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchCreditsBalance()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("credits.balance");
    spec.path = endpointPath(QStringLiteral("/credits/balance"));
    spec.resource = QStringLiteral("credits.balance");
    spec.timeoutMs = 15000;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchCreditLedger()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("credits.ledger");
    spec.path = endpointPath(QStringLiteral("/credits/ledger"));
    spec.resource = QStringLiteral("credits.ledger");
    spec.rootShape = RootShape::Array;
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchLedger()
{
    return fetchCreditLedger();
}

quint64 ApiClient::fetchPaymentPackages()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("payments.packages");
    spec.path = endpointPath(QStringLiteral("/payments/packages"));
    spec.resource = QStringLiteral("payments.packages");
    spec.arrayField = QStringLiteral("packages");
    spec.timeoutMs = 15000;
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::createPaymentOrder(const QString &packageKey, const QString &provider,
                                      const QString &currency, const QString &payCurrency,
                                      const QVariantMap &flutterwaveCard)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("payments.orders.create");
    spec.path = endpointPath(QStringLiteral("/payments/orders"));
    spec.timeoutMs = 45000;
    spec.hasBody = true;
    spec.body = {
        {QStringLiteral("package_key"), packageKey.trimmed()},
        {QStringLiteral("provider"), provider.trimmed()},
        {QStringLiteral("device_id"), m_deviceId},
    };
    if (!currency.trimmed().isEmpty())
        spec.body.insert(QStringLiteral("currency"), currency.trimmed());
    if (!payCurrency.trimmed().isEmpty())
        spec.body.insert(QStringLiteral("pay_currency"), payCurrency.trimmed());
    // Flutterwave v4 has no hosted checkout: POST /payments/orders REQUIRES
    // the card fields when provider == "flutterwave" (see
    // backend/src/services/flutterwave_v4.rs). The fields are PLAINTEXT and
    // travel over the existing TLS API call; the backend encrypts them
    // AES-256-GCM server-side under FLUTTERWAVE_ENCRYPTION_KEY (the merchant
    // key never ships to this device) and drops them after forwarding. The
    // shape is validated before it leaves this process.
    if (provider.trimmed().toLower() == QLatin1String("flutterwave")) {
        if (CardFieldValidation::isWireReady(flutterwaveCard)) {
            QJsonObject card{
                {QStringLiteral("card_number"),
                 flutterwaveCard.value(QStringLiteral("card_number")).toString()},
                {QStringLiteral("expiry_month"),
                 flutterwaveCard.value(QStringLiteral("expiry_month")).toString()},
                {QStringLiteral("expiry_year"),
                 flutterwaveCard.value(QStringLiteral("expiry_year")).toString()},
                {QStringLiteral("cvv"),
                 flutterwaveCard.value(QStringLiteral("cvv")).toString()},
            };
            spec.body.insert(QStringLiteral("flutterwave_card"), card);
        } else {
            // Fail closed instead of burning a server round-trip on a 400.
            spec.validationError = tr("THE CARD PAYMENT COULD NOT BE PREPARED. RE-ENTER THE CARD DETAILS.");
        }
    }
    if (packageKey.trimmed().isEmpty() || packageKey.trimmed().size() > 128
        || provider.trimmed().isEmpty() || provider.trimmed().size() > 64)
        spec.validationError = tr("PAYMENT ORDER DETAILS ARE INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::verifyPaymentOrder(const QString &orderId, const QString &reference)
{
    const QString normalizedId = orderId.trimmed();
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("payments.orders.verify");
    spec.path = endpointPath(QStringLiteral("/payments/orders/verify"));
    spec.resource = QStringLiteral("payments.order.") + normalizedId;
    spec.timeoutMs = 45000;
    spec.hasBody = true;
    spec.body = {{QStringLiteral("order_id"), normalizedId}};
    if (!reference.trimmed().isEmpty())
        spec.body.insert(QStringLiteral("reference"), reference.trimmed());
    if (normalizedId.isEmpty() || normalizedId.size() > 256)
        spec.validationError = tr("ORDER ID IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchPaymentOrder(const QString &orderId)
{
    const QString normalizedId = orderId.trimmed();
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("payments.orders.status");
    spec.path = endpointPath(QStringLiteral("/payments/orders/") + encodedSegment(normalizedId));
    spec.resource = QStringLiteral("payments.order.") + normalizedId;
    spec.timeoutMs = 45000;
    if (normalizedId.isEmpty() || normalizedId.size() > 256)
        spec.validationError = tr("ORDER ID IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchOrderStatus(const QString &orderId)
{
    return fetchPaymentOrder(orderId);
}

quint64 ApiClient::cancelPaymentOrder(const QString &orderId)
{
    const QString normalizedId = orderId.trimmed();
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("payments.orders.cancel");
    spec.path = endpointPath(QStringLiteral("/payments/orders/cancel"));
    spec.resource = QStringLiteral("payments.order.") + normalizedId;
    spec.hasBody = true;
    spec.body = {{QStringLiteral("order_id"), normalizedId}};
    if (normalizedId.isEmpty() || normalizedId.size() > 256)
        spec.validationError = tr("ORDER ID IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchKeyStatus(const QString &key)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("keys.status");
    spec.path = endpointPath(QStringLiteral("/keys/status"));
    spec.resource = QStringLiteral("keys.status");
    spec.hasBody = true;
    const QString normalized = key.trimmed().toUpper();
    if (!normalized.isEmpty())
        spec.body.insert(QStringLiteral("key"), normalized);
    spec.body.insert(QStringLiteral("device_id"), m_deviceId);
    if (normalized.size() > 256)
        spec.validationError = tr("LICENSE KEY IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::lookupKey(const QString &key)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("keys.lookup");
    spec.path = endpointPath(QStringLiteral("/keys/lookup"));
    spec.resource = QStringLiteral("keys.lookup");
    spec.hasBody = true;
    const QString normalized = key.trimmed().toUpper();
    if (!normalized.isEmpty())
        spec.body.insert(QStringLiteral("key"), normalized);
    spec.body.insert(QStringLiteral("device_id"), m_deviceId);
    if (normalized.size() > 256)
        spec.validationError = tr("LICENSE KEY IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::validateKey(const QString &key)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("keys.validate");
    spec.path = endpointPath(QStringLiteral("/keys/validate"));
    spec.hasBody = true;
    const QString normalized = key.trimmed().toUpper();
    spec.body = {
        {QStringLiteral("key"), normalized},
        {QStringLiteral("device_id"), m_deviceId},
    };
    if (normalized.isEmpty() || normalized.size() > 256 || m_deviceId.isEmpty())
        spec.validationError = tr("LICENSE KEY AND DEVICE ID ARE REQUIRED");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchLicenseStatus(const QString &key)
{
    return fetchKeyStatus(key);
}

quint64 ApiClient::lookupLicenseKey(const QString &key)
{
    return lookupKey(key);
}

quint64 ApiClient::activateLicenseKey(const QString &key)
{
    return validateKey(key);
}

quint64 ApiClient::createSupportTicket(const QString &subject, const QString &message)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("support.tickets.create");
    spec.path = endpointPath(QStringLiteral("/support/tickets"));
    spec.hasBody = true;
    spec.body = {
        {QStringLiteral("subject"), subject.trimmed()},
        {QStringLiteral("message"), message.trimmed()},
    };
    if (subject.trimmed().isEmpty() || subject.trimmed().size() > 200
        || message.trimmed().isEmpty() || message.trimmed().size() > 4000)
        spec.validationError = tr("SUPPORT SUBJECT AND MESSAGE ARE INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchApiKeys()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("user.api_keys.list");
    spec.path = endpointPath(QStringLiteral("/user/api-keys/list"));
    spec.resource = QStringLiteral("user.api_keys");
    spec.arrayField = QStringLiteral("keys");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchAutoTopUpConfig()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("user.auto_top_up.get");
    spec.path = endpointPath(QStringLiteral("/user/auto-top-up"));
    spec.resource = QStringLiteral("user.auto_top_up");
    return enqueue(std::move(spec));
}

quint64 ApiClient::updateAutoTopUp(bool enabled, double threshold, double amount)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("user.auto_top_up.set");
    spec.path = endpointPath(QStringLiteral("/user/auto-top-up"));
    spec.resource = QStringLiteral("user.auto_top_up");
    spec.hasBody = true;
    spec.body.insert(QStringLiteral("enabled"), enabled);
    spec.body.insert(QStringLiteral("threshold"), threshold > 0.0 ? threshold : 50.0);
    spec.body.insert(QStringLiteral("amount"), amount > 0.0 ? amount : 0.0);
    return enqueue(std::move(spec));
}

quint64 ApiClient::requestRefund(const QString &orderId, const QString &reason)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("user.refund");
    spec.path = endpointPath(QStringLiteral("/user/refund"));
    spec.resource = QStringLiteral("user.refund");
    spec.hasBody = true;
    const QString trimmedReason = reason.trimmed();
    const QString trimmedOrder = orderId.trimmed();
    if (!trimmedOrder.isEmpty())
        spec.body.insert(QStringLiteral("order_id"), trimmedOrder);
    if (!trimmedReason.isEmpty())
        spec.body.insert(QStringLiteral("reason"), trimmedReason);
    if (trimmedReason.isEmpty() || trimmedReason.size() > 2000)
        spec.validationError = tr("REFUND REASON MUST BE BETWEEN 1 AND 2000 CHARACTERS");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchDownloads()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("downloads.list");
    spec.path = endpointPath(QStringLiteral("/downloads/list"));
    spec.resource = QStringLiteral("downloads.list");
    spec.arrayField = QStringLiteral("downloads");
    return enqueue(std::move(spec));
}

quint64 ApiClient::startStreamingSession(const QString &model, const QString &characterId,
                                         const QString &tier, const QString &existingSessionId)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("streaming.session_start");
    spec.path = endpointPath(QStringLiteral("/streaming/session-start"));
    spec.resource = QStringLiteral("streaming.session_start");
    spec.hasBody = true;
    spec.body = {
        {QStringLiteral("model"), model.trimmed()},
        {QStringLiteral("character_id"), characterId.trimmed()},
        {QStringLiteral("tier"), tier.trimmed()},
    };
    const QString normalizedExistingId = existingSessionId.trimmed();
    if (!normalizedExistingId.isEmpty())
        spec.body.insert(QStringLiteral("session_id"), normalizedExistingId);
    const QString normalizedTier = tier.trimmed();
    if (model.trimmed().isEmpty() || model.trimmed().size() > 64
        || characterId.size() > 64 || normalizedExistingId.size() > 128
        || (!existingSessionId.isEmpty() && normalizedExistingId.isEmpty())
        || (normalizedTier != QLatin1String("standard") && normalizedTier != QLatin1String("hd")))
        spec.validationError = tr("STREAMING SESSION DETAILS ARE INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::endStreamingSession(const QString &sessionId, const QString &reason)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("streaming.session_end");
    spec.path = endpointPath(QStringLiteral("/streaming/end"));
    spec.hasBody = true;
    spec.body = {
        {QStringLiteral("session_id"), sessionId.trimmed()},
        {QStringLiteral("reason"), reason.trimmed()},
    };
    if (sessionId.trimmed().isEmpty() || sessionId.trimmed().size() > 128
        || reason.trimmed().isEmpty() || reason.trimmed().size() > 256)
        spec.validationError = tr("STREAMING SESSION ID OR REASON IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchBackgroundPresets()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("streaming.background_presets");
    spec.path = endpointPath(QStringLiteral("/streaming/background-presets"));
    spec.resource = QStringLiteral("streaming.background_presets");
    spec.arrayField = QStringLiteral("presets");
    spec.requiresAuth = false;
    spec.attachToken = false;
    spec.retryUnauthorized = false;
    return enqueue(std::move(spec));
}

quint64 ApiClient::selectBackground(const QString &presetId, const QString &prompt)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("streaming.background_select");
    spec.path = endpointPath(QStringLiteral("/streaming/background-select"));
    spec.resource = QStringLiteral("streaming.background_select");
    spec.hasBody = true;
    spec.body = {{QStringLiteral("preset_id"), presetId.trimmed()}};
    if (!prompt.trimmed().isEmpty())
        spec.body.insert(QStringLiteral("prompt"), prompt.trimmed());
    if (presetId.trimmed().isEmpty() || presetId.trimmed().size() > 64
        || prompt.trimmed().size() > 4000)
        spec.validationError = tr("BACKGROUND SELECTION IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchReferralCode()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("referral.my_code");
    spec.path = endpointPath(QStringLiteral("/referral/my-code"));
    spec.resource = QStringLiteral("referral.my_code");
    return enqueue(std::move(spec));
}

quint64 ApiClient::attachReferral(const QString &code)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("referral.attach");
    spec.path = endpointPath(QStringLiteral("/referral/attach"));
    spec.hasBody = true;
    const QString normalized = code.trimmed().toUpper();
    spec.body = {
        {QStringLiteral("referral_code"), normalized},
        {QStringLiteral("device_id"), m_deviceId},
    };
    const QByteArray ascii = normalized.toLatin1();
    bool valid = !ascii.isEmpty() && ascii.size() <= 32;
    for (const char character : ascii) {
        if ((character >= 'A' && character <= 'Z')
            || (character >= '0' && character <= '9'))
            continue;
        valid = false;
        break;
    }
    if (!valid)
        spec.validationError = tr("REFERRAL CODE IS INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::startRecording(const QVariantMap &payload)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("recording.start");
    spec.path = endpointPath(QStringLiteral("/recording/start"));
    spec.hasBody = true;
    bool valid = true;
    const QHash<QString, qsizetype> limits = {
        {QStringLiteral("path"), 4096},
        {QStringLiteral("source"), 128},
        {QStringLiteral("output_dir"), 4096},
        {QStringLiteral("extension"), 16},
        {QStringLiteral("character"), 128},
    };
    for (auto it = limits.cbegin(); it != limits.cend(); ++it) {
        if (!payload.contains(it.key()))
            continue;
        const QVariant value = payload.value(it.key());
        if (value.typeId() != QMetaType::QString || value.toString().size() > it.value()) {
            valid = false;
            continue;
        }
        spec.body.insert(it.key(), value.toString());
    }
    if (!valid)
        spec.validationError = tr("RECORDING DETAILS ARE INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::stopRecording(const QString &reason, const QString &path)
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("recording.stop");
    spec.path = endpointPath(QStringLiteral("/recording/stop"));
    spec.hasBody = true;
    if (!reason.trimmed().isEmpty())
        spec.body.insert(QStringLiteral("reason"), reason.trimmed());
    if (!path.isEmpty())
        spec.body.insert(QStringLiteral("path"), path);
    if (reason.trimmed().size() > 256 || path.size() > 4096)
        spec.validationError = tr("RECORDING DETAILS ARE INVALID");
    return enqueue(std::move(spec));
}

quint64 ApiClient::finalizeRecording()
{
    RequestSpec spec;
    spec.method = QByteArray("POST");
    spec.operation = QStringLiteral("recording.finalize");
    spec.path = endpointPath(QStringLiteral("/recording/finalize"));
    return enqueue(std::move(spec));
}

quint64 ApiClient::fetchRecordingsDirectory()
{
    RequestSpec spec;
    spec.method = QByteArray("GET");
    spec.operation = QStringLiteral("recordings.directory");
    spec.path = endpointPath(QStringLiteral("/recordings/directory"));
    spec.resource = QStringLiteral("recordings.directory");
    return enqueue(std::move(spec));
}

QList<IceServer> ApiClient::iceServers() const
{
    return m_iceServers;
}
