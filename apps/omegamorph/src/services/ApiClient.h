#pragma once

#include <QHash>
#include <QJsonObject>
#include <QList>
#include <QNetworkAccessManager>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QUrl>
#include <QVariantList>
#include <QVariantMap>

#include "services/CardFieldValidation.h"

#include <functional>

class QNetworkReply;

struct ApiResult
{
    Q_GADGET
    Q_PROPERTY(bool ok MEMBER ok CONSTANT)
    Q_PROPERTY(bool cancelled MEMBER cancelled CONSTANT)
    Q_PROPERTY(bool stale MEMBER stale CONSTANT)
    Q_PROPERTY(int httpStatus MEMBER httpStatus CONSTANT)
    Q_PROPERTY(int retryAfterSeconds MEMBER retryAfterSeconds CONSTANT)
    Q_PROPERTY(QString code MEMBER code CONSTANT)
    Q_PROPERTY(QString message MEMBER message CONSTANT)
    Q_PROPERTY(QString serverMessage MEMBER serverMessage CONSTANT)
    Q_PROPERTY(QVariantMap data READ qmlData CONSTANT)
    Q_PROPERTY(QVariantList items READ qmlItems CONSTANT)

public:
    // C++ consumers use data/items directly; these accessors are the QML boundary.
    QVariantMap qmlData() const;
    QVariantList qmlItems() const;

    enum class PayloadShape {
        Empty,
        Object,
        Array
    };

    enum class Failure {
        None,
        Configuration,
        Validation,
        Transport,
        Timeout,
        Http,
        InvalidResponse,
        Cancelled,
        Stale,
        Authentication
    };

    quint64 operationId = 0;
    quint64 generation = 0;
    QString operation;
    QString path;
    PayloadShape payloadShape = PayloadShape::Empty;
    Failure failure = Failure::None;
    bool ok = false;
    bool cancelled = false;
    bool stale = false;
    int httpStatus = 0;
    int networkError = 0;
    int retryAfterSeconds = 0;
    QString code;
    QString message;
    QString serverMessage;
    QVariantMap data;
    QVariantList items;
};

Q_DECLARE_METATYPE(ApiResult)

struct IceServer
{
    QStringList urls;
    QString username;
    QString credential;
};

class ApiClient final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(ApiClient)

