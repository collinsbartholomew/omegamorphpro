#pragma once

#include <QHash>
#include <QObject>
#include <QPointer>
#include <QSettings>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>

#include <optional>

#include "services/CardFieldValidation.h"

class ApiClient;
struct ApiResult;

class BillingModel final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(BillingModel)

    Q_PROPERTY(double creditBalance READ creditBalance NOTIFY balanceChanged)
    Q_PROPERTY(double bonusBalance READ bonusBalance NOTIFY balanceChanged)
    Q_PROPERTY(double totalCredits READ totalCredits NOTIFY balanceChanged)
    Q_PROPERTY(double balance READ totalCredits NOTIFY balanceChanged)
    Q_PROPERTY(QString plan READ plan NOTIFY planChanged)
    Q_PROPERTY(bool balanceLoaded READ balanceLoaded NOTIFY balanceLoadedChanged)
    Q_PROPERTY(bool balanceLoading READ balanceLoading NOTIFY balanceLoadingChanged)
    Q_PROPERTY(QString balanceError READ balanceError NOTIFY balanceErrorChanged)
    Q_PROPERTY(int lowCreditThreshold READ lowCreditThreshold NOTIFY creditThresholdsChanged)
    Q_PROPERTY(int criticalCreditThreshold READ criticalCreditThreshold NOTIFY creditThresholdsChanged)

    Q_PROPERTY(QVariantList packages READ packages NOTIFY packagesChanged)
    Q_PROPERTY(QStringList providers READ providers NOTIFY providersChanged)
    Q_PROPERTY(QString selectedPackageKey READ selectedPackageKey WRITE selectPackage NOTIFY selectionChanged)
    Q_PROPERTY(QString selectedProvider READ selectedProvider WRITE setSelectedProvider NOTIFY selectedProviderChanged)
    Q_PROPERTY(QString provider READ selectedProvider WRITE setSelectedProvider NOTIFY selectedProviderChanged)
    Q_PROPERTY(QString currency READ currency NOTIFY packagesChanged)
    Q_PROPERTY(QVariantMap selectedPackage READ selectedPackage NOTIFY selectionChanged)
    Q_PROPERTY(bool packagesLoaded READ packagesLoaded NOTIFY packagesLoadedChanged)
    Q_PROPERTY(bool packagesLoading READ packagesLoading NOTIFY packagesLoadingChanged)
    Q_PROPERTY(QString packagesError READ packagesError NOTIFY packagesErrorChanged)
    Q_PROPERTY(bool customSelected READ customSelected NOTIFY selectionChanged)
    Q_PROPERTY(double customAmountUsd READ customAmountUsd WRITE setCustomAmountUsd NOTIFY customAmountChanged)
    Q_PROPERTY(int customMinUsd READ customMinUsd CONSTANT)
    Q_PROPERTY(int customMaxUsd READ customMaxUsd CONSTANT)
    Q_PROPERTY(bool customAmountValid READ customAmountValid NOTIFY customAmountChanged)
    Q_PROPERTY(QString customAmountError READ customAmountError NOTIFY customAmountChanged)
    Q_PROPERTY(QString customAmountHint READ customAmountHint CONSTANT)
    Q_PROPERTY(bool customPurchaseSupported READ customPurchaseSupported CONSTANT)
    Q_PROPERTY(QString customUnavailableReason READ customUnavailableReason CONSTANT)
    Q_PROPERTY(bool canCheckout READ canCheckout NOTIFY checkoutStateChanged)
    Q_PROPERTY(QString checkoutUnavailableReason READ checkoutUnavailableReason NOTIFY checkoutStateChanged)

    Q_PROPERTY(QVariantList ledgerEntries READ ledgerEntries NOTIFY ledgerChanged)
    Q_PROPERTY(QVariantList transactions READ transactions NOTIFY transactionsChanged)
    Q_PROPERTY(int transactionCount READ transactionCount NOTIFY transactionsChanged)
    Q_PROPERTY(bool ledgerLoaded READ ledgerLoaded NOTIFY ledgerLoadedChanged)
    Q_PROPERTY(bool ledgerLoading READ ledgerLoading NOTIFY ledgerLoadingChanged)
    Q_PROPERTY(QString ledgerError READ ledgerError NOTIFY ledgerErrorChanged)
    Q_PROPERTY(bool refreshing READ refreshing NOTIFY refreshStateChanged)

    // Auto top-up settings (GET/POST /user/auto-top-up) and refund requests
    // (POST /user/refund).
    Q_PROPERTY(bool autoTopUpEnabled READ autoTopUpEnabled NOTIFY autoTopUpChanged)
    Q_PROPERTY(double autoTopUpThreshold READ autoTopUpThreshold NOTIFY autoTopUpChanged)
    Q_PROPERTY(double autoTopUpAmount READ autoTopUpAmount NOTIFY autoTopUpChanged)
    Q_PROPERTY(bool autoTopUpLoaded READ autoTopUpLoaded NOTIFY autoTopUpChanged)
    Q_PROPERTY(bool autoTopUpLoading READ autoTopUpLoading NOTIFY autoTopUpLoadingChanged)
    Q_PROPERTY(QString autoTopUpError READ autoTopUpError NOTIFY autoTopUpErrorChanged)
    Q_PROPERTY(bool refundInFlight READ refundInFlight NOTIFY refundStateChanged)
    Q_PROPERTY(QString refundError READ refundError NOTIFY refundStateChanged)

    Q_PROPERTY(OrderState orderState READ orderState NOTIFY orderStateChanged)
    Q_PROPERTY(QString orderStateName READ orderStateName NOTIFY orderStateChanged)
    Q_PROPERTY(QString orderStatus READ orderStatus NOTIFY orderChanged)
    Q_PROPERTY(QVariantMap activeOrder READ activeOrder NOTIFY orderChanged)
    Q_PROPERTY(QVariantMap currentOrder READ activeOrder NOTIFY orderChanged)
    Q_PROPERTY(QString currentOrderId READ currentOrderId NOTIFY orderChanged)
    Q_PROPERTY(QString pendingOrderId READ pendingOrderId NOTIFY pendingOrderChanged)
    Q_PROPERTY(QString pendingProviderRef READ pendingProviderRef NOTIFY pendingOrderChanged)
    Q_PROPERTY(QVariantMap pendingOrder READ pendingOrder NOTIFY pendingOrderChanged)
    Q_PROPERTY(bool pendingOrderRestored READ pendingOrderRestored NOTIFY pendingOrderChanged)
    Q_PROPERTY(bool pendingDeepLink READ pendingDeepLink NOTIFY pendingOrderChanged)
    Q_PROPERTY(bool paymentPending READ paymentPending NOTIFY pendingOrderChanged)
    Q_PROPERTY(bool orderBusy READ orderBusy NOTIFY orderStateChanged)
    Q_PROPERTY(bool canVerify READ canVerify NOTIFY orderStateChanged)
    Q_PROPERTY(bool canCancel READ canCancel NOTIFY orderStateChanged)
    Q_PROPERTY(QString authorizationUrl READ authorizationUrl NOTIFY orderChanged)
    Q_PROPERTY(QString payAddress READ payAddress NOTIFY orderChanged)
    Q_PROPERTY(double payAmount READ payAmount NOTIFY orderChanged)
    Q_PROPERTY(QString payCurrency READ payCurrency NOTIFY orderChanged)
    Q_PROPERTY(QString network READ network NOTIFY orderChanged)
    Q_PROPERTY(QString cryptoStatus READ cryptoStatus NOTIFY orderChanged)

    Q_PROPERTY(bool polling READ polling NOTIFY pollingChanged)
    Q_PROPERTY(bool pollInFlight READ pollInFlight NOTIFY pollingChanged)
    Q_PROPERTY(int pollCount READ pollCount NOTIFY pollCountChanged)
    Q_PROPERTY(int maxPollAttempts READ maxPollAttempts WRITE setMaxPollAttempts NOTIFY pollPolicyChanged)
    Q_PROPERTY(int nextPollDelayMs READ nextPollDelayMs NOTIFY pollingChanged)
    Q_PROPERTY(bool pollExhausted READ pollExhausted NOTIFY pollingChanged)

    Q_PROPERTY(QString paymentError READ paymentError NOTIFY paymentErrorChanged)
    Q_PROPERTY(QString errorMessage READ paymentError NOTIFY paymentErrorChanged)
    Q_PROPERTY(QString paymentErrorCode READ paymentErrorCode NOTIFY paymentErrorChanged)
    Q_PROPERTY(int paymentErrorStatus READ paymentErrorStatus NOTIFY paymentErrorChanged)
    Q_PROPERTY(quint64 paymentErrorOperationId READ paymentErrorOperationId NOTIFY paymentErrorChanged)
    Q_PROPERTY(bool paymentErrorRetryable READ paymentErrorRetryable NOTIFY paymentErrorChanged)
    Q_PROPERTY(bool hasPaymentError READ hasPaymentError NOTIFY paymentErrorChanged)
    Q_PROPERTY(QVariantMap paymentErrorDetails READ paymentErrorDetails NOTIFY paymentErrorChanged)

    Q_PROPERTY(bool autoTopUpSupported READ autoTopUpSupported CONSTANT)
    Q_PROPERTY(bool refundsSupported READ refundsSupported CONSTANT)
    Q_PROPERTY(bool billingPortalSupported READ billingPortalSupported CONSTANT)
    Q_PROPERTY(bool receiptsSupported READ receiptsSupported CONSTANT)
    Q_PROPERTY(QString autoTopUpUnavailableReason READ autoTopUpUnavailableReason CONSTANT)
    Q_PROPERTY(QString refundsUnavailableReason READ refundsUnavailableReason CONSTANT)
    Q_PROPERTY(QString billingPortalUnavailableReason READ billingPortalUnavailableReason CONSTANT)

