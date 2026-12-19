#include "BillingModel.h"

#include "services/ApiClient.h"

#include <algorithm>
#include <cmath>
#include <utility>

namespace {

bool ledgerNumber(const QVariant &value, double *output)
{
    const int type = value.metaType().id();
    if (type != QMetaType::Double && type != QMetaType::Float && type != QMetaType::Int
        && type != QMetaType::UInt && type != QMetaType::LongLong && type != QMetaType::ULongLong
        && type != QMetaType::Short && type != QMetaType::UShort) {
        return false;
    }
    bool ok = false;
    const double result = value.toDouble(&ok);
    if (!ok || !std::isfinite(result))
        return false;
    *output = result;
    return true;
}

}

QVariantList BillingModel::ledgerEntries() const { return m_ledgerEntries; }
QVariantList BillingModel::transactions() const { return m_transactions; }
int BillingModel::transactionCount() const { return m_transactions.size(); }
bool BillingModel::ledgerLoaded() const { return m_ledgerLoaded; }

bool BillingModel::ledgerLoading() const
{
    for (const Request &request : std::as_const(m_requests)) {
        if (request.kind == RequestKind::Ledger)
            return true;
    }
    return false;
}

QString BillingModel::ledgerError() const { return m_ledgerError; }

bool BillingModel::refreshing() const
{
    return !m_requests.isEmpty() || (m_pollRequested && !m_pollExhausted);
}

bool BillingModel::isOrderRequest(RequestKind kind) const
{
    return kind != RequestKind::Balance && kind != RequestKind::Packages
        && kind != RequestKind::Ledger;
}

void BillingModel::notifyRequestState(RequestKind kind)
{
    if (kind == RequestKind::Balance)
        emit balanceLoadingChanged();
    if (kind == RequestKind::Packages)
        emit packagesLoadingChanged();
    if (kind == RequestKind::Ledger)
        emit ledgerLoadingChanged();
    if (kind == RequestKind::AutoTopUp)
        emit autoTopUpLoadingChanged();
    if (kind == RequestKind::Refund)
        emit refundStateChanged();
    if (isOrderRequest(kind)) {
        emit orderStateChanged();
        emitCheckoutStateChanged();
    }
    if (kind == RequestKind::Poll)
        emitPollingChanged();
    emit refreshStateChanged();
}

quint64 BillingModel::trackRequest(quint64 operationId, RequestKind kind, const QString &orderId)
{
    if (operationId == 0)
        return 0;
    quint64 snapshotEpoch = 0;
    if (kind == RequestKind::Balance)
        snapshotEpoch = m_balanceEpoch;
    else if (kind == RequestKind::Packages)
        snapshotEpoch = m_packagesEpoch;
    m_requests.insert(operationId, Request{kind, m_orderGeneration, snapshotEpoch, orderId});
    notifyRequestState(kind);
    return operationId;
}

std::optional<BillingModel::Request> BillingModel::takeRequest(quint64 operationId)
{
    const auto iterator = m_requests.find(operationId);
    if (iterator == m_requests.end())
        return std::nullopt;
    Request request = iterator.value();
    m_requests.erase(iterator);
    return request;
}

bool BillingModel::requestActive(RequestKind kind) const
{
    return activeRequestId(kind) != 0;
}

quint64 BillingModel::activeRequestId(RequestKind kind) const
{
    for (auto iterator = m_requests.cbegin(); iterator != m_requests.cend(); ++iterator) {
        if (iterator->kind == kind)
            return iterator.key();
    }
    return 0;
}

void BillingModel::cancelRequests(const QList<RequestKind> &kinds)
{
    QList<QPair<quint64, RequestKind>> cancelled;
    for (auto iterator = m_requests.begin(); iterator != m_requests.end();) {
        if (!kinds.contains(iterator->kind)) {
            ++iterator;
            continue;
        }
        cancelled.append(qMakePair(iterator.key(), iterator->kind));
        iterator = m_requests.erase(iterator);
    }

    QList<RequestKind> changedKinds;
    for (const auto &[operationId, kind] : std::as_const(cancelled)) {
        Q_UNUSED(operationId)
        if (!changedKinds.contains(kind)) {
            changedKinds.append(kind);
            notifyRequestState(kind);
        }
    }
    if (!m_api)
        return;
    for (const auto &[operationId, kind] : std::as_const(cancelled)) {
        Q_UNUSED(kind)
        m_api->cancelOperation(operationId);
    }
}

void BillingModel::cancelOrderRequests()
{
    cancelRequests({RequestKind::Create, RequestKind::Verify, RequestKind::Status,
                    RequestKind::Cancel, RequestKind::Poll});
}

void BillingModel::finishRefreshSignals()
{
    emit balanceLoadingChanged();
    emit packagesLoadingChanged();
    emit ledgerLoadingChanged();
    emit refreshStateChanged();
}

