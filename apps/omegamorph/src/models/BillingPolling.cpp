#include "BillingModel.h"

#include "services/ApiClient.h"

#include <algorithm>

bool BillingModel::polling() const { return m_pollRequested && !m_pollExhausted; }
bool BillingModel::pollInFlight() const { return requestActive(RequestKind::Poll); }
int BillingModel::pollCount() const { return m_pollCount; }
int BillingModel::maxPollAttempts() const { return m_maxPollAttempts; }
int BillingModel::nextPollDelayMs() const { return m_nextPollDelayMs; }
bool BillingModel::pollExhausted() const { return m_pollExhausted; }

bool BillingModel::startPolling()
{
    if (m_pendingOrderId.isEmpty() || !m_api || m_shuttingDown)
        return false;

    const bool restart = !m_pollRequested || m_pollExhausted;
    if (restart) {
        if (m_pollCount != 0) {
            m_pollCount = 0;
            emit pollCountChanged();
        }
        m_pollExhausted = false;
        m_pollRequested = true;
        emitPollingChanged();
        emit refreshStateChanged();
    }
    if (pollInFlight())
        return true;
    if (!restart && (m_pollTimer.isActive() || orderBusy()))
        return true;

    schedulePoll(0);
    return true;
}

void BillingModel::stopPolling()
{
    m_pollRequested = false;
    m_nextPollDelayMs = 0;
    m_pollTimer.stop();
    cancelRequests({RequestKind::Poll});
    emitPollingChanged();
    emit refreshStateChanged();
}

bool BillingModel::pollNow()
{
    if (m_pendingOrderId.isEmpty() || !m_api || m_shuttingDown || pollInFlight())
        return false;
    if (!m_pollRequested || m_pollExhausted) {
        if (!startPolling())
            return false;
    } else if (orderBusy()) {
        return false;
    }
    m_pollTimer.stop();
    return dispatchPoll();
}

void BillingModel::setMaxPollAttempts(int attempts)
{
    const int bounded = std::clamp(attempts, 1, 200);
    if (m_maxPollAttempts == bounded)
        return;
    m_maxPollAttempts = bounded;
    emit pollPolicyChanged();
    if (m_pollRequested && m_pollCount >= m_maxPollAttempts)
        exhaustPolling();
    else
        emitPollingChanged();
}

void BillingModel::pausePollTimer()
{
    const bool changed = m_nextPollDelayMs != 0 || m_pollTimer.isActive();
    m_pollTimer.stop();
    m_nextPollDelayMs = 0;
    if (changed)
        emitPollingChanged();
}

void BillingModel::schedulePoll(int delayMs)
{
    if (!m_pollRequested || m_pollExhausted || m_shuttingDown || m_pendingOrderId.isEmpty())
        return;
    m_nextPollDelayMs = std::max(0, delayMs);
    emitPollingChanged();
    if (orderBusy()) {
        m_pollTimer.stop();
        return;
    }
    m_pollTimer.start(m_nextPollDelayMs);
}

void BillingModel::scheduleNextPoll(const ApiResult *result)
{
    if (!m_pollRequested || m_pollExhausted || m_shuttingDown || m_pendingOrderId.isEmpty())
        return;
    if (m_pollCount >= m_maxPollAttempts) {
        exhaustPolling();
        return;
    }
    int delay = InitialPollDelayMs;
    if (result && result->retryAfterSeconds > 0) {
        delay = result->retryAfterSeconds * 1000;
    } else {
        for (int index = 0; index < m_pollCount; ++index)
            delay = std::min(delay * 2, MaximumPollDelayMs);
    }
    schedulePoll(std::clamp(delay, InitialPollDelayMs, MaximumPollDelayMs));
}

void BillingModel::exhaustPolling()
{
    if (m_pollExhausted)
        return;
    const QString orderId = m_pendingOrderId;
    m_pollExhausted = true;
    m_pollRequested = false;
    m_nextPollDelayMs = 0;
    m_pollTimer.stop();
    cancelRequests({RequestKind::Poll});
    emitPollingChanged();
    emit refreshStateChanged();
    emit pollingExhausted(orderId);
}

bool BillingModel::dispatchPoll()
{
    if (!m_pollRequested || m_pollExhausted || m_shuttingDown || m_pendingOrderId.isEmpty()
        || !m_api || pollInFlight()) {
        return false;
    }
    if (m_pollCount >= m_maxPollAttempts) {
        exhaustPolling();
        return false;
    }
    if (orderBusy()) {
        schedulePoll(InitialPollDelayMs);
        return false;
    }

    m_pollTimer.stop();
    m_nextPollDelayMs = 0;
    const quint64 operationId = m_api->fetchOrderStatus(m_pendingOrderId);
    if (operationId == 0) {
        emitPollingChanged();
        scheduleNextPoll();
        return false;
    }
    ++m_pollCount;
    trackRequest(operationId, RequestKind::Poll, m_pendingOrderId);
    emit pollCountChanged();
    emitPollingChanged();
    return true;
}