public:
    enum OrderState {
        Idle,
        Creating,
        Pending,
        Returning,
        Verifying,
        Paid,
        Provisioning,
        Provisioned,
        Cancelling,
        Cancelled,
        Failed,
        Expired,
        Refunded,
        Error
    };
    Q_ENUM(OrderState)

    static constexpr int LedgerLimit = 50;
    static constexpr int DefaultMaxPollAttempts = 36;
    static constexpr int InitialPollDelayMs = 5000;
    static constexpr int MaximumPollDelayMs = 30000;
    static constexpr int CustomMinimumUsd = 501;
    static constexpr int CustomMaximumUsd = 5000;

    explicit BillingModel(ApiClient *apiClient = nullptr, QObject *parent = nullptr);
    ~BillingModel() override;

    double creditBalance() const;
    double bonusBalance() const;
    double totalCredits() const;
    QString plan() const;
    bool balanceLoaded() const;
    bool balanceLoading() const;
    QString balanceError() const;
    int lowCreditThreshold() const;
    int criticalCreditThreshold() const;

    QVariantList packages() const;
    QStringList providers() const;
    QString selectedPackageKey() const;
    QString selectedProvider() const;
    QString currency() const;
    QVariantMap selectedPackage() const;
    bool packagesLoaded() const;
    bool packagesLoading() const;
    QString packagesError() const;
    bool customSelected() const;
    double customAmountUsd() const;
    int customMinUsd() const;
    int customMaxUsd() const;
    bool customAmountValid() const;
    QString customAmountError() const;
    QString customAmountHint() const;
    bool customPurchaseSupported() const;
    QString customUnavailableReason() const;
    bool canCheckout() const;
    QString checkoutUnavailableReason() const;

    QVariantList ledgerEntries() const;
    QVariantList transactions() const;
    int transactionCount() const;
    bool ledgerLoaded() const;
    bool ledgerLoading() const;
    QString ledgerError() const;
    bool refreshing() const;

    OrderState orderState() const;
    QString orderStateName() const;
    QString orderStatus() const;
    QVariantMap activeOrder() const;
    QString currentOrderId() const;
    QString pendingOrderId() const;
    QString pendingProviderRef() const;
    QVariantMap pendingOrder() const;
    bool pendingOrderRestored() const;
    bool pendingDeepLink() const;
    bool paymentPending() const;
    bool orderBusy() const;
    bool canVerify() const;
    bool canCancel() const;
    QString authorizationUrl() const;
    QString payAddress() const;
    double payAmount() const;
    QString payCurrency() const;
    QString network() const;
    QString cryptoStatus() const;

    bool polling() const;
    bool pollInFlight() const;
    int pollCount() const;
    int maxPollAttempts() const;
    int nextPollDelayMs() const;
    bool pollExhausted() const;

    QString paymentError() const;
    QString paymentErrorCode() const;
    int paymentErrorStatus() const;
    quint64 paymentErrorOperationId() const;
    bool paymentErrorRetryable() const;
    bool hasPaymentError() const;
    QVariantMap paymentErrorDetails() const;

    bool autoTopUpSupported() const;
    bool refundsSupported() const;
    bool billingPortalSupported() const;
    bool receiptsSupported() const;
    QString autoTopUpUnavailableReason() const;
    QString refundsUnavailableReason() const;
    QString billingPortalUnavailableReason() const;

    bool autoTopUpEnabled() const { return m_autoTopUpEnabled; }
    double autoTopUpThreshold() const { return m_autoTopUpThreshold; }
    double autoTopUpAmount() const { return m_autoTopUpAmount; }
    bool autoTopUpLoaded() const { return m_autoTopUpLoaded; }
    bool autoTopUpLoading() const { return activeRequestId(RequestKind::AutoTopUp) != 0; }
    QString autoTopUpError() const { return m_autoTopUpError; }
    bool refundInFlight() const { return activeRequestId(RequestKind::Refund) != 0; }
    QString refundError() const { return m_refundError; }

    Q_INVOKABLE QVariantMap packageForKey(const QString &packageKey) const;
    Q_INVOKABLE bool providerAvailable(const QString &provider) const;
    Q_INVOKABLE bool setCustomAmountText(const QString &text);
    /// Validate the four card fields (Luhn/expiry/CVV/shape — no crypto) and
    /// normalize them into the backend's PLAINTEXT `flutterwave_card` wire
    /// shape {card_number, expiry_month, expiry_year, cvv}. Returns
    /// {ok:true, card:{...}} on success or {ok:false, error:<stable code>} —
    /// never card data, never a log line. QML maps the code to a message and
    /// hands the card map back to createOrder()/checkout(). Encryption is the
    /// backend's job; the merchant key never ships to this device.
    Q_INVOKABLE QVariantMap validateFlutterwaveCard(const QString &cardNumber,
                                                    const QString &expiryMonth,
                                                    const QString &expiryYear,
                                                    const QString &cvv);

    static bool isValidOrderId(const QString &orderId);
    static bool isValidProviderReference(const QString &reference);
    static bool isTerminalStatus(const QString &status);
    static QVariantMap mapLedgerEntry(const QVariantMap &entry);

