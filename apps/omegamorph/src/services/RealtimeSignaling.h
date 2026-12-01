#pragma once

#include "DecartLiveKitSession.h"

/** OmegaMorph compatibility name for the native Decart LiveKit session.
 *  productId/deviceId are informational only. The one-time REST credential is
 *  already bound to the product and intent; it is not rebuilt or sent again. */
class RealtimeSignaling : public DecartLiveKitSession
{
    Q_OBJECT
    Q_PROPERTY(QString lastError READ lastError NOTIFY lastErrorChanged)

public:
    explicit RealtimeSignaling(QObject *parent = nullptr);
    RealtimeSignaling(const QString &productId, const QString &deviceId,
                      QObject *parent = nullptr);
    ~RealtimeSignaling() override = default;

    Q_DISABLE_COPY(RealtimeSignaling)

    QString productId() const { return m_productId; }
    QString deviceId() const { return m_deviceId; }
    void setProductId(const QString &productId);
    void setDeviceId(const QString &deviceId);

    using DecartLiveKitSession::connectToProxy;

public slots:
    void connectToProxy(const QString &wsBaseUrl, const QString &token, const QString &model,
                        const QString &tier, const QString &intentSessionId,
                        const QString &deviceId);

signals:
    void lastErrorChanged();

private:
    void syncLastErrorNotification();

    QString m_productId = QStringLiteral("secondary");
    QString m_deviceId;
    QString m_notifiedLastError;
};
