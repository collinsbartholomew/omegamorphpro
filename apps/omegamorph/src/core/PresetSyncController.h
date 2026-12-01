#pragma once

#include <QHash>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QVariantMap>

class ApiClient;
class PresetModel;
struct ApiResult;

// PresetModel owns local persistence. This controller only reconciles confirmed
// server responses and never persists an in-flight operation as if it succeeded.
class PresetSyncController final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(PresetSyncController)

    Q_PROPERTY(int pending READ pending NOTIFY pendingChanged)
    Q_PROPERTY(bool refreshing READ refreshing NOTIFY refreshingChanged)
    Q_PROPERTY(QString error READ error NOTIFY errorChanged)
    Q_PROPERTY(QString errorCode READ errorCode NOTIFY errorChanged)

public:
    explicit PresetSyncController(ApiClient *apiClient, PresetModel *presetModel,
                                  QObject *parent = nullptr);
    ~PresetSyncController() override;

    int pending() const { return m_jobs.size(); }
    bool refreshing() const;
    QString error() const { return m_error; }
    QString errorCode() const { return m_errorCode; }
    bool isPending(const QString &localId) const;
    Q_INVOKABLE quint64 operationIdFor(const QString &localId) const;

    // Defaults are two retries (three attempts total), at 500 ms/1000 ms.
    // This is a C++ policy hook for embedders and fast loopback tests.
    void setRetryPolicy(int maximumRetries, int baseDelayMs);

public slots:
    // Returns the active ApiClient id, or zero if queued/already idle-invalid.
    quint64 refresh();
    bool retry();
    void cancelAll();
    void shutdown();

signals:
    void pendingChanged();
    void refreshingChanged();
    void errorChanged();
    void refreshFinished(bool ok);
    void syncFinished(const QString &localId, bool ok);

private:
    enum class Kind { Refresh, Create, Update, Delete };
    struct Job {
        quint64 serial = 0;
        Kind kind = Kind::Refresh;
        QString localId;
        QString serverId;
        QVariantMap payload;
        quint64 operationId = 0;
        quint64 generation = 0;
        quint64 tokenEpoch = 0;
        int attempts = 0;
        int retries = 0;
        bool retryWaiting = false;
        bool tokenRefreshed = false;
    };

    void createRequested(const QString &localId, const QVariantMap &fields);
    void updateRequested(const QString &localId, const QString &serverId,
                         const QVariantMap &fields);
    void deleteRequested(const QString &localId, const QString &serverId);
    bool enqueue(Kind kind, const QString &localId = {}, const QString &serverId = {},
                 const QVariantMap &payload = {});
    void dispatch();
    void dispatch(const QString &key);
    void requestFinished(quint64 operationId, const ApiResult &result);
    void finishSuccess(const Job &job, const ApiResult &result);
    void finishFailure(const Job &job, const ApiResult &result,
                       const QString &code = {}, const QString &message = {});
    void finishCancelled(const Job &job);
    bool scheduleRetry(Job job, const ApiResult &result);
    void retryTimer(const QString &key, quint64 serial);
    void remove(const QString &key, quint64 serial);
    void setError(const QString &code, const QString &message);
    bool current(const Job &job, const ApiResult &result) const;
    bool retryable(const ApiResult &result) const;
    int retryDelay(const Job &job, const ApiResult &result) const;
    QString key(const Job &job) const;
    QString operation(Kind kind) const;

    QPointer<ApiClient> m_api;
    QPointer<PresetModel> m_model;
    QHash<QString, Job> m_jobs; // one logical job per preset, plus one refresh
    QString m_activeKey;
    QString m_error;
    QString m_errorCode;
    Kind m_failedKind = Kind::Refresh;
    QString m_failedLocalId;
    QString m_failedServerId;
    bool m_hasFailedAction = false;
    quint64 m_nextSerial = 0;
    int m_maxRetries = 2;
    int m_retryBaseDelayMs = 500;
    bool m_shuttingDown = false;
};
