#include "BillingModel.h"

#include "services/ApiClient.h"

#include <QRegularExpression>
#include <QSet>
#include <QUrl>
#include <QUrlQuery>

namespace {

// Server-issued secrets that must never enter the client order state, the
// order signals, or the persisted pending order. The billing service can
// return a one-time access key or a provider access code alongside an order;
// neither is a purchase detail the desktop client needs to keep.
const QSet<QString> &secretOrderFields()
{
    static const QSet<QString> fields = {
        QStringLiteral("access_key"), QStringLiteral("access_key_plain"),
        QStringLiteral("provider_access_code"), QStringLiteral("api_key"),
        QStringLiteral("client_secret"), QStringLiteral("admin_secret"),
        QStringLiteral("secret"), QStringLiteral("token"), QStringLiteral("refresh_token"),
        QStringLiteral("password"), QStringLiteral("private_key"),
        QStringLiteral("session_token")
    };
    return fields;
}

QString normalizedProviderName(const QString &provider)
{
    const QString value = provider.trimmed().toLower();
    if (value == QLatin1String("crypto") || value == QLatin1String("usdt"))
        return QStringLiteral("nowpayments");
    if (value.size() > 32 || value.isEmpty())
        return {};
    for (const QChar character : value) {
        if (!character.isLetterOrNumber() && character != QLatin1Char('-') && character != QLatin1Char('_'))
            return {};
    }
    return value;
}

bool gatewayProviderConfigured(const QSettings &settings, const QString &provider)
{
    return settings.value(QStringLiteral("billing/gateway/") + provider, true).toBool();
}

QVariantList configuredCatalogProviders(const QSettings &settings, const QVariant &providers)
{
    QVariantList configured;
    QSet<QString> seen;
    for (const QVariant &value : providers.toList()) {
        const QString provider = normalizedProviderName(value.toString());
        if (provider.isEmpty() || seen.contains(provider)
            || !gatewayProviderConfigured(settings, provider)) {
            continue;
        }
        seen.insert(provider);
        configured.append(value);
    }
    return configured;
}

}

BillingModel::OrderState BillingModel::orderState() const { return m_orderState; }

QString BillingModel::orderStateName() const
{
    switch (m_orderState) {
    case Idle: return QStringLiteral("idle");
    case Creating: return QStringLiteral("creating");
    case Pending: return QStringLiteral("pending");
    case Returning: return QStringLiteral("returning");
    case Verifying: return QStringLiteral("verifying");
    case Paid: return QStringLiteral("paid");
    case Provisioning: return QStringLiteral("provisioning");
    case Provisioned: return QStringLiteral("provisioned");
    case Cancelling: return QStringLiteral("cancelling");
    case Cancelled: return QStringLiteral("cancelled");
    case Failed: return QStringLiteral("failed");
    case Expired: return QStringLiteral("expired");
    case Refunded: return QStringLiteral("refunded");
    case Error: return QStringLiteral("error");
    }
    return QStringLiteral("unknown");
}

QString BillingModel::orderStatus() const
{
    const QString status = m_activeOrder.value(QStringLiteral("status")).toString();
    return status.isEmpty() ? orderStateName() : status;
}

QVariantMap BillingModel::activeOrder() const { return m_activeOrder; }
QString BillingModel::currentOrderId() const
{
    const QString id = m_activeOrder.value(QStringLiteral("order_id")).toString();
    return id.isEmpty() ? m_pendingOrderId : id;
}
QString BillingModel::pendingOrderId() const { return m_pendingOrderId; }
QString BillingModel::pendingProviderRef() const { return m_pendingProviderRef; }

QVariantMap BillingModel::pendingOrder() const
{
    if (!m_activeOrder.isEmpty())
        return m_activeOrder;
    return QVariantMap{
        {QStringLiteral("order_id"), m_pendingOrderId},
        {QStringLiteral("id"), m_pendingOrderId},
        {QStringLiteral("reference"), m_pendingProviderRef},
        {QStringLiteral("provider_ref"), m_pendingProviderRef}
    };
}

