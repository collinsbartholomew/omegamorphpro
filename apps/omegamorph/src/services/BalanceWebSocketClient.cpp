#include "BalanceWebSocketClient.h"

#include <QHostAddress>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkRequest>
#include <QRandomGenerator>
#include <QUrlQuery>
#include <QWebSocket>

#include <cmath>
#include <utility>

namespace {
constexpr qsizetype kMaxTextBytes = 64 * 1024;
constexpr quint64 kMaxWireMessageBytes = 128 * 1024;
constexpr qint64 kSocketReadBufferBytes = 256 * 1024;

struct ValidatedConfig {
    QUrl serverUrl;
    QString productId;
    QString accessToken;
    QString error;
    QString errorCode;

    bool ok() const { return errorCode.isEmpty(); }
};

bool validProductId(const QString &productId)
{
    if (productId.isEmpty() || productId.size() > 64)
        return false;
    const QByteArray chars = productId.toLatin1();
    if (chars.at(0) < 'a' || chars.at(0) > 'z')
        return false;
    for (const char c : chars) {
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-')
            continue;
        return false;
    }
    return true;
}

bool validBearerToken(const QString &token)
{
    if (token.isEmpty() || token.size() > 16384)
        return false;
    for (const QChar c : token) {
        if (c.isSpace() || c.unicode() < 0x20 || c.unicode() == 0x7f)
            return false;
    }
    return true;
}

bool loopbackHost(const QString &host)
{
    return host.compare(QStringLiteral("localhost"), Qt::CaseInsensitive) == 0
        || QHostAddress(host).isLoopback();
}

ValidatedConfig validateConfig(const QUrl &input, const QString &productId,
                               const QString &accessToken)
{
    ValidatedConfig result;
    result.productId = productId.trimmed();
    result.accessToken = accessToken.trimmed();
    if (!validProductId(result.productId)) {
        result.error = QStringLiteral("A valid product id is required");
        result.errorCode = QStringLiteral("invalid_product");
        return result;
    }
    if (!validBearerToken(result.accessToken)) {
        result.error = result.accessToken.isEmpty()
            ? QStringLiteral("A bearer token is required")
            : QStringLiteral("The bearer token is invalid");
        result.errorCode = result.accessToken.isEmpty() ? QStringLiteral("missing_token")
                                                        : QStringLiteral("invalid_token");
        return result;
    }

    QUrl url(input);
    const QString scheme = url.scheme().toLower();
    if (scheme == QLatin1String("http"))
        url.setScheme(QStringLiteral("ws"));
    else if (scheme == QLatin1String("https"))
        url.setScheme(QStringLiteral("wss"));
    else if (scheme != QLatin1String("ws") && scheme != QLatin1String("wss")) {
        result.error = QStringLiteral("The balance socket URL must use HTTP(S) or WS(S)");
        result.errorCode = QStringLiteral("invalid_url");
        return result;
    }
    if (!url.isValid() || url.host().isEmpty() || !url.userInfo().isEmpty()) {
        result.error = QStringLiteral("The balance socket URL is invalid");
        result.errorCode = QStringLiteral("invalid_url");
        return result;
    }
    if (url.scheme() == QLatin1String("ws") && !loopbackHost(url.host())) {
        result.error = QStringLiteral("Plaintext balance sockets are limited to loopback");
        result.errorCode = QStringLiteral("insecure_url");
        return result;
    }

    url.setPath(QStringLiteral("/api/v1/ws"));
    url.setFragment(QString());
    QUrlQuery query;
    query.addQueryItem(QStringLiteral("product"), result.productId);
    query.addQueryItem(QStringLiteral("frontend_id"), result.productId);
    url.setQuery(query);
    result.serverUrl = std::move(url);
    return result;
}

bool revisionValue(const QJsonObject &object, QString &revision, bool required)
{
    const auto value = object.value(QStringLiteral("config_revision"));
    if (value.isUndefined() || value.isNull()) {
        revision.clear();
        return !required;
    }
    if (value.isDouble()) {
        const double number = value.toDouble();
        if (!std::isfinite(number) || number < 0.0 || std::floor(number) != number
            || number > 9007199254740991.0) {
            return false;
        }
        revision = QString::number(static_cast<qint64>(number));
        return true;
    }
    if (!value.isString())
        return false;
    revision = value.toString().trimmed();
    if (revision.size() > 256)
        return false;
    return required ? !revision.isEmpty() : true;
}

bool numberValue(const QJsonObject &object, const QString &key, double &number, bool required)
{
    const auto value = object.value(key);
    if (value.isUndefined() || value.isNull()) {
        number = 0.0;
        return !required;
    }
    if (!value.isDouble())
        return false;
    number = value.toDouble();
    return std::isfinite(number);
}

QJsonObject envelope(const QString &type, const QString &productId, const QString &userId)
{
    return {
        {QStringLiteral("type"), type},
        {QStringLiteral("product"), productId},
        {QStringLiteral("user_id"), userId},
    };
}
} // namespace