public slots:
    quint64 refreshBalance();
    quint64 refreshPackages();
    quint64 refreshLedger();
    quint64 refreshAutoTopUp();
    bool saveAutoTopUp(bool enabled, double threshold, double amount);
    bool requestRefund(const QString &orderId = {}, const QString &reason = {});
    void refresh();
    void refreshAll();

    void selectPackage(const QString &packageKey);
    void selectCustomPack();
    void selectCustomPackage(double amountUsd);
    void setCustomAmountUsd(double amountUsd);
    void clearCustomAmount();
    void setSelectedProvider(const QString &provider);
    void setProvider(const QString &provider);

    bool createOrder(const QString &provider = {}, const QString &currency = {},
                     const QString &payCurrency = {}, const QVariantMap &flutterwaveCard = {});
    bool checkout(const QString &provider = {}, const QString &currency = {},
                  const QString &payCurrency = {}, const QVariantMap &flutterwaveCard = {});
    bool verifyOrder(const QString &orderId = {}, const QString &reference = {});
    bool verifyPaymentOrder(const QString &orderId = {}, const QString &reference = {});
    bool fetchOrderStatus(const QString &orderId = {});
    bool refreshOrderStatus(const QString &orderId = {});
    bool cancelOrder(const QString &orderId = {});
    bool cancelPaymentOrder(const QString &orderId = {});

    bool handleDeepLink(const QString &orderIdOrUrl, const QString &reference = {});
    bool handlePaymentReturn(const QString &orderIdOrUrl, const QString &reference = {});
    bool resumePendingOrder();
    void clearCompletedOrder();

    bool startPolling();
    void stopPolling();
    bool pollNow();
    void setMaxPollAttempts(int attempts);

    bool applyBalanceUpdate(const QVariantMap &balance);
    bool applyPackages(const QVariantMap &catalog);
    bool applyLedger(const QVariantList &entries);
    void clearPaymentError();
    void reset();
    void shutdown();
    void handleApiResult(quint64 operationId, const ApiResult &result);

