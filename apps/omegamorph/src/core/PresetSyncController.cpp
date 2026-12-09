#include "PresetSyncController.h"

#include "models/PresetModel.h"
#include "services/ApiClient.h"

#include <QList>
#include <QTimer>

namespace {
// Character endpoints wrap the record in a "character" envelope (the
// RequestSpec object field), so ApiResult::data is the outer object.
// Compatible unwrapped responses carry the fields at the root; prefer the
// envelope when it holds an object and otherwise pass the payload through.
QVariantMap characterRecord(const QVariantMap &data)
{
    const QVariant wrapped = data.value(QStringLiteral("character"));
    if (wrapped.typeId() == QMetaType::QVariantMap)
        return wrapped.toMap();
    return data;
}
}

PresetSyncController::PresetSyncController(ApiClient *apiClient, PresetModel *presetModel, QObject *parent)
    : QObject(parent)
    , m_api(apiClient)
    , m_model(presetModel)
{
    if (m_api) {
        connect(m_api, &ApiClient::requestFinished, this,
                [this](quint64 operationId, const ApiResult &result) {
            requestFinished(operationId, result);
        });
        connect(m_api, &ApiClient::baseUrlChanged, this,
                [this](const QString &) { cancelAll(); });
        connect(m_api, &ApiClient::productChanged, this,
                [this](const QString &) { cancelAll(); });
        connect(m_api, &QObject::destroyed, this,
                [this](QObject *) { cancelAll(); });
    }
    if (m_model) {
        connect(m_model, &PresetModel::characterCreateRequested, this,
                [this](const QString &localId, const QVariantMap &fields) {
            createRequested(localId, fields);
        });
        connect(m_model, &PresetModel::characterUpdateRequested, this,
                [this](const QString &localId, const QString &serverId, const QVariantMap &fields) {
            updateRequested(localId, serverId, fields);
        });
        connect(m_model, &PresetModel::characterDeleteRequested, this,
                [this](const QString &localId, const QString &serverId) {
            deleteRequested(localId, serverId);
        });
        connect(m_model, &QObject::destroyed, this,
                [this](QObject *) { cancelAll(); });
    }
}

PresetSyncController::~PresetSyncController()
{
    shutdown();
}

void PresetSyncController::setRetryPolicy(int maximumRetries, int baseDelayMs)
{
    m_maxRetries = qBound(0, maximumRetries, 5);
    m_retryBaseDelayMs = qBound(0, baseDelayMs, 60000);
}

bool PresetSyncController::refreshing() const
{
    return m_jobs.contains(QStringLiteral("refresh"));
}

bool PresetSyncController::isPending(const QString &localId) const
{
    return m_jobs.contains(QStringLiteral("preset:") + localId);
}

quint64 PresetSyncController::operationIdFor(const QString &localId) const
{
    const QString jobKey = localId == QStringLiteral("refresh")
        ? QStringLiteral("refresh") : QStringLiteral("preset:") + localId;
    return m_jobs.value(jobKey).operationId;
}

void PresetSyncController::createRequested(const QString &localId, const QVariantMap &fields)
{
    enqueue(Kind::Create, localId, {}, fields);
}

void PresetSyncController::updateRequested(const QString &localId, const QString &serverId,
                                           const QVariantMap &fields)
{
    enqueue(Kind::Update, localId, serverId, fields);
}

void PresetSyncController::deleteRequested(const QString &localId, const QString &serverId)
{
    enqueue(Kind::Delete, localId, serverId);
}

bool PresetSyncController::enqueue(Kind kind, const QString &localId, const QString &serverId,
                                   const QVariantMap &payload)
{
    if (m_shuttingDown || !m_api || !m_model)
        return false;
    if (kind != Kind::Refresh && localId.isEmpty())
        return false;
    if ((kind == Kind::Update || kind == Kind::Delete) && serverId.isEmpty())
        return false;

    Job job;
    job.serial = ++m_nextSerial;
    job.kind = kind;
    job.localId = localId;
    job.serverId = serverId;
    job.payload = payload;
    const QString jobKey = key(job);
    const auto existing = m_jobs.constFind(jobKey);
    if (existing != m_jobs.cend()) {
        if (existing->kind == kind && existing->serverId == serverId
            && existing->payload == payload)
            return existing->operationId != 0;
        // A newer request for the same preset supersedes the pending one so the
        // server never receives a stale snapshot. The stale response is ignored
        // because the stored serial and operation id no longer match it.
        const quint64 staleOperation = existing->retryWaiting ? 0 : existing->operationId;
        if (m_activeKey == jobKey)
            m_activeKey.clear();
        m_jobs.insert(jobKey, job);
        if (staleOperation != 0)
            m_api->cancelOperation(staleOperation);
        dispatch(jobKey);
        return true;
    }
    m_jobs.insert(jobKey, job);
    emit pendingChanged();
    if (kind == Kind::Refresh)
        emit refreshingChanged();
    dispatch();
    return true;
}