BalanceWebSocketClient::BalanceWebSocketClient(QObject *parent)
    : QObject(parent)
{
    m_reconnectTimer.setSingleShot(true);
    m_connectTimer.setSingleShot(true);
    m_pongTimer.setSingleShot(true);
    m_pingTimer.setInterval(m_timing.pingIntervalMs);

    connect(&m_reconnectTimer, &QTimer::timeout, this, [this]() {
        if (m_active && !m_forceDisconnectLatched && !m_accessToken.isEmpty())
            openSocket();
    });
    connect(&m_connectTimer, &QTimer::timeout, this, [this]() {
        if (!m_socket)
            return;
        const bool waitingForHello = m_connected && !m_ready;
        failConnection(m_socket, m_generation,
                       waitingForHello ? QStringLiteral("Balance hello timed out")
                                       : QStringLiteral("Balance socket connection timed out"),
                       waitingForHello ? QStringLiteral("hello_timeout")
                                       : QStringLiteral("connect_timeout"));
    });
    connect(&m_pingTimer, &QTimer::timeout, this, &BalanceWebSocketClient::sendPing);
    connect(&m_pongTimer, &QTimer::timeout, this, [this]() {
        if (m_socket)
            failConnection(m_socket, m_generation, QStringLiteral("Balance pong timed out"),
                           QStringLiteral("pong_timeout"));
    });
}

BalanceWebSocketClient::~BalanceWebSocketClient()
{
    // Destruction can be triggered by one of our own lifecycle signals. Do not
    // emit a second lifecycle cascade while the object is being torn down.
    m_destroying = true;
    blockSignals(true);
    stop();
}

bool BalanceWebSocketClient::setTiming(const BalanceWebSocketTiming &timing)
{
    if (timing.connectTimeoutMs <= 0 || timing.helloTimeoutMs <= 0
        || timing.pingIntervalMs <= 0 || timing.pongTimeoutMs <= 0
        || timing.reconnectBaseDelayMs <= 0
        || timing.reconnectMaxDelayMs < timing.reconnectBaseDelayMs
        || !std::isfinite(timing.reconnectJitterRatio)
        || timing.reconnectJitterRatio < 0.0 || timing.reconnectJitterRatio > 1.0) {
        return false;
    }
    m_timing = timing;
    m_pingTimer.setInterval(m_timing.pingIntervalMs);
    return true;
}

bool BalanceWebSocketClient::start(const QUrl &apiBaseOrWebSocketUrl,
                                   const QString &productId, const QString &accessToken)
{
    const ValidatedConfig config = validateConfig(apiBaseOrWebSocketUrl, productId, accessToken);
    QPointer<BalanceWebSocketClient> lifetime(this);
    stop();
    if (!lifetime)
        return false;
    if (!config.ok()) {
        setError(config.error, config.errorCode);
        return false;
    }

    if (m_productId != config.productId) {
        m_productId = config.productId;
        emit productIdChanged();
        if (!lifetime)
            return false;
    }
    m_serverUrl = config.serverUrl;
    m_accessToken = config.accessToken;
    clearError();
    if (!lifetime)
        return false;
    setActive(true);
    if (!lifetime)
        return false;
    openSocket();
    return true;
}