signals:
    void balanceChanged();
    void planChanged();
    void balanceLoadedChanged();
    void balanceLoadingChanged();
    void balanceErrorChanged();
    void creditThresholdsChanged();
    void packagesChanged();
    void providersChanged();
    void selectionChanged();
    void selectedProviderChanged();
    void customAmountChanged();
    void packagesLoadedChanged();
    void packagesLoadingChanged();
    void packagesErrorChanged();
    void checkoutStateChanged();
    void ledgerChanged();
    void transactionsChanged();
    void ledgerLoadedChanged();
    void ledgerLoadingChanged();
    void ledgerErrorChanged();
    void refreshStateChanged();
    void autoTopUpChanged();
    void autoTopUpLoadingChanged();
    void autoTopUpErrorChanged();
    void refundStateChanged();
    void refundSucceeded(const QString &message);
    void orderStateChanged();
    void orderChanged();
    void pendingOrderChanged();
    void pollingChanged();
    void pollCountChanged();
    void pollPolicyChanged();
    void paymentErrorChanged();
    void loadErrorOccurred(const QString &resource, const QVariantMap &error);
    void paymentErrorOccurred(const QVariantMap &error);
    void orderCreated(const QVariantMap &order);
    void orderUpdated(const QVariantMap &order);
    void orderProvisioned(const QVariantMap &order);
    void orderCancelled(const QVariantMap &order);
    void orderFailed(const QVariantMap &order);
    void checkoutRequested(const QString &authorizationUrl);
    void paymentReturnHandled(const QString &orderId);
    void pollingExhausted(const QString &orderId);

