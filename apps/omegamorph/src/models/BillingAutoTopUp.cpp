#include "BillingModel.h"

#include "services/ApiClient.h"

#include <utility>

// Auto top-up settings (GET/POST /user/auto-top-up) and refund requests
// (POST /user/refund). Both flows live in their own translation unit next to
// the other resource handlers so the order/polling logic stays separate.

quint64 BillingModel::refreshAutoTopUp()
{
    if (!m_api || m_shuttingDown) {
        setAutoTopUpError(tr("THE BILLING SERVICE IS NOT CONFIGURED."));
        return 0;
    }
    if (const quint64 active = activeRequestId(RequestKind::AutoTopUp))
        return active;
    setAutoTopUpError(QString());
    const quint64 operationId = m_api->fetchAutoTopUpConfig();
    if (operationId == 0) {
        setAutoTopUpError(tr("THE AUTO TOP-UP REQUEST COULD NOT BE STARTED."));
        return 0;
    }
    trackRequest(operationId, RequestKind::AutoTopUp);
    return operationId;
}

bool BillingModel::saveAutoTopUp(bool enabled, double threshold, double amount)
{
    if (!m_api || m_shuttingDown) {
        setAutoTopUpError(tr("THE BILLING SERVICE IS NOT CONFIGURED."));
        return false;
    }
    if (const quint64 active = activeRequestId(RequestKind::AutoTopUp)) {
        if (m_api)
            m_api->cancelOperation(active);
        m_requests.remove(active);
    }
    setAutoTopUpError(QString());
    const quint64 operationId = m_api->updateAutoTopUp(enabled, threshold, amount);
    if (operationId == 0) {
        setAutoTopUpError(tr("THE AUTO TOP-UP UPDATE COULD NOT BE STARTED."));
        return false;
    }
    trackRequest(operationId, RequestKind::AutoTopUp);
    return true;
}

bool BillingModel::requestRefund(const QString &orderId, const QString &reason)
{
    if (!m_api || m_shuttingDown) {
        setRefundError(tr("THE BILLING SERVICE IS NOT CONFIGURED."));
        return false;
    }
    const QString trimmed = reason.trimmed();
    if (trimmed.isEmpty() || trimmed.size() > 2000) {
        setRefundError(tr("A REFUND REASON OF 1 TO 2000 CHARACTERS IS REQUIRED."));
        return false;
    }
    if (const quint64 active = activeRequestId(RequestKind::Refund)) {
        if (m_api)
            m_api->cancelOperation(active);
        m_requests.remove(active);
    }
    setRefundError(QString());
    const quint64 operationId = m_api->requestRefund(orderId, trimmed);
    if (operationId == 0) {
        setRefundError(tr("THE REFUND REQUEST COULD NOT BE STARTED."));
        return false;
    }
    trackRequest(operationId, RequestKind::Refund, orderId.trimmed());
    return true;
}

void BillingModel::handleAutoTopUpResult(const ApiResult &result)
{
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        setAutoTopUpError(resultMessage(result));
        emit loadErrorOccurred(QStringLiteral("auto_top_up"), errorDetails(result));
        return;
    }
    if (!applyAutoTopUp(result.data))
        setAutoTopUpError(tr("THE AUTO TOP-UP RESPONSE WAS INVALID."));
    else
        setAutoTopUpError(QString());
}

void BillingModel::handleRefundResult(const ApiResult &result)
{
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        setRefundError(resultMessage(result));
        emit loadErrorOccurred(QStringLiteral("refund"), errorDetails(result));
        return;
    }
    setRefundError(QString());
    const QString serverMessage = result.serverMessage.isEmpty()
            ? result.data.value(QStringLiteral("message")).toString()
            : result.serverMessage;
    emit refundSucceeded(serverMessage.isEmpty()
            ? tr("REFUND REQUEST SUBMITTED. WE'LL REVIEW IT SHORTLY.")
            : serverMessage);
}

bool BillingModel::applyAutoTopUp(const QVariantMap &payload)
{
    if (payload.isEmpty())
        return false;
    if (payload.contains(QStringLiteral("enabled"))) {
        const bool enabled = payload.value(QStringLiteral("enabled")).toBool();
        if (enabled != m_autoTopUpEnabled) {
            m_autoTopUpEnabled = enabled;
        }
    }
    const QVariant thresholdValue = payload.value(QStringLiteral("threshold"));
    bool thresholdOk = false;
    const double threshold = thresholdValue.toDouble(&thresholdOk);
    if (thresholdOk && threshold >= 0.0)
        m_autoTopUpThreshold = threshold;
    const QVariant amountValue = payload.value(QStringLiteral("amount"));
    bool amountOk = false;
    const double amount = amountValue.toDouble(&amountOk);
    if (amountOk && amount >= 0.0)
        m_autoTopUpAmount = amount;
    m_autoTopUpLoaded = true;
    emit autoTopUpChanged();
    return true;
}

void BillingModel::setAutoTopUpError(const QString &error)
{
    if (m_autoTopUpError == error)
        return;
    m_autoTopUpError = error;
    emit autoTopUpErrorChanged();
}

void BillingModel::setRefundError(const QString &error)
{
    if (m_refundError == error)
        return;
    m_refundError = error;
    emit refundStateChanged();
}