void BalanceWebSocketClient::stop()
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    setActive(false);
    if (!lifetime)
        return;
    m_forceDisconnectLatched = false;
    setForceDisconnectReason({});
    if (!lifetime)
        return;
    setReconnectAttempt(0);
    if (!lifetime)
        return;
    closeSocket(true);
    if (!lifetime)
        return;
    clearError();
    if (!lifetime)
        return;
    setConnectionState(QStringLiteral("disconnected"));
}

void BalanceWebSocketClient::reconnect()
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    if (m_serverUrl.isEmpty() || m_accessToken.isEmpty()) {
        setError(QStringLiteral("Balance socket credentials are missing"),
                 QStringLiteral("missing_credentials"));
        return;
    }
    m_forceDisconnectLatched = false;
    setForceDisconnectReason({});
    if (!lifetime)
        return;
    setReconnectAttempt(0);
    if (!lifetime)
        return;
    clearError();
    if (!lifetime)
        return;
    setActive(true);
    if (!lifetime)
        return;
    openSocket();
}

void BalanceWebSocketClient::setAccessToken(const QString &accessToken)
{
    const QString token = accessToken.trimmed();
    QPointer<BalanceWebSocketClient> lifetime(this);
    if (token.isEmpty()) {
        m_accessToken.clear();
        stop();
        return;
    }
    if (!validBearerToken(token)) {
        stop();
        if (!lifetime)
            return;
        setError(QStringLiteral("The bearer token is invalid"), QStringLiteral("invalid_token"));
        return;
    }
    if (token == m_accessToken)
        return;

    m_accessToken = token;
    if (m_active) {
        m_forceDisconnectLatched = false;
        setForceDisconnectReason({});
        if (!lifetime)
            return;
        setReconnectAttempt(0);
        if (!lifetime)
            return;
        clearError();
        if (!lifetime)
            return;
        openSocket();
    }
}