private:
    enum class RequestKind {
        Balance,
        Packages,
        Ledger,
        Create,
        Verify,
        Status,
        Cancel,
        Poll,
        AutoTopUp,
        Refund
    };

    struct Request {
        RequestKind kind = RequestKind::Balance;
        quint64 generation = 0;
        // Snapshot epoch of the resource this request reads. A balance or
        // package response is dropped when a newer external update for the
        // same resource was applied while the request was in flight.
        quint64 snapshotEpoch = 0;
        QString orderId;
    };

    quint64 trackRequest(quint64 operationId, RequestKind kind, const QString &orderId = {});
    std::optional<Request> takeRequest(quint64 operationId);
    bool requestActive(RequestKind kind) const;
    quint64 activeRequestId(RequestKind kind) const;
    void cancelRequests(const QList<RequestKind> &kinds);
    void cancelOrderRequests();
    void finishRefreshSignals();
    void handleBalanceResult(const ApiResult &result);
    void handlePackagesResult(const ApiResult &result);
    void handleLedgerResult(const ApiResult &result);
    void handleAutoTopUpResult(const ApiResult &result);
    void handleRefundResult(const ApiResult &result);
    bool applyAutoTopUp(const QVariantMap &payload);
    void setAutoTopUpError(const QString &error);
    void setRefundError(const QString &error);
    void handleOrderResult(const Request &request, const ApiResult &result);
    void handleOrderFailure(const Request &request, const ApiResult &result);
    bool applyOrderPayload(const Request &request, const QVariantMap &payload);
    QVariantMap normalizedOrder(const QVariantMap &payload, const QVariantMap &previous = {}) const;
    void setOrderState(OrderState state);
    void setActiveOrder(const QVariantMap &order);
    void setPendingIdentity(const QString &orderId, const QString &reference, bool deepLink);
    void persistPendingOrder();
    void restorePendingOrder();
    void clearPendingPersistence();
    void schedulePoll(int delayMs);
    void scheduleNextPoll(const ApiResult *result = nullptr);
    bool dispatchPoll();
    void completeTerminalOrder(OrderState state);
    void rebuildTransactions();
    void setBalanceError(const QString &error);
    void setPackagesError(const QString &error);
    void setLedgerError(const QString &error);
    void setPaymentError(const QString &code, const QString &message, int status = 0,
                         quint64 operationId = 0, bool retryable = false);
    void setPaymentError(const ApiResult &result);
    QVariantMap errorDetails(const ApiResult &result) const;
    QString resultMessage(const ApiResult &result) const;
    bool resultRetryable(const ApiResult &result) const;
    void emitCheckoutStateChanged();
    void emitPollingChanged();
    void notifyRequestState(RequestKind kind);
    void pausePollTimer();
    void exhaustPolling();
    bool isOrderRequest(RequestKind kind) const;
    QString selectedFixedPackageKey() const;
    QVariantMap currentSelection() const;
    QString safeAuthorizationUrl(const QVariantMap &order) const;

    QPointer<ApiClient> m_api;
    QHash<quint64, Request> m_requests;
    QTimer m_pollTimer;
    QSettings m_settings;
    quint64 m_orderGeneration = 0;
    quint64 m_balanceEpoch = 0;
    quint64 m_packagesEpoch = 0;

    double m_creditBalance = 0.0;
    double m_bonusBalance = 0.0;
    double m_totalCredits = 0.0;
    QString m_plan;
    bool m_balanceLoaded = false;
    QString m_balanceError;
    // Reference defaults until the server bootstrap publishes thresholds.
    int m_lowCreditThreshold = 600;
    int m_criticalCreditThreshold = 120;

    QVariantList m_packages;
    QStringList m_providers;
    QString m_selectedPackageKey;
    QString m_selectedProvider;
    QString m_currency;
    bool m_packagesLoaded = false;
    QString m_packagesError;
    bool m_customSelected = false;
    double m_customAmountUsd = 0.0;

    QVariantList m_ledgerEntries;
    QVariantList m_transactions;
    bool m_ledgerLoaded = false;
    QString m_ledgerError;

    bool m_autoTopUpEnabled = false;
    double m_autoTopUpThreshold = 500.0;
    double m_autoTopUpAmount = 0.0;
    bool m_autoTopUpLoaded = false;
    QString m_autoTopUpError;
    QString m_refundError;

    OrderState m_orderState = Idle;
    QVariantMap m_activeOrder;
    QString m_pendingOrderId;
    QString m_pendingProviderRef;
    bool m_pendingOrderRestored = false;
    bool m_pendingDeepLink = false;
    bool m_pollRequested = false;
    bool m_pollExhausted = false;
    int m_pollCount = 0;
    int m_maxPollAttempts = DefaultMaxPollAttempts;
    int m_nextPollDelayMs = 0;
    QString m_checkoutRequestedOrderId;

    QString m_paymentError;
    QString m_paymentErrorCode;
    int m_paymentErrorStatus = 0;
    quint64 m_paymentErrorOperationId = 0;
    bool m_paymentErrorRetryable = false;
    QVariantMap m_paymentErrorDetails;
    bool m_shuttingDown = false;
};