bool BillingModel::pendingOrderRestored() const { return m_pendingOrderRestored; }
bool BillingModel::pendingDeepLink() const { return m_pendingDeepLink; }
bool BillingModel::paymentPending() const { return !m_pendingOrderId.isEmpty(); }
bool BillingModel::orderBusy() const
{
    for (const Request &request : std::as_const(m_requests)) {
        if (request.kind != RequestKind::Balance && request.kind != RequestKind::Packages
            && request.kind != RequestKind::Ledger)
            return true;
    }
    return false;
}
bool BillingModel::canVerify() const
{
    return m_api && !m_shuttingDown && !m_pendingOrderId.isEmpty() && !orderBusy()
        && !isTerminalStatus(orderStatus());
}
bool BillingModel::canCancel() const
{
    const QString status = orderStatus().trimmed().toLower();
    // The billing service only accepts a cancellation while the stored order
    // status is "pending". An order that is still "creating" is rejected by the
    // service, so the action is not offered and no cancel request is sent; the
    // order becomes cancellable once the service reports it as pending.
    const bool cancellable = status.isEmpty() || status == QStringLiteral("idle")
        || status == QStringLiteral("pending")
        || status == QStringLiteral("returning") || status == QStringLiteral("error");
    return m_api && !m_shuttingDown && !m_pendingOrderId.isEmpty() && !orderBusy() && cancellable;
}
QString BillingModel::authorizationUrl() const { return safeAuthorizationUrl(m_activeOrder); }
QString BillingModel::payAddress() const { return m_activeOrder.value(QStringLiteral("pay_address")).toString(); }
double BillingModel::payAmount() const { return m_activeOrder.value(QStringLiteral("pay_amount")).toDouble(); }
QString BillingModel::payCurrency() const { return m_activeOrder.value(QStringLiteral("pay_currency")).toString(); }
QString BillingModel::network() const { return m_activeOrder.value(QStringLiteral("network")).toString(); }
QString BillingModel::cryptoStatus() const { return m_activeOrder.value(QStringLiteral("crypto_status")).toString(); }

QString BillingModel::paymentError() const { return m_paymentError; }
QString BillingModel::paymentErrorCode() const { return m_paymentErrorCode; }
int BillingModel::paymentErrorStatus() const { return m_paymentErrorStatus; }
quint64 BillingModel::paymentErrorOperationId() const { return m_paymentErrorOperationId; }
bool BillingModel::paymentErrorRetryable() const { return m_paymentErrorRetryable; }
bool BillingModel::hasPaymentError() const { return !m_paymentErrorCode.isEmpty() || !m_paymentError.isEmpty(); }
QVariantMap BillingModel::paymentErrorDetails() const { return m_paymentErrorDetails; }

bool BillingModel::autoTopUpSupported() const { return m_api && !m_shuttingDown; }
bool BillingModel::refundsSupported() const { return m_api && !m_shuttingDown; }
bool BillingModel::billingPortalSupported() const { return false; }
bool BillingModel::receiptsSupported() const { return false; }
QString BillingModel::autoTopUpUnavailableReason() const { return tr("AUTOMATIC TOP-UP IS NOT AVAILABLE WITH THIS BILLING SERVICE."); }
QString BillingModel::refundsUnavailableReason() const { return tr("SELF-SERVICE REFUNDS ARE NOT AVAILABLE WITH THIS BILLING SERVICE."); }
QString BillingModel::billingPortalUnavailableReason() const { return tr("A HOSTED BILLING PORTAL IS NOT AVAILABLE WITH THIS BILLING SERVICE."); }

bool BillingModel::isValidOrderId(const QString &orderId)
{
    static const QRegularExpression expression(QStringLiteral("^[A-Za-z0-9_-]{1,128}$"));
    return expression.match(orderId.trimmed()).hasMatch();
}

bool BillingModel::isValidProviderReference(const QString &reference)
{
    static const QRegularExpression expression(QStringLiteral("^[A-Za-z0-9_-]{1,256}$"));
    return expression.match(reference.trimmed()).hasMatch();
}

bool BillingModel::isTerminalStatus(const QString &status)
{
    static const QSet<QString> statuses = {
        QStringLiteral("provisioned"), QStringLiteral("cancelled"), QStringLiteral("failed"),
        QStringLiteral("expired"), QStringLiteral("refunded")
    };
    return statuses.contains(status.trimmed().toLower());
}