void BalanceWebSocketClient::openSocket()
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    closeSocket(true);
    if (!lifetime)
        return;
    if (m_destroying || !m_active || m_forceDisconnectLatched || m_serverUrl.isEmpty()
        || m_accessToken.isEmpty()) {
        return;
    }

    // Own and tag the socket before notifying observers. A reconnect or delete
    // from connectionStateChanged must invalidate this invocation before it
    // can construct or open another socket.
    auto *socket = new QWebSocket(QString(), QWebSocketProtocol::VersionLatest, this);
    m_socket = socket;
    const quint64 generation = m_generation;
    socket->setReadBufferSize(kSocketReadBufferBytes);
    socket->setMaxAllowedIncomingFrameSize(kMaxWireMessageBytes);
    socket->setMaxAllowedIncomingMessageSize(kMaxWireMessageBytes);

    connect(socket, &QWebSocket::connected, this, [this, socket, generation]() {
        QPointer<BalanceWebSocketClient> callbackLifetime(this);
        if (socket != m_socket || generation != m_generation || !m_active)
            return;
        setConnected(true);
        if (!callbackLifetime || !isCurrentConnection(socket, generation))
            return;
        setConnectionState(QStringLiteral("connected"));
        if (callbackLifetime && isCurrentConnection(socket, generation))
            m_connectTimer.start(m_timing.helloTimeoutMs);
    });
    connect(socket, &QWebSocket::disconnected, this, [this, socket, generation]() {
        if (socket != m_socket || generation != m_generation)
            return;
        const QString reason = socket->closeReason();
        if (socket->closeCode() == QWebSocketProtocol::CloseCodePolicyViolated
            || reason.contains(QStringLiteral("revoked"), Qt::CaseInsensitive)) {
            handleRevocationClose(socket, generation, reason);
            return;
        }
        failConnection(socket, generation,
                       reason.isEmpty() ? QStringLiteral("Balance socket disconnected")
                                        : QStringLiteral("Balance socket disconnected: %1").arg(reason),
                       QStringLiteral("socket_closed"));
    });
    connect(socket, &QWebSocket::errorOccurred, this,
            [this, socket, generation](QAbstractSocket::SocketError) {
                if (socket != m_socket || generation != m_generation)
                    return;
                const QString detail = socket->errorString().trimmed();
                failConnection(socket, generation,
                               detail.isEmpty() ? QStringLiteral("Balance socket error") : detail,
                               QStringLiteral("socket_error"));
            });
    connect(socket, &QWebSocket::textMessageReceived, this,
            [this, socket, generation](const QString &message) {
                handleTextMessage(socket, generation, message);
            });
    connect(socket, &QWebSocket::binaryMessageReceived, this,
            [this, socket, generation](const QByteArray &) {
                if (socket == m_socket && generation == m_generation)
                    warnProtocol(QStringLiteral("binary_message"));
            });
    connect(socket, &QWebSocket::pong, this,
            [this, socket, generation](quint64, const QByteArray &) {
                if (socket != m_socket || generation != m_generation || !m_ready)
                    return;
                m_pongTimer.stop();
                emit pongReceived();
            });

    QNetworkRequest request(m_serverUrl);
    request.setRawHeader("Authorization", QByteArray("Bearer ") + m_accessToken.toUtf8());
    request.setRawHeader("X-Frontend-Id", m_productId.toUtf8());
    request.setRawHeader("X-Client-Product", m_productId.toUtf8());
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::ManualRedirectPolicy);
    m_connectTimer.start(m_timing.connectTimeoutMs);
    setConnectionState(QStringLiteral("connecting"));
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    socket->open(request);
}

void BalanceWebSocketClient::closeSocket(bool abortSocket)
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    ++m_generation;
    m_reconnectTimer.stop();
    m_connectTimer.stop();
    m_pingTimer.stop();
    m_pongTimer.stop();

    // Detach and dispose of the socket before any observer can reenter through
    // a state setter. This also gives reconnect a single unambiguous owner.
    QPointer<QWebSocket> socket = m_socket;
    m_socket = nullptr;
    if (socket) {
        QObject::disconnect(socket, nullptr, this, nullptr);
        if (abortSocket)
            socket->abort();
        else
            socket->close(QWebSocketProtocol::CloseCodeNormal);
        if (socket)
            socket->deleteLater();
    }
    if (!lifetime)
        return;

    setConnected(false);
    if (!lifetime)
        return;
    setReady(false);
    if (!lifetime)
        return;
    setUserId({});
}

void BalanceWebSocketClient::scheduleReconnect()
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    closeSocket(true);
    if (!lifetime)
        return;
    if (!m_active) {
        setConnectionState(QStringLiteral("disconnected"));
        return;
    }
    if (m_forceDisconnectLatched) {
        setConnectionState(QStringLiteral("force_disconnected"));
        return;
    }

    const int attempt = qMin(30, m_reconnectAttempt + 1);
    setReconnectAttempt(attempt);
    if (!lifetime || !m_active || m_forceDisconnectLatched)
        return;
    qint64 baseDelay = m_timing.reconnectBaseDelayMs;
    for (int index = 1; index < attempt && baseDelay < m_timing.reconnectMaxDelayMs; ++index)
        baseDelay = qMin<qint64>(m_timing.reconnectMaxDelayMs, baseDelay * 2);
    double delay = static_cast<double>(baseDelay);
    if (m_timing.reconnectJitterRatio > 0.0) {
        const double jitter = QRandomGenerator::global()->generateDouble() * 2.0 - 1.0;
        delay *= 1.0 + jitter * m_timing.reconnectJitterRatio;
    }
    const int delayMs = qMax(1, qRound(delay));
    setConnectionState(QStringLiteral("reconnecting"));
    if (!lifetime || !m_active || m_forceDisconnectLatched)
        return;
    emit reconnecting(attempt, delayMs);
    if (lifetime && m_active && !m_forceDisconnectLatched)
        m_reconnectTimer.start(delayMs);
}

