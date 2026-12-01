#pragma once

#include "services/ApiClient.h"

#include <QObject>
#include <QPointer>
#include <QString>
#include <QVariantMap>

// Native owner of the signed-in account workflows: support tickets, profile
// refresh, personal-data export, and account deletion.
//
// Error contract: lastErrorCode carries a stable machine-readable code
// ("validation", "not_connected", "busy", "stale_response", "cancelled",
// "invalid_response", or the API error code) and lastError carries the
// user-facing message. A cancelled operation reports the code "cancelled"
// with an empty message: cancellation is not a failure, so no error toast is
// raised for it.
class AccountServices final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(AccountServices)

    Q_PROPERTY(bool busy READ isBusy NOTIFY busyChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY errorChanged)
    Q_PROPERTY(QString lastErrorCode READ lastErrorCode NOTIFY errorChanged)
    Q_PROPERTY(QVariantMap profile READ profile NOTIFY profileChanged)
    Q_PROPERTY(QVariantMap lastTicket READ lastTicket NOTIFY supportTicketCreated)
    Q_PROPERTY(bool exportReady READ exportReady NOTIFY exportStateChanged)
    Q_PROPERTY(QString exportContent READ exportContent NOTIFY exportStateChanged)
    Q_PROPERTY(bool accountDeleted READ accountDeleted NOTIFY accountDeletionChanged)

public:
    explicit AccountServices(ApiClient *api, QObject *parent = nullptr);

    bool isBusy() const { return m_busy; }
    QString lastError() const { return m_lastError; }
    QString lastErrorCode() const { return m_lastErrorCode; }
    QVariantMap profile() const { return m_profile; }
    QVariantMap lastTicket() const { return m_lastTicket; }
    bool exportReady() const { return m_exportReady; }
    QString exportContent() const { return m_exportContent; }
    bool accountDeleted() const { return m_accountDeleted; }

    Q_INVOKABLE quint64 createSupportTicket(const QString &subject, const QString &message);
    Q_INVOKABLE quint64 refreshProfile();
    Q_INVOKABLE quint64 exportAccount();
    Q_INVOKABLE quint64 deleteAccount();
    Q_INVOKABLE void cancelCurrent();
    Q_INVOKABLE void clearError();
    Q_INVOKABLE void reset();

signals:
    void busyChanged();
    void errorChanged();
    void profileChanged();
    void supportTicketCreated(const QVariantMap &ticket);
    void supportTicketFailed(const QString &message);
    void exportStateChanged();
    void exportCompleted(const QString &content);
    void exportFailed(const QString &message);
    void accountDeletionChanged();
    void accountDeleteFailed(const QString &message);

private:
    enum class Operation {
        None,
        Support,
        Profile,
        Export,
        Delete
    };

    quint64 begin(Operation operation, quint64 operationId);
    bool canStart();
    void setError(const QString &code, const QString &message);
    void finishSuccess(const ApiResult &result);
    void finishError(const ApiResult &result);
    void finishStale();
    void finishCancelled();
    void finishInvalidResponse(const QString &message);
    void emitOperationFailed(const QString &message);
    void clearOperation();

    QPointer<ApiClient> m_api;
    Operation m_operation = Operation::None;
    quint64 m_operationId = 0;
    bool m_busy = false;
    QString m_lastError;
    QString m_lastErrorCode;
    QVariantMap m_profile;
    QVariantMap m_lastTicket;
    bool m_exportReady = false;
    QString m_exportContent;
    bool m_accountDeleted = false;
};