bool BillingModel::createOrder(const QString &provider, const QString &currency,
                               const QString &payCurrency, const QVariantMap &flutterwaveCard)
{
    if (m_customSelected) {
        setPaymentError(QStringLiteral("custom_unavailable"), customUnavailableReason());
        return false;
    }
    if (!canCheckout()) {
        setPaymentError(QStringLiteral("checkout_unavailable"), checkoutUnavailableReason());
        return false;
    }
    const QString selectedProvider = provider.trimmed().isEmpty() ? m_selectedProvider : provider.trimmed();
    if (!providerAvailable(selectedProvider)) {
        setPaymentError(QStringLiteral("provider_unavailable"), tr("THE SELECTED PAYMENT PROVIDER IS UNAVAILABLE."));
        return false;
    }
    const bool flutterwaveSelected = selectedProvider.compare(QLatin1String("flutterwave"), Qt::CaseInsensitive) == 0;
    // v4 has no hosted checkout: a Flutterwave order REQUIRES the card fields.
    // Fail fast here (before any network call) so the card form's error state
    // stays the user-visible one. The fields are PLAINTEXT and the backend
    // encrypts them server-side; the merchant key never ships to this device.
    if (flutterwaveSelected && !CardFieldValidation::isWireReady(flutterwaveCard)) {
        setPaymentError(QStringLiteral("flutterwave_card_required"),
                        tr("ENTER THE CARD DETAILS TO PAY WITH FLUTTERWAVE."));
        setOrderState(Error);
        return false;
    }
    clearCompletedOrder();
    clearPaymentError();
    setOrderState(Creating);
    const quint64 operationId = m_api->createPaymentOrder(selectedFixedPackageKey(), selectedProvider,
                                                          currency.isEmpty() ? m_currency : currency,
                                                          payCurrency, flutterwaveCard);
    if (operationId == 0) {
        setPaymentError(QStringLiteral("create_failed"), tr("THE PAYMENT ORDER COULD NOT BE STARTED."));
        setOrderState(Error);
        return false;
    }
    trackRequest(operationId, RequestKind::Create, currentOrderId());
    return true;
}

bool BillingModel::checkout(const QString &provider, const QString &currency,
                            const QString &payCurrency, const QVariantMap &flutterwaveCard)
{
    return createOrder(provider, currency, payCurrency, flutterwaveCard);
}

QVariantMap BillingModel::validateFlutterwaveCard(const QString &cardNumber,
                                                 const QString &expiryMonth,
                                                 const QString &expiryYear, const QString &cvv)
{
    // Plaintext exists only inside this call: validate + normalize in the
    // validation helper and hand back the plaintext field map (or a stable
    // error code). Nothing here is logged, persisted, or echoed back as card
    // data. Encryption is the backend's job — no key material exists here.
    QString errorCode;
    const QVariantMap card = CardFieldValidation::collectCard(cardNumber, expiryMonth, expiryYear, cvv,
                                                             &errorCode);
    QVariantMap result;
    if (card.isEmpty()) {
        result.insert(QStringLiteral("ok"), false);
        result.insert(QStringLiteral("error"),
                       errorCode.isEmpty() ? QStringLiteral("card_number") : errorCode);
        return result;
    }
    result.insert(QStringLiteral("ok"), true);
    result.insert(QStringLiteral("card"), card);
    return result;
}

bool BillingModel::verifyOrder(const QString &orderId, const QString &reference)
{
    const QString id = orderId.trimmed().isEmpty() ? currentOrderId() : orderId.trimmed();
    if (!m_api || m_shuttingDown || !isValidOrderId(id) || id != m_pendingOrderId || !canVerify())
        return false;
    clearPaymentError();
    pausePollTimer();
    setOrderState(Verifying);
    const QString ref = isValidProviderReference(reference.trimmed())
        ? reference.trimmed() : m_pendingProviderRef;
    const quint64 operationId = m_api->verifyPaymentOrder(id, ref);
    if (operationId == 0) {
        setPaymentError(QStringLiteral("verify_failed"), tr("PAYMENT VERIFICATION COULD NOT BE STARTED."));
        setOrderState(Error);
        return false;
    }
    setPendingIdentity(id, ref, m_pendingDeepLink);
    trackRequest(operationId, RequestKind::Verify, id);
    return true;
}

bool BillingModel::verifyPaymentOrder(const QString &orderId, const QString &reference)
{
    return verifyOrder(orderId, reference);
}

bool BillingModel::fetchOrderStatus(const QString &orderId)
{
    const QString id = orderId.trimmed().isEmpty() ? currentOrderId() : orderId.trimmed();
    if (!m_api || m_shuttingDown || !isValidOrderId(id) || orderBusy()
        || (!m_pendingOrderId.isEmpty() && id != m_pendingOrderId)) {
        return false;
    }
    if (m_pendingOrderId.isEmpty())
        clearCompletedOrder();
    clearPaymentError();
    pausePollTimer();
    setPendingIdentity(id, m_pendingProviderRef, m_pendingDeepLink);
    const quint64 operationId = m_api->fetchOrderStatus(id);
    if (operationId == 0) {
        setPaymentError(QStringLiteral("status_failed"), tr("THE PAYMENT STATUS REQUEST COULD NOT BE STARTED."));
        setOrderState(Error);
        return false;
    }
    trackRequest(operationId, RequestKind::Status, id);
    setOrderState(Returning);
    return true;
}