public:
    explicit ApiClient(QObject *parent = nullptr);
    explicit ApiClient(const QString &productId, QObject *parent = nullptr);
    ~ApiClient() override;

    QString baseUrl() const;
    bool setBaseUrl(const QString &url);
    static bool isValidBaseUrl(const QString &url);

    QString productId() const;
    bool setProductId(const QString &productId);
    static bool isValidProductId(const QString &productId);
    // Validate bootstrap/license canonical identity without aliasing custom products.
    static bool productIdentityMatches(const QString &requested, const QString &canonicalResponse);

    QString deviceId() const;
    bool setDeviceId(const QString &deviceId);
    QString appVersion() const;
    bool setAppVersion(const QString &appVersion);

    void setBearerToken(const QString &token);
    void clearBearerToken();
    bool hasBearerToken() const;
    quint64 tokenEpoch() const;
    bool refreshPending() const;
    void failRefresh();

    using LicenseResultHandler = std::function<void(quint64, const ApiResult &)>;
    void setLicenseResultHandler(LicenseResultHandler handler);
    bool hasLicenseResultHandler() const { return static_cast<bool>(m_licenseResultHandler); }
    void deliverLicenseResult(quint64 operationId, const ApiResult &result);

    static constexpr int maximumPendingNonResourceOperations = 64;
    int pendingOperationCount() const { return static_cast<int>(m_operations.size()); }
    void cancelOperation(quint64 operationId);
    void cancelResource(const QString &resource);
    void cancelAll();
    quint64 currentGeneration(const QString &resource) const;

    quint64 registerAccount(const QString &email, const QString &password,
                            const QString &displayName, bool acceptedTerms,
                            const QString &referralCode = {});
    quint64 login(const QString &email, const QString &password);
    quint64 requestOtpCode(const QString &email);
    quint64 verifyOtpCode(const QString &email, const QString &code);
    quint64 fetchGoogleAuthStatus();
    quint64 startGoogleAuth();
    quint64 pollGoogleAuth(const QString &state);
    quint64 exchangeGoogleAuth(const QString &ticket, const QString &verifier);
    quint64 refreshSession(const QString &refreshToken);
    Q_INVOKABLE quint64 fetchCurrentUser();
    quint64 requestPasswordReset(const QString &email);
    quint64 resetPassword(const QString &token, const QString &password,
                          const QString &email = {});
    quint64 logout(const QString &refreshToken);
    quint64 logoutAll();
    Q_INVOKABLE quint64 exportAccount();
    Q_INVOKABLE quint64 deleteAccount();

    quint64 fetchBootstrap();
    quint64 fetchHealth();
    quint64 ping();
    quint64 fetchPlatformSettings();
    quint64 fetchPaymentGatewaySettings();
    quint64 fetchCryptoSettings();
    quint64 fetchStreamingAvailability();
    quint64 fetchEngineReadiness();
    quint64 fetchDashboardNotification();
    quint64 fetchPlans();
    quint64 fetchActivationPlans();
    quint64 checkUpdate(const QString &platform = {});
    quint64 fetchCatalog();

    Q_INVOKABLE quint64 fetchCharacters();
    Q_INVOKABLE quint64 fetchCharacter(const QString &characterId);
    Q_INVOKABLE quint64 createCharacter(const QString &name, const QString &prompt,
                                        const QString &imageUrl = {});
    Q_INVOKABLE quint64 updateCharacter(const QString &characterId, const QVariantMap &changes);
    Q_INVOKABLE quint64 deleteCharacter(const QString &characterId);

    Q_INVOKABLE quint64 fetchCreditsBalance();
    Q_INVOKABLE quint64 fetchCreditLedger();
    Q_INVOKABLE quint64 fetchLedger();
    quint64 fetchPaymentPackages();
    /// `flutterwaveCard` carries the validated PLAINTEXT v4 card fields
    /// {card_number, expiry_month, expiry_year, cvv} built by
    /// BillingModel::validateFlutterwaveCard. It is REQUIRED when provider is
    /// "flutterwave" (v4 has no hosted checkout) and ignored by every other
    /// rail; an empty/malformed value fails the order locally instead of
    /// sending a request the backend would reject. The fields travel over the
    /// existing TLS API call; the backend encrypts them server-side (the
    /// merchant key never ships to this device).
    quint64 createPaymentOrder(const QString &packageKey, const QString &provider,
                               const QString &currency = {}, const QString &payCurrency = {},
                               const QVariantMap &flutterwaveCard = {});
    quint64 verifyPaymentOrder(const QString &orderId, const QString &reference = {});
    quint64 fetchPaymentOrder(const QString &orderId);
    quint64 fetchOrderStatus(const QString &orderId);
    quint64 cancelPaymentOrder(const QString &orderId);

    Q_INVOKABLE quint64 createSupportTicket(const QString &subject, const QString &message);
    // Read-only: the backend serves only the caller's own key list (hashes,
    // plans, device bindings, expiry) — there is no create/reveal/delete route.
    Q_INVOKABLE quint64 fetchApiKeys();
    // Auto top-up (GET /user/auto-top-up, POST /user/auto-top-up) and refund
    // requests (POST /user/refund).
    Q_INVOKABLE quint64 fetchAutoTopUpConfig();
    Q_INVOKABLE quint64 updateAutoTopUp(bool enabled, double threshold, double amount);
    Q_INVOKABLE quint64 requestRefund(const QString &orderId, const QString &reason);
    quint64 fetchDownloads();

    Q_INVOKABLE quint64 fetchKeyStatus(const QString &key = {});
    Q_INVOKABLE quint64 lookupKey(const QString &key = {});
    quint64 validateKey(const QString &key);
    Q_INVOKABLE quint64 fetchLicenseStatus(const QString &key = {});
    Q_INVOKABLE quint64 lookupLicenseKey(const QString &key = {});
    quint64 activateLicenseKey(const QString &key);

    quint64 startStreamingSession(const QString &model, const QString &characterId,
                                  const QString &tier, const QString &existingSessionId = {});
    quint64 endStreamingSession(const QString &sessionId,
                                const QString &reason = QStringLiteral("client"));
    quint64 fetchBackgroundPresets();
    quint64 selectBackground(const QString &presetId, const QString &prompt = {});
    QList<IceServer> iceServers() const;
    quint64 fetchIceServers();

    quint64 fetchReferralCode();
    quint64 attachReferral(const QString &code);

    quint64 startRecording(const QVariantMap &payload);
    quint64 stopRecording(const QString &reason = QStringLiteral("user"),
                          const QString &path = {});
    quint64 finalizeRecording();
    quint64 fetchRecordingsDirectory();