void BalanceWebSocketClient::failConnection(QWebSocket *socket, quint64 generation,
                                            const QString &message, const QString &code)
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    if (socket != m_socket || generation != m_generation)
        return;
    setError(message, code);
    if (lifetime && socket == m_socket && generation == m_generation)
        scheduleReconnect();
}

void BalanceWebSocketClient::handleTextMessage(QWebSocket *socket, quint64 generation,
                                               const QString &message)
{
    if (socket != m_socket || generation != m_generation)
        return;
    const QByteArray payload = message.toUtf8();
    if (payload.size() > kMaxTextBytes) {
        warnProtocol(QStringLiteral("oversized_message"));
        return;
    }
    QJsonParseError parseError{};
    const QJsonDocument document = QJsonDocument::fromJson(payload, &parseError);
    if (parseError.error != QJsonParseError::NoError || !document.isObject()) {
        warnProtocol(QStringLiteral("malformed_json"));
        return;
    }
    const QJsonObject object = document.object();
    const QString type = object.value(QStringLiteral("type")).toString();
    if (type.isEmpty()) {
        warnProtocol(QStringLiteral("missing_type"));
        return;
    }
    if (type == QLatin1String("hello")) {
        handleHello(socket, generation, object);
        return;
    }
    if (type != QLatin1String("balance_update") && type != QLatin1String("config_update")
        && type != QLatin1String("force_disconnect") && type != QLatin1String("pong")
        && type != QLatin1String("ping")) {
        warnProtocol(QStringLiteral("unknown_type"));
        return;
    }
    if (!validateEnvelope(object))
        return;

    m_pongTimer.stop();
    if (type == QLatin1String("balance_update"))
        handleBalance(object);
    else if (type == QLatin1String("config_update"))
        handleConfigUpdate(socket, generation, object);
    else if (type == QLatin1String("force_disconnect"))
        handleForceDisconnect(socket, generation, object);
    else if (type == QLatin1String("pong"))
        emit pongReceived();
    else if (socket && socket->state() == QAbstractSocket::ConnectedState) {
        QJsonObject reply = envelope(QStringLiteral("pong"), m_productId, m_userId);
        socket->sendTextMessage(QString::fromUtf8(QJsonDocument(reply).toJson(QJsonDocument::Compact)));
    }
}

void BalanceWebSocketClient::handleHello(QWebSocket *socket, quint64 generation,
                                         const QJsonObject &object)
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    if (!isCurrentConnection(socket, generation))
        return;
    if (m_ready) {
        if (validateEnvelope(object))
            warnProtocol(QStringLiteral("duplicate_hello"));
        return;
    }
    if (!validateEnvelope(object, true))
        return;
    QString revision;
    if (!revisionValue(object, revision, false)) {
        warnProtocol(QStringLiteral("invalid_config_revision"));
        return;
    }
    const auto publicBaseValue = object.value(QStringLiteral("public_base_url"));
    if (!publicBaseValue.isUndefined() && !publicBaseValue.isNull() && !publicBaseValue.isString()) {
        warnProtocol(QStringLiteral("invalid_public_base_url"));
        return;
    }

    m_connectTimer.stop();
    m_pongTimer.stop();
    setUserId(object.value(QStringLiteral("user_id")).toString().trimmed());
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    setReady(true);
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    setConnected(true);
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    setReconnectAttempt(0);
    if (!lifetime)
        return;
    clearError();
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    setConnectionState(QStringLiteral("connected"));
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    m_pingTimer.start();
    emit helloReceived(revision, publicBaseValue.toString());
    if (lifetime && isCurrentConnection(socket, generation))
        emit bootstrapRefreshRequested(revision);
}