quint64 BillingModel::refreshLedger()
{
    if (!m_api || m_shuttingDown) {
        setLedgerError(tr("THE BILLING SERVICE IS NOT CONFIGURED."));
        return 0;
    }
    if (const quint64 active = activeRequestId(RequestKind::Ledger))
        return active;
    setLedgerError(QString());
    const quint64 operationId = m_api->fetchCreditLedger();
    if (operationId == 0) {
        setLedgerError(tr("THE LEDGER REQUEST COULD NOT BE STARTED."));
        return 0;
    }
    trackRequest(operationId, RequestKind::Ledger);
    return operationId;
}

void BillingModel::refresh()
{
    refreshAll();
}

void BillingModel::refreshAll()
{
    refreshBalance();
    refreshPackages();
    refreshLedger();
    refreshAutoTopUp();
}

QVariantMap BillingModel::mapLedgerEntry(const QVariantMap &entry)
{
    QVariantMap mapped = entry;
    const double delta = entry.value(QStringLiteral("delta")).toDouble();
    const QString kind = entry.value(QStringLiteral("kind")).toString();
    QString id = entry.value(QStringLiteral("_id")).toString();
    if (id.isEmpty())
        id = entry.value(QStringLiteral("id")).toString();
    const QString refId = entry.value(QStringLiteral("ref_id")).toString();
    if (id.isEmpty())
        id = refId;
    mapped.insert(QStringLiteral("id"), id);
    mapped.insert(QStringLiteral("type"), kind.isEmpty() ? QStringLiteral("manual") : kind);
    mapped.insert(QStringLiteral("status"), QStringLiteral("completed"));
    mapped.insert(QStringLiteral("credits"), delta);
    mapped.insert(QStringLiteral("amountCents"), 0);
    mapped.insert(QStringLiteral("amountUsd"), 0.0);
    mapped.insert(QStringLiteral("direction"), delta < 0.0 ? QStringLiteral("debit") : QStringLiteral("credit"));
    mapped.insert(QStringLiteral("createdAt"), entry.value(QStringLiteral("created_at")));
    mapped.insert(QStringLiteral("created_at"), entry.value(QStringLiteral("created_at")));
    mapped.insert(QStringLiteral("refId"), refId);
    if (entry.contains(QStringLiteral("balance_after"))) {
        mapped.insert(QStringLiteral("balanceAfter"), entry.value(QStringLiteral("balance_after")));
    }
    return mapped;
}

bool BillingModel::applyLedger(const QVariantList &entries)
{
    QVariantList normalized;
    normalized.reserve(std::min<qsizetype>(entries.size(), LedgerLimit));
    const qsizetype count = std::min<qsizetype>(entries.size(), LedgerLimit);
    for (qsizetype index = 0; index < count; ++index) {
        const QVariant &value = entries.at(index);
        if (value.metaType().id() != QMetaType::QVariantMap)
            return false;
        const QVariantMap entry = value.toMap();
        double delta = 0.0;
        if (!entry.contains(QStringLiteral("created_at"))
            || !ledgerNumber(entry.value(QStringLiteral("delta")), &delta)) {
            return false;
        }
        if (entry.contains(QStringLiteral("balance_after"))
            && !entry.value(QStringLiteral("balance_after")).isNull()) {
            double balanceAfter = 0.0;
            if (!ledgerNumber(entry.value(QStringLiteral("balance_after")), &balanceAfter))
                return false;
        }
        Q_UNUSED(delta)
        normalized.append(mapLedgerEntry(entry));
    }
    m_ledgerEntries = normalized;
    m_ledgerLoaded = true;
    setLedgerError(QString());
    rebuildTransactions();
    emit ledgerChanged();
    emit ledgerLoadedChanged();
    return true;
}

void BillingModel::rebuildTransactions()
{
    m_transactions = m_ledgerEntries;
    emit transactionsChanged();
}

void BillingModel::setLedgerError(const QString &error)
{
    if (m_ledgerError == error)
        return;
    m_ledgerError = error;
    emit ledgerErrorChanged();
}

void BillingModel::handleLedgerResult(const ApiResult &result)
{
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        const QString message = result.message.trimmed().isEmpty()
            ? (result.serverMessage.trimmed().isEmpty() ? tr("UNABLE TO LOAD THE CREDIT LEDGER.")
                                                        : result.serverMessage.trimmed())
            : result.message.trimmed();
        setLedgerError(message);
        emit loadErrorOccurred(QStringLiteral("ledger"), errorDetails(result));
        return;
    }
    QVariantList entries = result.items;
    if (entries.isEmpty()) {
        const QVariant nested = result.data.value(QStringLiteral("entries"));
        if (nested.metaType().id() == QMetaType::QVariantList)
            entries = nested.toList();
    }
    if (!applyLedger(entries))
        setLedgerError(tr("THE LEDGER RESPONSE WAS INVALID."));
}
