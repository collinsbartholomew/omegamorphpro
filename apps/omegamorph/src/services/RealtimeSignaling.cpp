#include "RealtimeSignaling.h"

RealtimeSignaling::RealtimeSignaling(QObject *parent)
    : DecartLiveKitSession(parent)
{
    connect(this, &DecartLiveKitSession::errorOccurred, this,
            [this](const QString &, const QString &) { syncLastErrorNotification(); });
    // disconnectFromProxy() clears the error without emitting errorOccurred.
    // Its sessionIdChanged notification is the single teardown hook that runs
    // after that clear, including when invoked through the base-class API.
    connect(this, &DecartLiveKitSession::sessionIdChanged, this,
            [this]() { syncLastErrorNotification(); });
}

RealtimeSignaling::RealtimeSignaling(const QString &productId, const QString &deviceId,
                                     QObject *parent)
    : RealtimeSignaling(parent)
{
    setProductId(productId);
    setDeviceId(deviceId);
}

void RealtimeSignaling::syncLastErrorNotification()
{
    const QString current = lastError();
    if (current == m_notifiedLastError)
        return;
    m_notifiedLastError = current;
    emit lastErrorChanged();
}

void RealtimeSignaling::setProductId(const QString &productId)
{
    m_productId = productId;
}

void RealtimeSignaling::setDeviceId(const QString &deviceId)
{
    m_deviceId = deviceId;
}

void RealtimeSignaling::connectToProxy(const QString &wsBaseUrl, const QString &token,
                                       const QString &model, const QString &tier,
                                       const QString &intentSessionId, const QString &deviceId)
{
    if (!deviceId.isEmpty())
        setDeviceId(deviceId);
    DecartLiveKitSession::connectToProxy(wsBaseUrl, token, model, tier, intentSessionId);
}