void BalanceWebSocketClient::handleBalance(const QJsonObject &object)
{
    double credit = 0.0;
    double bonus = 0.0;
    double total = 0.0;
    double creditsAlias = 0.0;
    if (!numberValue(object, QStringLiteral("credit_balance"), credit, true)
        || !numberValue(object, QStringLiteral("bonus_balance"), bonus, false)
        || !numberValue(object, QStringLiteral("total"), total, false)
        || !numberValue(object, QStringLiteral("credits"), creditsAlias, false)) {
        warnProtocol(QStringLiteral("invalid_balance"));
        return;
    }
    const bool hasTotal = object.contains(QStringLiteral("total"));
    const bool hasCreditsAlias = object.contains(QStringLiteral("credits"));
    if (!hasTotal && hasCreditsAlias)
        total = creditsAlias;
    else if (!hasTotal)
        total = credit + bonus;
    if (!std::isfinite(total)) {
        warnProtocol(QStringLiteral("invalid_balance"));
        return;
    }
    const auto planValue = object.value(QStringLiteral("plan"));
    if (!planValue.isUndefined() && !planValue.isNull() && !planValue.isString()) {
        warnProtocol(QStringLiteral("invalid_plan"));
        return;
    }

    QVariantMap balance{
        {QStringLiteral("product"), m_productId},
        {QStringLiteral("user_id"), m_userId},
        {QStringLiteral("credit_balance"), credit},
        {QStringLiteral("bonus_balance"), bonus},
        {QStringLiteral("total"), total},
        {QStringLiteral("credits"), total},
        {QStringLiteral("plan"), planValue.toString()},
    };
    emit balanceUpdated(balance);
}

void BalanceWebSocketClient::handleConfigUpdate(QWebSocket *socket, quint64 generation,
                                                const QJsonObject &object)
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    QString revision;
    if (!revisionValue(object, revision, true)) {
        warnProtocol(QStringLiteral("invalid_config_revision"));
        return;
    }
    const auto actionValue = object.value(QStringLiteral("action"));
    if (!actionValue.isUndefined() && !actionValue.isNull() && !actionValue.isString()) {
        warnProtocol(QStringLiteral("invalid_config_action"));
        return;
    }
    const QString action = actionValue.toString().isEmpty()
        ? QStringLiteral("refetch_bootstrap")
        : actionValue.toString();
    emit configUpdateReceived(revision, action);
    if (lifetime && isCurrentConnection(socket, generation))
        emit bootstrapRefreshRequested(revision);
}

void BalanceWebSocketClient::handleForceDisconnect(QWebSocket *socket, quint64 generation,
                                                   const QJsonObject &object)
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    const QString reason = object.value(QStringLiteral("reason")).toString().trimmed();
    if (reason.isEmpty() || reason.size() > 256) {
        warnProtocol(QStringLiteral("invalid_force_disconnect"));
        return;
    }
    m_forceDisconnectLatched = true;
    setForceDisconnectReason(reason);
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    setError(QStringLiteral("Balance socket force-disconnected: %1").arg(reason),
             QStringLiteral("force_disconnect"));
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    emit forceDisconnectReceived(reason);
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    closeSocket(true);
    if (!lifetime)
        return;
    setConnectionState(QStringLiteral("force_disconnected"));
}

void BalanceWebSocketClient::handleRevocationClose(QWebSocket *socket, quint64 generation,
                                                   const QString &reason)
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    const QString detail = reason.trimmed().isEmpty() ? QStringLiteral("session_revoked")
                                                     : reason.trimmed();
    m_forceDisconnectLatched = true;
    setForceDisconnectReason(detail);
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    warnProtocol(QStringLiteral("session_revoked"));
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    setError(QStringLiteral("Balance socket closed by policy: %1").arg(detail),
             QStringLiteral("session_revoked"));
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    emit forceDisconnectReceived(detail);
    if (!lifetime || !isCurrentConnection(socket, generation))
        return;
    closeSocket(true);
    if (!lifetime)
        return;
    setConnectionState(QStringLiteral("force_disconnected"));
}