bool BillingModel::refreshOrderStatus(const QString &orderId)
{
    return fetchOrderStatus(orderId);
}

bool BillingModel::cancelOrder(const QString &orderId)
{
    const QString id = orderId.trimmed().isEmpty() ? currentOrderId() : orderId.trimmed();
    if (!m_api || m_shuttingDown || !isValidOrderId(id) || id != m_pendingOrderId || !canCancel())
        return false;
    clearPaymentError();
    pausePollTimer();
    setOrderState(Cancelling);
    const quint64 operationId = m_api->cancelPaymentOrder(id);
    if (operationId == 0) {
        setPaymentError(QStringLiteral("cancel_failed"), tr("THE PAYMENT COULD NOT BE CANCELLED."));
        setOrderState(Error);
        return false;
    }
    trackRequest(operationId, RequestKind::Cancel, id);
    return true;
}

bool BillingModel::cancelPaymentOrder(const QString &orderId)
{
    return cancelOrder(orderId);
}

bool BillingModel::handleDeepLink(const QString &orderIdOrUrl, const QString &reference)
{
    QString id = orderIdOrUrl.trimmed();
    QString ref = reference.trimmed();
    if (id.contains(QStringLiteral("://"))) {
        const QUrl url(id, QUrl::StrictMode);
        if (!url.isValid() || url.scheme().compare(QStringLiteral("omegamorph"), Qt::CaseInsensitive) != 0
            || !url.userInfo().isEmpty() || url.port() != -1) {
            return false;
        }
        const QString path = url.path(QUrl::FullyDecoded);
        if (url.host().compare(QStringLiteral("payment"), Qt::CaseInsensitive) == 0) {
            id = path.startsWith(QLatin1Char('/')) ? path.mid(1) : QString();
        } else if (url.host().isEmpty() && path.startsWith(QStringLiteral("/payment/"))) {
            id = path.mid(QStringLiteral("/payment/").size());
        } else {
            return false;
        }
        if (ref.isEmpty()) {
            const QUrlQuery query(url);
            ref = query.queryItemValue(QStringLiteral("reference"), QUrl::FullyDecoded).trimmed();
            if (ref.isEmpty())
                ref = query.queryItemValue(QStringLiteral("trxref"), QUrl::FullyDecoded).trimmed();
        }
    }
    if (m_shuttingDown || !isValidOrderId(id)
        || (!m_pendingOrderId.isEmpty() && id != m_pendingOrderId)) {
        return false;
    }
    // A provider reference is only usable when it matches the shape the
    // billing service issues. An unusable one is dropped so the order is
    // resolved by id instead of sending unverified data to the server.
    if (!isValidProviderReference(ref))
        ref.clear();
    if (m_pendingOrderId.isEmpty())
        clearCompletedOrder();
    setPendingIdentity(id, ref, true);
    setOrderState(Returning);
    emit paymentReturnHandled(id);
    if (orderBusy())
        return true;
    return ref.isEmpty() ? fetchOrderStatus(id) : verifyOrder(id, ref);
}

bool BillingModel::handlePaymentReturn(const QString &orderIdOrUrl, const QString &reference)
{
    return handleDeepLink(orderIdOrUrl, reference);
}

bool BillingModel::resumePendingOrder()
{
    return !m_pendingOrderId.isEmpty() && fetchOrderStatus(m_pendingOrderId);
}

void BillingModel::clearCompletedOrder()
{
    ++m_orderGeneration;
    if (m_orderGeneration == 0)
        ++m_orderGeneration;
    stopPolling();
    cancelOrderRequests();
    m_activeOrder.clear();
    m_pendingOrderId.clear();
    m_pendingProviderRef.clear();
    m_pendingDeepLink = false;
    m_pendingOrderRestored = false;
    m_pollExhausted = false;
    m_checkoutRequestedOrderId.clear();
    if (m_pollCount != 0) {
        m_pollCount = 0;
        emit pollCountChanged();
    }
    clearPendingPersistence();
    clearPaymentError();
    setOrderState(Idle);
    emit orderChanged();
    emit pendingOrderChanged();
    emitPollingChanged();
}

