#include "AccountServices.h"

#include <QJsonDocument>
#include <QJsonObject>
#include <QMetaType>

namespace {

bool hasTextValue(const QVariantMap &data, const QString &field)
{
    const QVariant value = data.value(field);
    return value.metaType().id() == QMetaType::QString
           && !value.toString().trimmed().isEmpty();
}

// The service returns {"ok": true, "ticket_id": "..."}. A response without a
// ticket identifier is not a usable ticket: the user could not reference it
// for support follow-up, so it is rejected instead of reported as success.
bool validTicket(const QVariantMap &data)
{
    if (data.isEmpty())
        return false;
    for (const QString &field : {QStringLiteral("ticket_id"), QStringLiteral("id"),
                                 QStringLiteral("_id")}) {
        if (hasTextValue(data, field))
            return true;
    }
    return false;
}

} // namespace

AccountServices::AccountServices(ApiClient *api, QObject *parent)
    : QObject(parent)
    , m_api(api)
{
    if (m_api) {
        connect(m_api, &ApiClient::requestFinished, this,
                [this](quint64 operationId, const ApiResult &result) {
                    if (operationId != m_operationId || m_operation == Operation::None)
                        return;
                    if (result.stale) {
                        finishStale();
                        return;
                    }
                    if (result.cancelled) {
                        finishCancelled();
                        return;
                    }
                    if (result.ok)
                        finishSuccess(result);
                    else
                        finishError(result);
                });
        connect(m_api, &QObject::destroyed, this, [this] {
            m_api = nullptr;
            clearOperation();
        });
    }
}

quint64 AccountServices::begin(Operation operation, quint64 operationId)
{
    if (operationId == 0) {
        setError(QStringLiteral("request_failed"), tr("The request could not be started"));
        return 0;
    }
    m_operation = operation;
    m_operationId = operationId;
    m_busy = true;
    emit busyChanged();
    return operationId;
}

bool AccountServices::canStart()
{
    if (!m_api) {
        setError(QStringLiteral("not_connected"),
                 tr("The account service is not connected."));
        return false;
    }
    if (m_busy) {
        setError(QStringLiteral("busy"),
                 tr("Another account operation is already in progress"));
        return false;
    }
    return true;
}

void AccountServices::setError(const QString &code, const QString &message)
{
    m_lastErrorCode = code;
    m_lastError = message;
    emit errorChanged();
}

void AccountServices::clearOperation()
{
    m_operation = Operation::None;
    m_operationId = 0;
    if (m_busy) {
        m_busy = false;
        emit busyChanged();
    }
}

void AccountServices::clearError()
{
    if (m_lastError.isEmpty() && m_lastErrorCode.isEmpty())
        return;
    m_lastError.clear();
    m_lastErrorCode.clear();
    emit errorChanged();
}

void AccountServices::reset()
{
    // Clear the local state first: ApiClient emits the cancellation result
    // synchronously, and a request the caller already abandoned must not be
    // reported as a failure of the reset.
    const quint64 operationId = m_operationId;
    clearOperation();
    if (m_api && operationId != 0)
        m_api->cancelOperation(operationId);
    clearError();
    m_lastTicket.clear();
    emit supportTicketCreated(m_lastTicket);
    const bool exportChanged = m_exportReady || !m_exportContent.isEmpty();
    m_exportReady = false;
    m_exportContent.clear();
    if (exportChanged)
        emit exportStateChanged();
    const bool deletionChanged = m_accountDeleted;
    m_accountDeleted = false;
    if (deletionChanged)
        emit accountDeletionChanged();
}

void AccountServices::cancelCurrent()
{
    const quint64 operationId = m_operationId;
    if (operationId == 0)
        return;
    // Same ordering rule as reset(): the local operation is closed before the
    // request is cancelled, so the synchronous cancellation result is ignored
    // instead of being reported as an operation failure.
    clearOperation();
    if (m_api)
        m_api->cancelOperation(operationId);
    setError(QStringLiteral("cancelled"), QString());
}

quint64 AccountServices::createSupportTicket(const QString &subject, const QString &message)
{
    const QString normalizedSubject = subject.trimmed();
    const QString normalizedMessage = message.trimmed();
    if (normalizedSubject.isEmpty() || normalizedSubject.size() > 200
        || normalizedMessage.isEmpty() || normalizedMessage.size() > 4000) {
        setError(QStringLiteral("validation"), tr("Support subject and message are invalid"));
        return 0;
    }
    if (!canStart())
        return 0;
    clearError();
    m_lastTicket.clear();
    return begin(Operation::Support, m_api->createSupportTicket(normalizedSubject, normalizedMessage));
}