quint64 PresetSyncController::refresh()
{
    if (m_jobs.contains(QStringLiteral("refresh")))
        return m_jobs.value(QStringLiteral("refresh")).operationId;
    return enqueue(Kind::Refresh) ? m_jobs.value(QStringLiteral("refresh")).operationId : 0;
}

bool PresetSyncController::retry()
{
    if (!m_hasFailedAction || m_shuttingDown)
        return false;
    const Kind kind = m_failedKind;
    const QString localId = m_failedLocalId;
    m_hasFailedAction = false;
    if (kind == Kind::Refresh)
        return refresh() != 0;
    if (localId.isEmpty())
        return false;
    // Update and delete require the server id; retry restores the id recorded
    // when the job failed, falling back to the model's current link.
    QString serverId = m_failedServerId;
    if (serverId.isEmpty() && m_model) {
        const QVariantMap entry = m_model->presetById(localId);
        if (!entry.isEmpty())
            serverId = entry.value(QStringLiteral("serverId")).toString();
    }
    m_failedServerId.clear();
    return enqueue(kind, localId, serverId);
}

void PresetSyncController::cancelAll()
{
    // ApiClient emits requestFinished synchronously from cancelOperation, so the
    // job table must be cleared before any cancellation: a re-entrant result can
    // then no longer mutate m_jobs mid-iteration or dispatch a replacement job.
    QList<quint64> operations;
    operations.reserve(m_jobs.size());
    for (const Job &job : std::as_const(m_jobs)) {
        if (job.operationId != 0)
            operations.append(job.operationId);
    }
    const bool hadJobs = !m_jobs.isEmpty();
    m_jobs.clear();
    m_activeKey.clear();
    m_hasFailedAction = false;
    m_failedServerId.clear();
    if (hadJobs) {
        emit pendingChanged();
        emit refreshingChanged();
    }
    if (m_api) {
        for (const quint64 operationId : std::as_const(operations))
            m_api->cancelOperation(operationId);
    }
}

void PresetSyncController::shutdown()
{
    if (m_shuttingDown)
        return;
    m_shuttingDown = true;
    cancelAll();
}

void PresetSyncController::dispatch()
{
    if (m_shuttingDown || !m_activeKey.isEmpty() || m_jobs.isEmpty())
        return;
    dispatch(m_jobs.constBegin().key());
}

void PresetSyncController::dispatch(const QString &key)
{
    if (m_shuttingDown || !m_api || !m_jobs.contains(key))
        return;
    Job job = m_jobs.value(key);
    if (!m_model) {
        finishFailure(job, {}, QStringLiteral("model_unavailable"),
                      tr("The preset library is no longer available"));
        return;
    }
    if (job.retryWaiting)
        return;
    if (!m_activeKey.isEmpty() && m_activeKey != key)
        return;
    m_activeKey = key;
    job.attempts += 1;
    job.tokenEpoch = m_api->tokenEpoch();
    switch (job.kind) {
    case Kind::Refresh:
        job.operationId = m_api->fetchCharacters();
        break;
    case Kind::Create: {
        const QVariantMap payload = job.payload.isEmpty()
            ? m_model->serverCharacterCreatePayload(job.localId) : job.payload;
        const QString name = payload.value(QStringLiteral("name")).toString();
        const QString prompt = payload.value(QStringLiteral("prompt")).toString();
        const QString image = payload.value(QStringLiteral("image_url")).toString();
        if (name.trimmed().isEmpty() || prompt.trimmed().isEmpty()) {
            finishFailure(job, {}, QStringLiteral("invalid_request"),
                          tr("The server character payload needs a name and a prompt"));
            return;
        }
        job.operationId = m_api->createCharacter(name, prompt, image);
        break;
    }
    case Kind::Update: {
        const QVariantMap payload = job.payload.isEmpty()
            ? m_model->serverCharacterUpdatePayload(job.localId) : job.payload;
        if (payload.isEmpty()) {
            // Nothing differs from the server cache: report success without a request.
            emit syncFinished(job.localId, true);
            remove(this->key(job), job.serial);
            return;
        }
        job.operationId = m_api->updateCharacter(job.serverId, payload);
        break;
    }
    case Kind::Delete:
        job.operationId = m_api->deleteCharacter(job.serverId);
        break;
    }
    if (job.operationId == 0) {
        finishFailure(job, {}, QStringLiteral("request_failed"), tr("The synchronization request could not be started"));
        return;
    }
    m_jobs.insert(key, job);
}