void BillingModel::handleApiResult(quint64 operationId, const ApiResult &result)
{
    const auto request = takeRequest(operationId);
    if (!request)
        return;
    // A balance or package snapshot is dropped when a newer external update
    // for the same resource (for example a live balance push) was applied
    // while the request was in flight. The newest value always wins.
    const bool supersededSnapshot =
        (request->kind == RequestKind::Balance && request->snapshotEpoch != m_balanceEpoch)
        || (request->kind == RequestKind::Packages && request->snapshotEpoch != m_packagesEpoch);
    if (supersededSnapshot) {
        notifyRequestState(request->kind);
        return;
    }
    if (isOrderRequest(request->kind)
        && (request->generation != m_orderGeneration
            || (request->kind != RequestKind::Create && request->orderId != m_pendingOrderId))) {
        notifyRequestState(request->kind);
        return;
    }
    switch (request->kind) {
    case RequestKind::Balance:
        handleBalanceResult(result);
        break;
    case RequestKind::Packages:
        handlePackagesResult(result);
        break;
    case RequestKind::Ledger:
        handleLedgerResult(result);
        break;
    case RequestKind::AutoTopUp:
        handleAutoTopUpResult(result);
        break;
    case RequestKind::Refund:
        handleRefundResult(result);
        break;
    case RequestKind::Create:
    case RequestKind::Verify:
    case RequestKind::Status:
    case RequestKind::Cancel:
    case RequestKind::Poll:
        handleOrderResult(*request, result);
        break;
    }
    notifyRequestState(request->kind);
}

void BillingModel::handleBalanceResult(const ApiResult &result)
{
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        setBalanceError(resultMessage(result));
        emit loadErrorOccurred(QStringLiteral("balance"), errorDetails(result));
        return;
    }
    if (!applyBalanceUpdate(result.data))
        setBalanceError(tr("THE BALANCE RESPONSE WAS INVALID."));
    else
        setBalanceError(QString());
}

void BillingModel::handlePackagesResult(const ApiResult &result)
{
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        setPackagesError(resultMessage(result));
        emit loadErrorOccurred(QStringLiteral("packages"), errorDetails(result));
        return;
    }
    QVariantMap catalog = result.data;
    if (!catalog.contains(QStringLiteral("packages")) && !result.items.isEmpty())
        catalog.insert(QStringLiteral("packages"), result.items);
    const QVariant providerValue = catalog.value(QStringLiteral("providers"));
    if (catalog.contains(QStringLiteral("providers"))
        && (providerValue.metaType().id() == QMetaType::QVariantList
            || providerValue.metaType().id() == QMetaType::QStringList)) {
        catalog.insert(QStringLiteral("providers"),
                       configuredCatalogProviders(m_settings, providerValue));
    }
    if (!applyPackages(catalog))
        setPackagesError(tr("THE PACKAGE RESPONSE WAS INVALID."));
    else
        setPackagesError(QString());
}

void BillingModel::handleOrderResult(const Request &request, const ApiResult &result)
{
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        handleOrderFailure(request, result);
        return;
    }
    if (!applyOrderPayload(request, result.data)) {
        setPaymentError(QStringLiteral("invalid_response"), tr("THE PAYMENT RESPONSE WAS INVALID."),
                        result.httpStatus, result.operationId, false);
        setOrderState(Error);
        emit orderFailed(paymentErrorDetails());
        if (m_pollRequested)
            stopPolling();
    }
}

void BillingModel::handleOrderFailure(const Request &request, const ApiResult &result)
{
    if (result.stale || result.cancelled)
        return;
    setPaymentError(result);
    setOrderState(Error);
    emit orderFailed(errorDetails(result));
    if (!m_pendingOrderId.isEmpty() && m_pollRequested) {
        if (resultRetryable(result))
            scheduleNextPoll(&result);
        else
            stopPolling();
    }
    Q_UNUSED(request)
}

