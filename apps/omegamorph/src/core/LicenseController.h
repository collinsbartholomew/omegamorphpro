#pragma once

#include <QObject>
#include <QPointer>
#include <QString>
#include <QStringList>
#include <QVariantMap>

class ApiClient;
class BillingModel;
struct ApiResult;

// Native owner of the product-license workflow previously implemented in
// AccessKeysPage.qml. No Q_PROPERTY exposes a plaintext license key and this
// controller never writes key material to QSettings, SecureStore, or disk.
//
// One-time secret lifecycle: the activation response may return the license
// plaintext exactly once. It is kept in memory only, is never exposed to QML,
// and is discarded only by an explicit copy/take/clear, by a new activation, or
// by a reset. Status and lookup reads never consume it, so a background
// refresh cannot destroy material the user has not copied yet.
class LicenseController final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(LicenseController)

    Q_PROPERTY(QVariantMap license READ license NOTIFY licenseChanged)
    Q_PROPERTY(QVariantMap creditSnapshot READ creditSnapshot NOTIFY creditsChanged)
    Q_PROPERTY(bool preferCreditSnapshot READ preferCreditSnapshot NOTIFY creditsChanged)
    Q_PROPERTY(QString maskedSecret READ maskedSecret NOTIFY maskedSecretChanged)
    Q_PROPERTY(QString displayedSecret READ displayedSecret NOTIFY maskedSecretChanged)
    Q_PROPERTY(QString pendingActivationMask READ pendingActivationMask NOTIFY pendingActivationMaskChanged)
    Q_PROPERTY(bool activationCompleted READ activationCompleted NOTIFY activationStateChanged)
    Q_PROPERTY(bool revealConsumed READ revealConsumed NOTIFY activationStateChanged)
    Q_PROPERTY(bool activationSecretAvailable READ activationSecretAvailable NOTIFY activationStateChanged)
    Q_PROPERTY(quint64 statusOperation READ statusOperation NOTIFY statusOperationChanged)
    Q_PROPERTY(quint64 activationOperation READ activationOperation NOTIFY activationOperationChanged)
    Q_PROPERTY(bool statusLoading READ statusLoading NOTIFY statusOperationChanged)
    Q_PROPERTY(bool activating READ activating NOTIFY activationOperationChanged)
    Q_PROPERTY(bool statusLoaded READ statusLoaded NOTIFY statusLoadedChanged)
    Q_PROPERTY(QString statusError READ statusError NOTIFY statusErrorChanged)
    Q_PROPERTY(QString activationError READ activationError NOTIFY activationErrorChanged)
    Q_PROPERTY(bool licenseFound READ licenseFound NOTIFY licenseChanged)
    Q_PROPERTY(bool licenseValid READ licenseValid NOTIFY licenseChanged)
    Q_PROPERTY(bool creditsLoading READ creditsLoading NOTIFY creditsLoadingChanged)
    Q_PROPERTY(bool creditsAvailable READ creditsAvailable NOTIFY creditsChanged)
    Q_PROPERTY(QString creditsError READ creditsError NOTIFY creditsErrorChanged)
    Q_PROPERTY(double creditBalance READ creditBalance NOTIFY creditsChanged)
    Q_PROPERTY(double bonusBalance READ bonusBalance NOTIFY creditsChanged)
    Q_PROPERTY(double totalCredits READ totalCredits NOTIFY creditsChanged)
    Q_PROPERTY(double balance READ totalCredits NOTIFY creditsChanged)

    // Caller's own key list (GET /user/api-keys/list). Plaintext secrets are
    // never served by the backend, so entries carry ids, plans, device
    // bindings and expiry only.
    Q_PROPERTY(QVariantList apiKeys READ apiKeys NOTIFY apiKeysChanged)
    Q_PROPERTY(bool apiKeysLoading READ apiKeysLoading NOTIFY apiKeysOperationChanged)
    Q_PROPERTY(QString apiKeysError READ apiKeysError NOTIFY apiKeysErrorChanged)

    Q_PROPERTY(bool genericKeyAdminSupported READ genericKeyAdminSupported CONSTANT)
    Q_PROPERTY(bool genericKeyAdminAvailable READ genericKeyAdminAvailable CONSTANT)
    Q_PROPERTY(QString genericKeyAdminUnavailableReason READ genericKeyAdminUnavailableReason CONSTANT)
    Q_PROPERTY(bool canCreateKey READ canCreateKey CONSTANT)
    Q_PROPERTY(bool canEditKey READ canEditKey CONSTANT)
    Q_PROPERTY(bool canDeleteKey READ canDeleteKey CONSTANT)
    Q_PROPERTY(bool canRevokeKey READ canRevokeKey CONSTANT)
    Q_PROPERTY(bool canManageCreditLimits READ canManageCreditLimits CONSTANT)