signals:
    void requestFinished(quint64 operationId, const ApiResult &result);
    void refreshRequired(quint64 tokenEpoch);
    void baseUrlChanged(const QString &baseUrl);
    void productChanged(const QString &productId);
    void iceServersChanged();

private:
    enum class RootShape {
        Object,
        Array
    };

    struct RequestSpec {
        QByteArray method;
        QString operation;
        QString path;
        QList<QPair<QString, QString>> query;
        QString resource;
        QString arrayField;
        QString objectField;
        QJsonObject body;
        RootShape rootShape = RootShape::Object;
        QString productId;
        QString deviceId;
        QString appVersion;
        int timeoutMs = 30000;
        bool hasBody = false;
        bool requiresAuth = true;
        bool attachToken = true;
        bool retryUnauthorized = true;
        QString validationError;
    };

    struct Operation {
        quint64 id = 0;
        quint64 generation = 0;
        quint64 sentTokenEpoch = 0;
        RequestSpec spec;
        QNetworkReply *reply = nullptr;
        QTimer *timer = nullptr;
        bool sentWithToken = false;
        bool awaitingRefresh = false;
        bool retriedUnauthorized = false;
        bool tooLarge = false;
        ApiResult unauthorizedResult;
    };

    quint64 enqueue(RequestSpec spec);
    void dispatch(quint64 operationId);
    void replyReadyRead(quint64 operationId, QNetworkReply *reply);
    void enforceResponseLimits(quint64 operationId, QNetworkReply *reply);
    void replyFinished(quint64 operationId, QNetworkReply *reply);
    void requestTimedOut(quint64 operationId);
    ApiResult resultBase(const Operation *operation) const;
    ApiResult failureResult(const Operation *operation, ApiResult::Failure failure,
                            const QString &code, const QString &message) const;
    ApiResult httpErrorResult(const Operation *operation, QNetworkReply *reply,
                              const QByteArray &raw);
    void finish(quint64 operationId, const ApiResult &result);
    void finishFailure(quint64 operationId, ApiResult::Failure failure,
                       const QString &code, const QString &message);
    void finishStale(quint64 operationId);
    void beginRefresh(quint64 operationId, const ApiResult &unauthorizedResult);
    void resolveRefresh();
    QString localizedError(const QString &code, int httpStatus) const;
    QString endpointPath(const QString &suffix) const;
    QString encodedSegment(const QString &value) const;
    bool validImageUrl(const QString &url) const;
    void cacheIceServers(const QVariantList &servers);
    void shutdown();

    QNetworkAccessManager m_network;
    QTimer m_refreshTimer;
    LicenseResultHandler m_licenseResultHandler;
    QHash<quint64, Operation *> m_operations;
    QHash<QString, quint64> m_generations;
    int m_pendingNonResourceOperations = 0;
    QUrl m_baseUrl;
    QString m_productId = QStringLiteral("secondary");
    QString m_deviceId;
    QString m_appVersion;
    QString m_bearerToken;
    QList<IceServer> m_iceServers;
    quint64 m_nextOperationId = 0;
    quint64 m_tokenEpoch = 0;
    quint64 m_refreshEpoch = 0;
    bool m_refreshPending = false;
    bool m_shuttingDown = false;
};