bool BillingModel::applyOrderPayload(const Request &request, const QVariantMap &payload)
{
    if (request.kind == RequestKind::Create) {
        // A create response must carry the server-issued order id itself. The
        // previous selection map holds the package key under "id"; without
        // this check a malformed response would adopt the package key as the
        // order id and persist a phantom pending payment.
        QVariantMap source = payload;
        if (payload.value(QStringLiteral("order")).metaType().id() == QMetaType::QVariantMap)
            source.insert(payload.value(QStringLiteral("order")).toMap());
        QString payloadId = source.value(QStringLiteral("order_id")).toString().trimmed();
        if (payloadId.isEmpty())
            payloadId = source.value(QStringLiteral("_id")).toString().trimmed();
        if (payloadId.isEmpty())
            payloadId = source.value(QStringLiteral("id")).toString().trimmed();
        if (!isValidOrderId(payloadId))
            return false;
    }
    const QVariantMap previous = request.kind == RequestKind::Create ? currentSelection() : m_activeOrder;
    const QVariantMap order = normalizedOrder(payload, previous);
    if (order.isEmpty())
        return false;
    const QString id = order.value(QStringLiteral("order_id")).toString().trimmed();
    if (!isValidOrderId(id) || (!request.orderId.isEmpty() && request.orderId != id))
        return false;
    const QString status = order.value(QStringLiteral("status")).toString().trimmed().toLower();
    static const QSet<QString> validStatuses = {
        QStringLiteral("creating"), QStringLiteral("pending"), QStringLiteral("paid"),
        QStringLiteral("provisioning"), QStringLiteral("provisioned"), QStringLiteral("cancelled"),
        QStringLiteral("failed"), QStringLiteral("expired"), QStringLiteral("refunded")
    };
    if (!validStatuses.contains(status))
        return false;

    setActiveOrder(order);
    clearPaymentError();
    OrderState nextState = Pending;
    if (status == QStringLiteral("paid"))
        nextState = Paid;
    else if (status == QStringLiteral("provisioning"))
        nextState = Provisioning;
    else if (status == QStringLiteral("provisioned"))
        nextState = Provisioned;
    else if (status == QStringLiteral("cancelled"))
        nextState = Cancelled;
    else if (status == QStringLiteral("failed"))
        nextState = Failed;
    else if (status == QStringLiteral("expired"))
        nextState = Expired;
    else if (status == QStringLiteral("refunded"))
        nextState = Refunded;

    const bool terminal = isTerminalStatus(status);
    if (status == QStringLiteral("provisioned")
        && order.value(QStringLiteral("balance")).metaType().id() == QMetaType::QVariantMap) {
        applyBalanceUpdate(order.value(QStringLiteral("balance")).toMap());
    }
    if (terminal)
        completeTerminalOrder(nextState);
    else
        setOrderState(nextState);

    if (request.kind == RequestKind::Create)
        emit orderCreated(order);
    else
        emit orderUpdated(order);

    if (terminal) {
        if (nextState == Provisioned) {
            emit orderProvisioned(order);
            refreshBalance();
            refreshLedger();
        } else if (nextState == Cancelled) {
            emit orderCancelled(order);
        } else {
            emit orderFailed(order);
        }
        return true;
    }

    const QString checkoutUrl = safeAuthorizationUrl(order);
    if (request.kind == RequestKind::Create && !checkoutUrl.isEmpty()
        && m_checkoutRequestedOrderId != id) {
        m_checkoutRequestedOrderId = id;
        emit checkoutRequested(checkoutUrl);
    }
    scheduleNextPoll();
    return true;
}

QVariantMap BillingModel::normalizedOrder(const QVariantMap &payload, const QVariantMap &previous) const
{
    QVariantMap result = previous;
    result.insert(payload);
    if (payload.value(QStringLiteral("order")).metaType().id() == QMetaType::QVariantMap)
        result.insert(payload.value(QStringLiteral("order")).toMap());
    result.remove(QStringLiteral("order"));
    QString id = result.value(QStringLiteral("order_id")).toString().trimmed();
    if (id.isEmpty())
        id = result.value(QStringLiteral("_id")).toString().trimmed();
    if (id.isEmpty())
        id = result.value(QStringLiteral("id")).toString().trimmed();
    result.insert(QStringLiteral("order_id"), id);
    result.insert(QStringLiteral("id"), id);
    QString reference = result.value(QStringLiteral("reference")).toString();
    if (reference.isEmpty())
        reference = result.value(QStringLiteral("provider_ref")).toString();
    // A provider reference is only kept when it matches the shape the billing
    // service issues; anything else is dropped instead of being stored in the
    // order state, emitted in order signals, or persisted.
    if (!isValidProviderReference(reference))
        reference.clear();
    result.insert(QStringLiteral("reference"), reference);
    result.insert(QStringLiteral("provider_ref"), reference);
    if (result.value(QStringLiteral("provisioned")).toBool())
        result.insert(QStringLiteral("status"), QStringLiteral("provisioned"));
    result.insert(QStringLiteral("status"), result.value(QStringLiteral("status")).toString().trimmed().toLower());
    // Server-issued secrets never enter the client order state, the order
    // signals, or the persisted pending order.
    for (const QString &field : secretOrderFields())
        result.remove(field);
    return result;
}

void BillingModel::setOrderState(OrderState state)
{
    if (m_orderState != state) {
        m_orderState = state;
        emit orderStateChanged();
    }
    emit orderChanged();
    emit checkoutStateChanged();
}