void PresetSyncController::requestFinished(quint64 operationId, const ApiResult &result)
{
    if (m_activeKey.isEmpty() || !m_jobs.contains(m_activeKey))
        return;
    const Job job = m_jobs.value(m_activeKey);
    if (operationId != job.operationId || !current(job, result))
        return;
    if (result.cancelled) {
        finishCancelled(job);
        return;
    }
    if (result.ok)
        finishSuccess(job, result);
    else
        finishFailure(job, result);
}

bool PresetSyncController::current(const Job &job, const ApiResult &result) const
{
    return job.operationId == result.operationId && m_jobs.contains(key(job))
        && m_jobs.value(key(job)).serial == job.serial
        && m_jobs.value(key(job)).tokenEpoch == job.tokenEpoch;
}

void PresetSyncController::finishSuccess(const Job &job, const ApiResult &result)
{
    if (!m_model) {
        finishFailure(job, {}, QStringLiteral("model_unavailable"),
                      tr("The preset library is no longer available"));
        return;
    }
    switch (job.kind) {
    case Kind::Refresh: {
        QVariantList characters = result.items;
        if (characters.isEmpty()) {
            if (result.data.contains(QStringLiteral("characters")))
                characters = result.data.value(QStringLiteral("characters")).toList();
            else if (result.data.contains(QStringLiteral("items")))
                characters = result.data.value(QStringLiteral("items")).toList();
        }
        // Only a response that actually carries a list is a complete snapshot; an
        // empty payload must not mark every linked character as missing.
        if (!characters.isEmpty() || result.data.contains(QStringLiteral("characters"))
            || result.data.contains(QStringLiteral("items"))) {
            const QVariantMap summary = m_model->reconcileServerCharacters(characters);
            if (!summary.value(QStringLiteral("persisted")).toBool()) {
                const QString message = m_model->lastError().isEmpty()
                    ? tr("The refreshed characters could not be persisted") : m_model->lastError();
                finishFailure(job, {}, QStringLiteral("persistence_failed"), message);
                return;
            }
        }
        emit refreshFinished(true);
        break;
    }
    case Kind::Create:
        if (!m_model->linkServerCharacter(job.localId, characterRecord(result.data))) {
            setError(QStringLiteral("invalid_response"), tr("The server character could not be linked to its local preset"));
            emit syncFinished(job.localId, false);
            remove(key(job), job.serial);
            return;
        }
        emit syncFinished(job.localId, true);
        break;
    case Kind::Update: {
        const QVariantMap linked = m_model->presetById(job.localId);
        if (linked.isEmpty() || linked.value(QStringLiteral("serverId")).toString() != job.serverId) {
            // The local preset was removed or relinked while the request was in
            // flight; the server response must not resurrect it as a new entry.
            setError(QStringLiteral("not_linked"), tr("The local preset is no longer linked to this server character"));
            emit syncFinished(job.localId, false);
            break;
        }
        QVariantMap character = characterRecord(result.data);
        QString responseServerId = character.value(QStringLiteral("id")).toString().trimmed();
        if (responseServerId.isEmpty())
            responseServerId = character.value(QStringLiteral("_id")).toString().trimmed();
        if (!responseServerId.isEmpty() && responseServerId != job.serverId) {
            // Reject the envelope before reconciliation. Upserting first could
            // overwrite the preset linked to the response's unrelated id.
            setError(QStringLiteral("invalid_response"),
                     tr("The server character response id did not match the update"));
            emit syncFinished(job.localId, false);
            remove(key(job), job.serial);
            return;
        }
        if (responseServerId.isEmpty())
            character.insert(QStringLiteral("id"), job.serverId);
        const QString reconciled = m_model->upsertServerCharacter(character);
        if (reconciled != job.localId) {
            setError(QStringLiteral("invalid_response"), tr("The server character response did not match the linked preset"));
            emit syncFinished(job.localId, false);
        } else {
            emit syncFinished(job.localId, true);
        }
        break;
    }
    case Kind::Delete:
        if (!m_model->confirmServerCharacterDeleted(job.serverId)) {
            const QString message = m_model->lastError().isEmpty()
                ? tr("The deleted server character could not be unlinked locally")
                : m_model->lastError();
            finishFailure(job, {}, QStringLiteral("persistence_failed"), message);
            return;
        }
        emit syncFinished(job.localId, true);
        break;
    }
    remove(key(job), job.serial);
}