public:
    explicit LicenseController(ApiClient *apiClient = nullptr,
                               BillingModel *billingModel = nullptr,
                               QObject *parent = nullptr);
    ~LicenseController() override;

    QVariantMap license() const { return m_license; }
    QVariantMap creditSnapshot() const { return m_creditSnapshot; }
    bool preferCreditSnapshot() const { return m_preferCreditSnapshot; }
    QString maskedSecret() const { return m_maskedSecret; }
    QString displayedSecret() const;
    QString pendingActivationMask() const { return m_pendingActivationMask; }
    bool activationCompleted() const { return m_activationCompleted; }
    bool revealConsumed() const { return m_revealConsumed; }
    bool activationSecretAvailable() const { return !m_oneTimeSecret.isEmpty(); }
    quint64 statusOperation() const { return m_statusOperation; }
    quint64 activationOperation() const { return m_activationOperation; }
    bool statusLoading() const { return m_statusOperation != 0; }
    bool activating() const { return m_activationOperation != 0; }
    bool statusLoaded() const { return m_statusLoaded; }
    QString statusError() const { return m_statusError; }
    QString activationError() const { return m_activationError; }
    bool licenseFound() const;
    bool licenseValid() const;
    bool creditsLoading() const;
    bool creditsAvailable() const;
    QString creditsError() const;
    double creditBalance() const;
    double bonusBalance() const;
    double totalCredits() const;

    QVariantList apiKeys() const { return m_apiKeys; }
    bool apiKeysLoading() const { return m_apiKeysOperation != 0; }
    QString apiKeysError() const { return m_apiKeysError; }

    bool genericKeyAdminSupported() const { return false; }
    bool genericKeyAdminAvailable() const { return false; }
    QString genericKeyAdminUnavailableReason() const;
    bool canCreateKey() const { return false; }
    bool canEditKey() const { return false; }
    bool canDeleteKey() const { return false; }
    bool canRevokeKey() const { return false; }
    bool canManageCreditLimits() const { return false; }

    static QString maskSecret(const QString &secret);
    static bool isValidKey(const QString &key);

    // Native C++ callers may consume the activation plaintext once. This is
    // intentionally neither a slot nor Q_INVOKABLE, so QML cannot retrieve it.
    QString takeActivationSecret();

public slots:
    // Calls to an already-active operation of the same kind coalesce to its
    // existing id. A lookup supersedes an in-flight status read (and the
    // other way round) because the two are different service contracts.
    quint64 refreshStatus(const QString &key = {});
    quint64 lookup(const QString &key = {});
    quint64 lookupKey(const QString &key = {});
    quint64 lookupLicenseKey(const QString &key = {});
    quint64 activate(const QString &key);
    quint64 activateLicenseKey(const QString &key);
    quint64 refreshCredits();
    quint64 refreshApiKeys();
    bool refresh();

    // The activation response's plaintext is never exposed as a Q_PROPERTY or
    // method result. Successful native copying consumes it exactly once.
    Q_INVOKABLE bool copyActivationSecretToClipboard();
    void clearActivationSecret();
    QString validationError(const QString &key) const;

    void resetLicense();
    void reset();
    void shutdown();

signals:
    void licenseChanged();
    void maskedSecretChanged();
    void pendingActivationMaskChanged();
    void activationStateChanged();
    void statusOperationChanged();
    void activationOperationChanged();
    void statusLoadedChanged();
    void statusErrorChanged();
    void activationErrorChanged();
    void creditsChanged();
    void creditsLoadingChanged();
    void creditsErrorChanged();
    void apiKeysChanged();
    void apiKeysOperationChanged();
    void apiKeysErrorChanged();

    void activationSucceeded();
    void statusRefreshed();
    void operationFailed(const QString &message);

private:
    enum class StatusRequestKind {
        Status,
        Lookup
    };

    quint64 startStatusRequest(const QString &key, StatusRequestKind kind);
    void handleApiResult(quint64 operationId, const ApiResult &result);
    void handleApiKeysResult(const ApiResult &result);
    void setApiKeys(const QVariantList &keys);
    void setApiKeysError(const QString &error);
    void clearApiKeysOperation();
    void handleStatusResult(const ApiResult &result);
    void handleActivationResult(const ApiResult &result);
    bool parseLicense(const QVariantMap &data, bool activation, QVariantMap &parsed,
                      QString &plaintext) const;
    bool applyCredits(const QVariantMap &credits);
    void clearCreditSnapshot();
    void handleBillingBalanceChanged();
    void cancelStatusOperation();
    void clearStatusOperation();
    void clearActivationOperation();
    void clearOneTimeSecret(bool consumed);
    void setLicense(const QVariantMap &license);
    void setMaskedSecret(const QString &masked);
    void setPendingActivationMask(const QString &masked);
    void setStatusLoaded(bool loaded);
    void setStatusError(const QString &error);
    void setActivationError(const QString &error);
    void setActivationOperation(quint64 operationId);
    QString resultMessage(const ApiResult &result, const QString &fallback,
                          const QStringList &secrets) const;
    QString sanitizedMessage(QString message, const QStringList &secrets) const;
    QStringList secretsIn(const QVariantMap &data) const;
    quint64 nextEpoch();

    QPointer<ApiClient> m_api;
    QPointer<BillingModel> m_billing;
    QVariantMap m_license;
    QVariantMap m_creditSnapshot;
    QVariantList m_apiKeys;
    QString m_apiKeysError;
    QString m_maskedSecret;
    QString m_pendingActivationMask;
    QString m_statusError;
    QString m_activationError;
    QString m_statusSecret;
    QString m_activationSecret;
    QString m_oneTimeSecret;
    StatusRequestKind m_statusRequestKind = StatusRequestKind::Status;
    quint64 m_statusOperation = 0;
    quint64 m_activationOperation = 0;
    quint64 m_apiKeysOperation = 0;
    quint64 m_apiKeysEpoch = 0;
    quint64 m_epoch = 1;
    quint64 m_statusEpoch = 0;
    quint64 m_activationEpoch = 0;
    bool m_statusLoaded = false;
    bool m_activationCompleted = false;
    bool m_revealConsumed = false;
    bool m_preferCreditSnapshot = false;
    bool m_shuttingDown = false;
};