void BillingModel::setActiveOrder(const QVariantMap &order)
{
    m_activeOrder = order;
    const QString id = order.value(QStringLiteral("order_id")).toString();
    if (!id.isEmpty())
        m_pendingOrderId = id;
    const QString reference = order.value(QStringLiteral("reference")).toString().trimmed();
    if (isValidProviderReference(reference))
        m_pendingProviderRef = reference;
    persistPendingOrder();
    emit orderChanged();
    emit pendingOrderChanged();
}

void BillingModel::setPendingIdentity(const QString &orderId, const QString &reference, bool deepLink)
{
    const QString id = orderId.trimmed();
    QString nextReference = reference.trimmed();
    if (nextReference.isEmpty() && id == m_pendingOrderId)
        nextReference = m_pendingProviderRef;
    if (!isValidProviderReference(nextReference))
        nextReference.clear();
    m_pendingOrderId = id;
    m_pendingProviderRef = nextReference;
    m_pendingDeepLink = deepLink;
    if (m_activeOrder.value(QStringLiteral("order_id")).toString() == id) {
        m_activeOrder.insert(QStringLiteral("reference"), nextReference);
        m_activeOrder.insert(QStringLiteral("provider_ref"), nextReference);
    }
    persistPendingOrder();
    emit pendingOrderChanged();
}

void BillingModel::persistPendingOrder()
{
    if (m_pendingOrderId.isEmpty()) {
        clearPendingPersistence();
        return;
    }
    // The restored order carries purchase details only. A balance snapshot and
    // any server-issued secret are transient response data and are never
    // written to the settings file.
    QVariantMap persisted = m_activeOrder;
    persisted.remove(QStringLiteral("balance"));
    for (const QString &field : secretOrderFields())
        persisted.remove(field);
    m_settings.setValue(QStringLiteral("billing/orderId"), m_pendingOrderId);
    m_settings.setValue(QStringLiteral("billing/providerRef"), m_pendingProviderRef);
    m_settings.setValue(QStringLiteral("billing/deepLink"), m_pendingDeepLink);
    m_settings.setValue(QStringLiteral("billing/order"), persisted);
    m_settings.sync();
}

void BillingModel::restorePendingOrder()
{
    const QString id = m_settings.value(QStringLiteral("billing/orderId")).toString().trimmed();
    if (!isValidOrderId(id))
        return;
    m_pendingOrderId = id;
    m_pendingProviderRef = m_settings.value(QStringLiteral("billing/providerRef")).toString().trimmed();
    if (!isValidProviderReference(m_pendingProviderRef))
        m_pendingProviderRef.clear();
    m_pendingDeepLink = m_settings.value(QStringLiteral("billing/deepLink")).toBool();
    m_activeOrder = m_settings.value(QStringLiteral("billing/order")).toMap();
    const QString storedId = m_activeOrder.value(QStringLiteral("order_id")).toString().trimmed();
    if (!m_activeOrder.isEmpty() && storedId != id)
        m_activeOrder.clear();
    if (m_activeOrder.isEmpty()) {
        m_activeOrder = normalizedOrder(QVariantMap{
            {QStringLiteral("order_id"), id},
            {QStringLiteral("reference"), m_pendingProviderRef},
            {QStringLiteral("status"), QStringLiteral("pending")}
        });
    } else {
        m_activeOrder = normalizedOrder(m_activeOrder);
    }
    if (isTerminalStatus(m_activeOrder.value(QStringLiteral("status")).toString())) {
        m_activeOrder.clear();
        m_pendingOrderId.clear();
        m_pendingProviderRef.clear();
        m_pendingDeepLink = false;
        clearPendingPersistence();
        return;
    }
    if (m_activeOrder.value(QStringLiteral("status")).toString().isEmpty())
        m_activeOrder.insert(QStringLiteral("status"), QStringLiteral("pending"));
    m_pendingOrderRestored = true;
    setOrderState(m_pendingDeepLink ? Returning : Pending);
    emit orderChanged();
    emit pendingOrderChanged();
}

void BillingModel::clearPendingPersistence()
{
    m_settings.remove(QStringLiteral("billing/orderId"));
    m_settings.remove(QStringLiteral("billing/providerRef"));
    m_settings.remove(QStringLiteral("billing/deepLink"));
    m_settings.remove(QStringLiteral("billing/order"));
    m_settings.sync();
}

void BillingModel::completeTerminalOrder(OrderState state)
{
    stopPolling();
    setOrderState(state);
    m_pendingOrderId.clear();
    m_pendingProviderRef.clear();
    m_pendingDeepLink = false;
    m_pendingOrderRestored = false;
    clearPendingPersistence();
    emit pendingOrderChanged();
}