bool BalanceWebSocketClient::validateEnvelope(const QJsonObject &object, bool hello)
{
    if (object.value(QStringLiteral("product")).toString() != m_productId) {
        warnProtocol(QStringLiteral("product_mismatch"));
        return false;
    }
    const QString userId = object.value(QStringLiteral("user_id")).toString().trimmed();
    if (hello) {
        if (userId.isEmpty() || userId.size() > 256) {
            warnProtocol(QStringLiteral("invalid_hello"));
            return false;
        }
        return true;
    }
    if (!m_ready) {
        warnProtocol(QStringLiteral("message_before_hello"));
        return false;
    }
    if (userId != m_userId) {
        warnProtocol(QStringLiteral("user_mismatch"));
        return false;
    }
    return true;
}

bool BalanceWebSocketClient::isCurrentConnection(const QWebSocket *socket,
                                                  quint64 generation) const
{
    return socket && socket == m_socket && generation == m_generation && m_active && !m_destroying;
}

void BalanceWebSocketClient::sendPing()
{
    if (!m_ready || !m_socket || m_socket->state() != QAbstractSocket::ConnectedState)
        return;
    const QJsonObject ping = envelope(QStringLiteral("ping"), m_productId, m_userId);
    m_socket->sendTextMessage(QString::fromUtf8(QJsonDocument(ping).toJson(QJsonDocument::Compact)));
    if (!m_pongTimer.isActive())
        m_pongTimer.start(m_timing.pongTimeoutMs);
}

void BalanceWebSocketClient::warnProtocol(const QString &reason)
{
    emit protocolWarning(reason);
}

void BalanceWebSocketClient::setActive(bool active)
{
    if (m_active == active)
        return;
    m_active = active;
    emit activeChanged();
}

void BalanceWebSocketClient::setConnected(bool connected)
{
    if (m_connected == connected)
        return;
    m_connected = connected;
    emit connectedChanged();
}

void BalanceWebSocketClient::setReady(bool ready)
{
    if (m_ready == ready)
        return;
    m_ready = ready;
    emit readyChanged();
}

void BalanceWebSocketClient::setConnectionState(const QString &state)
{
    if (m_connectionState == state)
        return;
    m_connectionState = state;
    emit connectionStateChanged();
}

void BalanceWebSocketClient::setUserId(const QString &userId)
{
    if (m_userId == userId)
        return;
    m_userId = userId;
    emit userIdChanged();
}

void BalanceWebSocketClient::setError(const QString &message, const QString &code)
{
    QPointer<BalanceWebSocketClient> lifetime(this);
    const bool changed = m_lastError != message || m_lastErrorCode != code;
    m_lastError = message;
    m_lastErrorCode = code;
    if (changed)
        emit lastErrorChanged();
    if (!lifetime)
        return;
    if (!message.isEmpty())
        emit errorOccurred(message, code);
}

void BalanceWebSocketClient::clearError()
{
    if (m_lastError.isEmpty() && m_lastErrorCode.isEmpty())
        return;
    m_lastError.clear();
    m_lastErrorCode.clear();
    emit lastErrorChanged();
}

void BalanceWebSocketClient::setForceDisconnectReason(const QString &reason)
{
    if (m_forceDisconnectReason == reason)
        return;
    m_forceDisconnectReason = reason;
    emit forceDisconnectReasonChanged();
}

void BalanceWebSocketClient::setReconnectAttempt(int attempt)
{
    if (m_reconnectAttempt == attempt)
        return;
    m_reconnectAttempt = attempt;
    emit reconnectAttemptChanged();
}
