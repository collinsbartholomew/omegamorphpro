#pragma once

#include <QByteArray>
#include <QObject>
#include <QTemporaryDir>

class SettingsSecureStoreIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase();
    void init();
    void apiUrlNormalization_data();
    void apiUrlNormalization();
    void apiUrlRejection_data();
    void apiUrlRejection();
    void productIdValidation();
    void environmentPrecedenceAndInvalidConfiguration();
    void settingsRoundTripAndBootstrap();
    void capabilityProfilesMatchNativeForwarding();
    void invalidPersistedSettingsFallBack();
    void genericSettingsRejectSecretsAndOversizedValues();
    void secureStoreBackendContract();
    void secureTokenRoundTripRotationAndRemoval();
    void invalidKeysAndOversizedValues();
    void corruptedVaultIsRejectedAndRecoverable();
    void vaultPermissionsAndNoPlaintextSecrets();
    void repeatedDeviceIdentityIsStable();
    void settingsStayInApplicationScope();
    void settingsRecoverAfterBlockedStorage();
    void secureStoreVaultOutageAndRecovery();
    void secureStoreColdVaultRejectsUnusableKey();
    void secureStoreOutageRecoveryCycles();
    void secureStoreCorruptionOutageInterleave();
    void applicationScopeFallbacksSurviveRestartChurn();
    void qsettingsRecoveryChurnAfterRepeatedBlocking();
    void localeChoicePersistenceChurn();
#if defined(OMEGAMORPH_SECURESTORE_NATIVE_TEST_DOUBLE)
    void nativeBackendWithoutVaultIgnoresBlockedFileStorage();
    void nativeOutageFallbackRecoveryAndIsolation();
    void nativeOnlyStoreChurnWithBlockedFileStorage();
    void nativeOutageRepeatedCycles();
    void nativeRemoveFailureDeletesFallbackAndRequiresRetry();
#endif
    void productIdentityMatchesApiClientContract();
    void cleanupTestCase();

private:
    QTemporaryDir m_temporary;
    QByteArray m_previousHome;
    QByteArray m_previousDataHome;
    QByteArray m_previousConfigHome;
    QByteArray m_previousApiUrl;
    bool m_hadHome = false;
    bool m_hadDataHome = false;
    bool m_hadConfigHome = false;
    bool m_hadApiUrl = false;
    int m_previousSettingsFormat = 0;
};

// Controls for the optional in-process libsecret API double. These are never
// present in production builds and never contact a host secret service.
#if defined(OMEGAMORPH_SECURESTORE_NATIVE_TEST_DOUBLE)
void secureStoreTestNativeReset();
void secureStoreTestNativeSetOutage(bool outage);
bool secureStoreTestNativeContains(const QString &key);
QString secureStoreTestNativeValue(const QString &key);
#endif

// The parent integration binary owns QCoreApplication and invokes this suite.
int runSettingsSecureStoreIntegrationTests(int &argc, char **argv);