void BillingModel::clearPaymentError()
{
    m_paymentError.clear();
    m_paymentErrorCode.clear();
    m_paymentErrorStatus = 0;
    m_paymentErrorOperationId = 0;
    m_paymentErrorRetryable = false;
    m_paymentErrorDetails.clear();
    emit paymentErrorChanged();
}

void BillingModel::setPaymentError(const QString &code, const QString &message, int status,
                                   quint64 operationId, bool retryable)
{
    m_paymentErrorCode = code;
    m_paymentError = message;
    m_paymentErrorStatus = status;
    m_paymentErrorOperationId = operationId;
    m_paymentErrorRetryable = retryable;
    m_paymentErrorDetails = QVariantMap{
        {QStringLiteral("code"), code},
        {QStringLiteral("message"), message},
        {QStringLiteral("httpStatus"), status},
        {QStringLiteral("operationId"), operationId},
        {QStringLiteral("retryable"), retryable}
    };
    emit paymentErrorChanged();
    emit paymentErrorOccurred(m_paymentErrorDetails);
}

void BillingModel::setPaymentError(const ApiResult &result)
{
    setPaymentError(result.code.isEmpty() ? QStringLiteral("request_failed") : result.code,
                    resultMessage(result), result.httpStatus, result.operationId, resultRetryable(result));
}

QVariantMap BillingModel::errorDetails(const ApiResult &result) const
{
    return QVariantMap{
        {QStringLiteral("code"), result.code},
        {QStringLiteral("message"), resultMessage(result)},
        {QStringLiteral("httpStatus"), result.httpStatus},
        {QStringLiteral("operationId"), result.operationId},
        {QStringLiteral("retryable"), resultRetryable(result)}
    };
}

QString BillingModel::resultMessage(const ApiResult &result) const
{
    if (!result.message.trimmed().isEmpty())
        return result.message.trimmed();
    return tr("THE BILLING REQUEST FAILED.");
}

bool BillingModel::resultRetryable(const ApiResult &result) const
{
    return result.failure == ApiResult::Failure::Transport || result.failure == ApiResult::Failure::Timeout
        || result.httpStatus == 408 || result.httpStatus == 429 || result.httpStatus >= 500;
}

void BillingModel::emitCheckoutStateChanged()
{
    emit checkoutStateChanged();
}

void BillingModel::emitPollingChanged()
{
    emit pollingChanged();
}

QString BillingModel::selectedFixedPackageKey() const
{
    return m_customSelected ? QString() : m_selectedPackageKey;
}

QVariantMap BillingModel::currentSelection() const
{
    QVariantMap selection = selectedPackage();
    selection.insert(QStringLiteral("provider"), m_selectedProvider);
    selection.insert(QStringLiteral("currency"), m_currency);
    return selection;
}

QString BillingModel::safeAuthorizationUrl(const QVariantMap &order) const
{
    static const QSet<QString> checkoutHosts = {
        QStringLiteral("checkout.paystack.com"),
        QStringLiteral("checkout.flutterwave.com"),
        QStringLiteral("www.nowpayments.io"),
        QStringLiteral("api.nowpayments.io"),
        QStringLiteral("nowpayments.io"),
    };
    const QString value = order.value(QStringLiteral("authorization_url")).toString();
    if (value.isEmpty())
        return {};
    const QUrl url(value, QUrl::StrictMode);
    if (!url.isValid() || !url.userInfo().isEmpty() || url.host().isEmpty())
        return {};
    const QString scheme = url.scheme().toLower();
    const QString host = url.host().toLower();
    const bool loopback = host == QStringLiteral("localhost")
        || host == QStringLiteral("127.0.0.1") || host == QStringLiteral("::1");
    if (loopback && (scheme == QStringLiteral("https") || scheme == QStringLiteral("http")))
        return url.toString(QUrl::FullyEncoded);
    if (scheme != QStringLiteral("https") || !checkoutHosts.contains(host))
        return {};
    return url.toString(QUrl::FullyEncoded);
}

void BillingModel::reset()
{
    clearCompletedOrder();
    clearPaymentError();
    setAutoTopUpError(QString());
    setRefundError(QString());
    m_shuttingDown = false;
}

void BillingModel::shutdown()
{
    if (m_shuttingDown)
        return;
    m_shuttingDown = true;
    stopPolling();
    cancelRequests({RequestKind::Balance, RequestKind::Packages, RequestKind::Ledger,
                    RequestKind::Create, RequestKind::Verify, RequestKind::Status,
                    RequestKind::Cancel, RequestKind::Poll, RequestKind::AutoTopUp,
                    RequestKind::Refund});
    finishRefreshSignals();
    emit orderStateChanged();
    emitCheckoutStateChanged();
    emitPollingChanged();
}