quint64 AccountServices::refreshProfile()
{
    if (!canStart())
        return 0;
    clearError();
    return begin(Operation::Profile, m_api->fetchCurrentUser());
}

quint64 AccountServices::exportAccount()
{
    if (!canStart())
        return 0;
    clearError();
    m_exportReady = false;
    m_exportContent.clear();
    emit exportStateChanged();
    return begin(Operation::Export, m_api->exportAccount());
}

quint64 AccountServices::deleteAccount()
{
    if (!canStart())
        return 0;
    clearError();
    return begin(Operation::Delete, m_api->deleteAccount());
}

void AccountServices::finishSuccess(const ApiResult &result)
{
    switch (m_operation) {
    case Operation::Support:
        if (!validTicket(result.data)) {
            finishInvalidResponse(
                tr("The account service returned an invalid support-ticket response."));
            return;
        }
        m_lastTicket = result.data;
        emit supportTicketCreated(m_lastTicket);
        break;
    case Operation::Profile:
        if (result.data.isEmpty()) {
            finishInvalidResponse(tr("The account service returned an empty profile."));
            return;
        }
        m_profile = result.data;
        emit profileChanged();
        break;
    case Operation::Export: {
        QString content = result.data.value(QStringLiteral("content")).toString();
        if (content.isEmpty())
            content = result.data.value(QStringLiteral("export")).toString();
        if (content.isEmpty() && result.data.value(QStringLiteral("data")).metaType().id() == QMetaType::QString)
            content = result.data.value(QStringLiteral("data")).toString();
        if (content.isEmpty() && !result.data.isEmpty())
            content = QString::fromUtf8(QJsonDocument(QJsonObject::fromVariantMap(result.data)).toJson(QJsonDocument::Compact));
        if (content.isEmpty()) {
            finishInvalidResponse(tr("The account export is empty"));
            return;
        }
        m_exportContent = content;
        m_exportReady = true;
        emit exportStateChanged();
        emit exportCompleted(m_exportContent);
        break;
    }
    case Operation::Delete:
        m_accountDeleted = true;
        emit accountDeletionChanged();
        break;
    case Operation::None:
        break;
    }
    // A completed operation owns the error state: a rejected second request
    // (for example "busy") must not stay visible after the running request
    // finished successfully.
    clearError();
    clearOperation();
}

void AccountServices::finishError(const ApiResult &result)
{
    QString message = !result.message.isEmpty() ? result.message
        : !result.serverMessage.isEmpty() ? result.serverMessage : tr("The account operation failed");
    message = message.trimmed();
    if (result.retryAfterSeconds > 0) {
        message = tr("%1 Try again in %2 seconds.")
                      .arg(message)
                      .arg(qBound(0, result.retryAfterSeconds, 86400));
    }
    setError(result.code.isEmpty() ? QStringLiteral("request_failed") : result.code, message);
    emitOperationFailed(message);
    clearOperation();
}

void AccountServices::finishStale()
{
    // The API superseded this request, so it can never complete. The
    // operation ends here: leaving it pending would keep the service busy
    // forever and reject every later request with "busy".
    const QString message = tr("The account operation was superseded by a newer request.");
    setError(QStringLiteral("stale_response"), message);
    emitOperationFailed(message);
    clearOperation();
}

void AccountServices::finishCancelled()
{
    // A cancelled request is not an operation failure: the caller asked for
    // it. Only the code is reported, so no error message is raised for it.
    setError(QStringLiteral("cancelled"), QString());
    clearOperation();
}

void AccountServices::finishInvalidResponse(const QString &message)
{
    setError(QStringLiteral("invalid_response"), message);
    emitOperationFailed(message);
    clearOperation();
}

void AccountServices::emitOperationFailed(const QString &message)
{
    switch (m_operation) {
    case Operation::Support:
        emit supportTicketFailed(message);
        break;
    case Operation::Export:
        emit exportFailed(message);
        break;
    case Operation::Delete:
        emit accountDeleteFailed(message);
        break;
    case Operation::Profile:
    case Operation::None:
        break;
    }
}