void PresetSyncController::finishFailure(const Job &job, const ApiResult &result,
                                         const QString &code, const QString &message)
{
    if (scheduleRetry(job, result))
        return;
    const QString resolvedCode = !code.isEmpty() ? code
        : !result.code.isEmpty() ? result.code : QStringLiteral("request_failed");
    const QString resolvedMessage = !message.isEmpty() ? message
        : !result.message.isEmpty() ? result.message
        : !result.serverMessage.isEmpty() ? result.serverMessage : tr("Preset synchronization failed");
    setError(resolvedCode, resolvedMessage);
    m_failedKind = job.kind;
    m_failedLocalId = job.localId;
    m_failedServerId = job.serverId;
    m_hasFailedAction = true;
    if (job.kind == Kind::Refresh)
        emit refreshFinished(false);
    else
        emit syncFinished(job.localId, false);
    remove(key(job), job.serial);
}

void PresetSyncController::finishCancelled(const Job &job)
{
    if (job.kind == Kind::Refresh)
        emit refreshFinished(false);
    else
        emit syncFinished(job.localId, false);
    remove(key(job), job.serial);
}

bool PresetSyncController::scheduleRetry(Job job, const ApiResult &result)
{
    if (m_shuttingDown || job.retries >= m_maxRetries || !retryable(result))
        return false;
    job.retries += 1;
    job.retryWaiting = true;
    job.operationId = 0;
    m_jobs.insert(key(job), job);
    const int delay = retryDelay(job, result);
    QTimer::singleShot(delay, this, [this, key = key(job), serial = job.serial] {
        retryTimer(key, serial);
    });
    return true;
}

void PresetSyncController::retryTimer(const QString &key, quint64 serial)
{
    if (m_shuttingDown || !m_jobs.contains(key) || m_jobs.value(key).serial != serial)
        return;
    Job job = m_jobs.value(key);
    job.retryWaiting = false;
    m_jobs.insert(key, job);
    if (m_activeKey == key)
        m_activeKey.clear();
    dispatch(key);
}

void PresetSyncController::remove(const QString &key, quint64 serial)
{
    if (!m_jobs.contains(key) || m_jobs.value(key).serial != serial)
        return;
    m_jobs.remove(key);
    if (m_activeKey == key)
        m_activeKey.clear();
    emit pendingChanged();
    emit refreshingChanged();
    dispatch();
}

void PresetSyncController::setError(const QString &code, const QString &message)
{
    m_errorCode = code;
    m_error = message;
    emit errorChanged();
}

bool PresetSyncController::retryable(const ApiResult &result) const
{
    if (result.httpStatus == 408 || result.httpStatus == 409 || result.httpStatus == 425
        || result.httpStatus == 429 || result.httpStatus >= 500)
        return true;
    return result.failure == ApiResult::Failure::Transport || result.failure == ApiResult::Failure::Timeout;
}

int PresetSyncController::retryDelay(const Job &job, const ApiResult &result) const
{
    if (result.retryAfterSeconds > 0)
        return qMin(result.retryAfterSeconds, 60) * 1000;
    return m_retryBaseDelayMs * (1 << qMax(0, job.retries - 1));
}

QString PresetSyncController::key(const Job &job) const
{
    return job.kind == Kind::Refresh ? QStringLiteral("refresh") : QStringLiteral("preset:") + job.localId;
}

QString PresetSyncController::operation(Kind kind) const
{
    switch (kind) {
    case Kind::Refresh:
        return QStringLiteral("refresh");
    case Kind::Create:
        return QStringLiteral("create");
    case Kind::Update:
        return QStringLiteral("update");
    case Kind::Delete:
        return QStringLiteral("delete");
    }
    return {};
}
