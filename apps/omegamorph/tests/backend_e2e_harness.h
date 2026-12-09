#pragma once

#include <QObject>
#include <QString>
#include <QStringList>

class BackendE2eHarness final : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase();
    void cleanupTestCase();
    void healthEndpointIsReachable();
    void bootstrapCarriesSecondaryProductIdentity();
    void registerLoginMeBalanceLedgerLogoutLifecycle();
    void refreshRotationPositivePathAndReplayRevocation();
    void streamingSessionStartReconnectAndIdempotentEnd();
    void balanceWebSocketHelloBalanceAndPingPong();
    void orderLifecycleWithManualProvider();

private:
    QString m_baseUrl;
    QString m_runTag;
    QString m_configRevision;
    QStringList m_issuedSecrets;
    int m_accountCounter = 0;
};
