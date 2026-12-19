#include "LicenseController.h"

#include "models/BillingModel.h"
#include "services/ApiClient.h"

#include <QClipboard>
#include <QCoreApplication>
#include <QDateTime>
#include <QGuiApplication>
#include <QMetaType>
#include <QUrl>

#include <cmath>
#include <optional>

namespace {

QString normalizedKey(const QString &key)
{
    return key.trimmed().toUpper();
}

void wipeSecret(QString &secret)
{
    if (secret.isEmpty())
        return;
    secret.fill(QChar(0));
    secret.clear();
}

bool textValue(const QVariantMap &data, const QString &field, qsizetype maximum,
               QString &value, bool allowEmpty = true)
{
    if (!data.contains(field)) {
        value.clear();
        return true;
    }
    const QVariant variant = data.value(field);
    if (variant.isNull()) {
        value.clear();
        return allowEmpty;
    }
    if (variant.metaType().id() != QMetaType::QString)
        return false;
    value = variant.toString().trimmed();
    if (value.size() > maximum || (!allowEmpty && value.isEmpty()))
        return false;
    for (const QChar character : value) {
        const ushort code = character.unicode();
        if (code < 0x20 || code == 0x7f)
            return false;
    }
    return true;
}

bool boolValue(const QVariantMap &data, const QString &field, bool fallback, bool &value)
{
    if (!data.contains(field)) {
        value = fallback;
        return true;
    }
    const QVariant variant = data.value(field);
    if (variant.metaType().id() != QMetaType::Bool)
        return false;
    value = variant.toBool();
    return true;
}

bool dateValue(const QString &text, QDateTime &parsed)
{
    if (text.isEmpty())
        return true;
    parsed = QDateTime::fromString(text, Qt::ISODateWithMs);
    if (!parsed.isValid())
        parsed = QDateTime::fromString(text, Qt::ISODate);
    return parsed.isValid();
}

std::optional<double> numberValue(const QVariant &value)
{
    const int type = value.metaType().id();
    if (type != QMetaType::Double && type != QMetaType::Float && type != QMetaType::Int
        && type != QMetaType::UInt && type != QMetaType::LongLong
        && type != QMetaType::ULongLong && type != QMetaType::Short
        && type != QMetaType::UShort) {
        return std::nullopt;
    }
    bool ok = false;
    const double number = value.toDouble(&ok);
    if (!ok || !std::isfinite(number) || number < 0.0)
        return std::nullopt;
    return number;
}

QString secretField(const QVariantMap &data, const QString &field, bool &valid)
{
    if (!data.contains(field) || data.value(field).isNull())
        return {};
    if (data.value(field).metaType().id() != QMetaType::QString) {
        valid = false;
        return {};
    }
    const QString secret = normalizedKey(data.value(field).toString());
    if (!secret.isEmpty() && !LicenseController::isValidKey(secret))
        valid = false;
    return secret;
}

} // namespace

LicenseController::LicenseController(ApiClient *apiClient, BillingModel *billingModel,
                                     QObject *parent)
    : QObject(parent)
    , m_api(apiClient)
    , m_billing(billingModel)
{
    if (m_api) {
        m_api->setLicenseResultHandler([this](quint64 operationId, const ApiResult &result) {
            handleApiResult(operationId, result);
        });
        connect(m_api.data(), &ApiClient::baseUrlChanged, this,
                [this](const QString &) { resetLicense(); });
        connect(m_api.data(), &ApiClient::productChanged, this,
                [this](const QString &) { resetLicense(); });
        connect(m_api.data(), &QObject::destroyed, this, [this] {
            m_api = nullptr;
            resetLicense();
        });
    }
    if (m_billing) {
        connect(m_billing.data(), &BillingModel::balanceChanged, this,
                [this] { handleBillingBalanceChanged(); });
        connect(m_billing.data(), &BillingModel::balanceLoadedChanged, this,
                [this] { handleBillingBalanceChanged(); });
        connect(m_billing.data(), &BillingModel::balanceLoadingChanged, this,
                [this] { emit creditsLoadingChanged(); });
        connect(m_billing.data(), &BillingModel::balanceErrorChanged, this,
                [this] { emit creditsErrorChanged(); });
        connect(m_billing.data(), &QObject::destroyed, this, [this] {
            m_billing = nullptr;
            emit creditsChanged();
            emit creditsLoadingChanged();
            emit creditsErrorChanged();
        });
    }
}

LicenseController::~LicenseController()
{
    shutdown();
}

QString LicenseController::displayedSecret() const
{
    return m_maskedSecret.isEmpty() ? tr("PROTECTED · PLAINTEXT NOT RETURNED") : m_maskedSecret;
}

bool LicenseController::licenseFound() const
{
    return m_license.value(QStringLiteral("found")).toBool();
}

bool LicenseController::licenseValid() const
{
    return licenseFound() && m_license.value(QStringLiteral("valid")).toBool()
           && !m_license.value(QStringLiteral("expired")).toBool()
           && m_license.value(QStringLiteral("reason")).toString()
                  != QLatin1String("device_mismatch");
}

bool LicenseController::creditsLoading() const
{
    return m_billing && m_billing->balanceLoading();
}

bool LicenseController::creditsAvailable() const
{
    const bool snapshotAvailable = m_creditSnapshot.contains(QStringLiteral("total"));
    if (m_preferCreditSnapshot)
        return snapshotAvailable;
    return (m_billing && m_billing->balanceLoaded()) || snapshotAvailable;
}

QString LicenseController::creditsError() const
{
    return m_billing ? m_billing->balanceError() : QString();
}

double LicenseController::creditBalance() const
{
    if (!m_preferCreditSnapshot && m_billing && m_billing->balanceLoaded())
        return m_billing->creditBalance();
    return m_creditSnapshot.value(QStringLiteral("purchased"), 0.0).toDouble();
}

double LicenseController::bonusBalance() const
{
    if (!m_preferCreditSnapshot && m_billing && m_billing->balanceLoaded())
        return m_billing->bonusBalance();
    return m_creditSnapshot.value(QStringLiteral("bonus"), 0.0).toDouble();
}

double LicenseController::totalCredits() const
{
    if (!m_preferCreditSnapshot && m_billing && m_billing->balanceLoaded())
        return m_billing->totalCredits();
    return m_creditSnapshot.value(QStringLiteral("total"), 0.0).toDouble();
}

QString LicenseController::genericKeyAdminUnavailableReason() const
{
    return tr("THE SERVICE SUPPORTS PRODUCT-LICENSE ACTIVATION, LOOKUP, AND STATUS ONLY. "
              "GENERIC API-KEY CREATION, EDITING, DELETION, REVOCATION, QUOTAS, USAGE ATTRIBUTION, "
              "AND MANAGEMENT KEYS ARE UNAVAILABLE.");
}

QString LicenseController::maskSecret(const QString &secret)
{
    if (secret.isEmpty())
        return {};
    if (secret.size() <= 7)
        return QStringLiteral("••••••••");
    return secret.left(3) + QStringLiteral("••••••••••••") + secret.right(4);
}

bool LicenseController::isValidKey(const QString &key)
{
    const QString normalized = normalizedKey(key);
    if (normalized.isEmpty() || normalized.size() > 256)
        return false;
    for (const QChar character : normalized) {
        const ushort code = character.unicode();
        if (code < 33 || code > 126)
            return false;
    }
    return true;
}

QString LicenseController::validationError(const QString &key) const
{
    const QString normalized = normalizedKey(key);
    if (normalized.isEmpty())
        return tr("ENTER A PRODUCT LICENSE KEY.");
    if (normalized.size() > 256)
        return tr("A LICENSE KEY CANNOT EXCEED 256 CHARACTERS.");
    if (!isValidKey(normalized))
        return tr("USE ONE CONTINUOUS VALUE CONTAINING ONLY PRINTABLE ASCII LETTERS, NUMBERS, AND KEY SEPARATORS.");
    return {};
}

quint64 LicenseController::refreshStatus(const QString &key)
{
    return startStatusRequest(key, StatusRequestKind::Status);
}

quint64 LicenseController::lookup(const QString &key)
{
    return startStatusRequest(key, StatusRequestKind::Lookup);
}

quint64 LicenseController::lookupKey(const QString &key)
{
    return lookup(key);
}

quint64 LicenseController::lookupLicenseKey(const QString &key)
{
    return lookup(key);
}

quint64 LicenseController::startStatusRequest(const QString &key, StatusRequestKind kind)
{
    if (m_statusOperation != 0) {
        // Only the same request kind may coalesce. A lookup and a status read
        // are different service contracts, so the in-flight request is
        // superseded instead of silently answering the wrong question.
        if (m_statusRequestKind == kind)
            return m_statusOperation;
        cancelStatusOperation();
    }
    if (m_shuttingDown || !m_api) {
        setStatusError(tr("THE NATIVE LICENSE-STATUS API IS NOT CONNECTED. NO REQUEST WAS SENT."));
        emit operationFailed(m_statusError);
        return 0;
    }
    const QString normalized = normalizedKey(key);
    if (!normalized.isEmpty() && !isValidKey(normalized)) {
        setStatusError(validationError(normalized));
        emit operationFailed(m_statusError);
        return 0;
    }

    setStatusError(QString());
    m_statusRequestKind = kind;
    m_statusSecret = normalized;
    const quint64 operationId = kind == StatusRequestKind::Status
                                    ? m_api->fetchKeyStatus(normalized)
                                    : m_api->lookupKey(normalized);
    if (operationId == 0) {
        wipeSecret(m_statusSecret);
        setStatusError(tr("THE LICENSE-STATUS REQUEST COULD NOT BE STARTED."));
        emit operationFailed(m_statusError);
        return 0;
    }
    m_statusEpoch = m_epoch;
    m_statusOperation = operationId;
    emit statusOperationChanged();
    return operationId;
}

quint64 LicenseController::activate(const QString &key)
{
    if (m_activationOperation != 0)
        return m_activationOperation;
    // The connection state is reported before the key format: after a
    // shutdown the caller must not be told to fix a key that was never sent.
    if (m_shuttingDown || !m_api) {
        setActivationError(tr("THE NATIVE LICENSE-ACTIVATION API IS NOT CONNECTED. NO REQUEST WAS SENT."));
        emit operationFailed(m_activationError);
        return 0;
    }
    const QString error = validationError(key);
    if (!error.isEmpty()) {
        setActivationError(error);
        emit operationFailed(m_activationError);
        return 0;
    }

    const bool stateChanged = m_activationCompleted || m_revealConsumed || !m_oneTimeSecret.isEmpty();
    wipeSecret(m_oneTimeSecret);
    m_activationCompleted = false;
    m_revealConsumed = false;
    if (stateChanged)
        emit activationStateChanged();
    setActivationError(QString());

    m_activationSecret = normalizedKey(key);
    setPendingActivationMask(maskSecret(m_activationSecret));
    const quint64 operationId = m_api->activateLicenseKey(m_activationSecret);
    if (operationId == 0) {
        wipeSecret(m_activationSecret);
        setPendingActivationMask(QString());
        setActivationError(tr("THE ACTIVATION REQUEST COULD NOT BE STARTED."));
        emit operationFailed(m_activationError);
        return 0;
    }
    m_activationEpoch = m_epoch;
    setActivationOperation(operationId);
    return operationId;
}

quint64 LicenseController::activateLicenseKey(const QString &key)
{
    return activate(key);
}

quint64 LicenseController::refreshCredits()
{
    if (m_shuttingDown || !m_billing)
        return 0;
    // BillingModel owns response validation and coalesces balance requests.
    return m_billing->refreshBalance();
}

quint64 LicenseController::refreshApiKeys()
{
    if (m_apiKeysOperation != 0)
        return m_apiKeysOperation;
    if (m_shuttingDown || !m_api)
        return 0;
    setApiKeysError(QString());
    const quint64 operationId = m_api->fetchApiKeys();
    if (operationId == 0)
        return 0;
    m_apiKeysEpoch = m_epoch;
    m_apiKeysOperation = operationId;
    emit apiKeysOperationChanged();
    return operationId;
}

void LicenseController::handleApiKeysResult(const ApiResult &result)
{
    if (m_apiKeysOperation == 0 || m_apiKeysEpoch != m_epoch)
        return;
    clearApiKeysOperation();
    if (result.stale || result.cancelled)
        return;
    if (!result.ok) {
        setApiKeysError(resultMessage(result, tr("UNABLE TO LOAD THE API KEY LIST."),
                                      secretsIn(result.data)));
        return;
    }
    // The backend serves ids, plans, device bindings and expiry only; never
    // plaintext secrets.
    setApiKeys(result.items);
}

void LicenseController::setApiKeys(const QVariantList &keys)
{
    if (m_apiKeys == keys)
        return;
    m_apiKeys = keys;
    emit apiKeysChanged();
}

void LicenseController::setApiKeysError(const QString &error)
{
    if (m_apiKeysError == error)
        return;
    m_apiKeysError = error;
    emit apiKeysErrorChanged();
}

void LicenseController::clearApiKeysOperation()
{
    if (m_apiKeysOperation == 0)
        return;
    m_apiKeysOperation = 0;
    m_apiKeysEpoch = 0;
    emit apiKeysOperationChanged();
}

bool LicenseController::refresh()
{
    const quint64 status = refreshStatus();
    const quint64 credits = refreshCredits();
    const quint64 keys = refreshApiKeys();
    return status != 0 || credits != 0 || keys != 0;
}

QString LicenseController::takeActivationSecret()
{
    if (m_oneTimeSecret.isEmpty())
        return {};
    QString secret = m_oneTimeSecret;
    wipeSecret(m_oneTimeSecret);
    m_revealConsumed = true;
    emit activationStateChanged();
    return secret;
}

bool LicenseController::copyActivationSecretToClipboard()
{
    if (m_oneTimeSecret.isEmpty()) {
        setActivationError(tr("THE ACTIVATION KEY IS NO LONGER AVAILABLE FOR COPYING."));
        emit operationFailed(m_activationError);
        return false;
    }
    auto *application = qobject_cast<QGuiApplication *>(QCoreApplication::instance());
    QClipboard *clipboard = application ? application->clipboard() : nullptr;
    if (!clipboard) {
        setActivationError(tr("THE SYSTEM CLIPBOARD IS UNAVAILABLE; THE ACTIVATION KEY WAS NOT CONSUMED."));
        emit operationFailed(m_activationError);
        return false;
    }

    QString secret = takeActivationSecret();
    clipboard->setText(secret, QClipboard::Clipboard);
    wipeSecret(secret);
    setActivationError(QString());
    return true;
}

void LicenseController::clearActivationSecret()
{
    clearOneTimeSecret(true);
}

void LicenseController::resetLicense()
{
    nextEpoch();
    const quint64 statusOperation = m_statusOperation;
    const quint64 activationOperation = m_activationOperation;
    const quint64 apiKeysOperation = m_apiKeysOperation;
    m_statusOperation = 0;
    m_activationOperation = 0;
    m_apiKeysOperation = 0;
    m_apiKeysEpoch = 0;
    m_apiKeysError.clear();
    m_apiKeys.clear();
    m_statusEpoch = 0;
    m_activationEpoch = 0;
    wipeSecret(m_statusSecret);
    wipeSecret(m_activationSecret);
    wipeSecret(m_oneTimeSecret);
    m_pendingActivationMask.clear();
    m_license.clear();
    m_creditSnapshot.clear();
    m_maskedSecret.clear();
    m_statusError.clear();
    m_activationError.clear();
    m_statusLoaded = false;
    m_activationCompleted = false;
    m_revealConsumed = false;
    m_preferCreditSnapshot = false;

    if (statusOperation != 0)
        emit statusOperationChanged();
    if (activationOperation != 0)
        emit activationOperationChanged();
    if (apiKeysOperation != 0)
        emit apiKeysOperationChanged();
    emit apiKeysChanged();
    emit apiKeysErrorChanged();
    emit pendingActivationMaskChanged();
    emit licenseChanged();
    emit creditsChanged();
    emit maskedSecretChanged();
    emit statusLoadedChanged();
    emit statusErrorChanged();
    emit activationErrorChanged();
    emit activationStateChanged();

    // Clear/fence local state before cancelling: ApiClient emits cancellation
    // synchronously, and those results must not repopulate the reset state.
    if (m_api) {
        if (statusOperation != 0)
            m_api->cancelOperation(statusOperation);
        if (activationOperation != 0)
            m_api->cancelOperation(activationOperation);
        if (apiKeysOperation != 0)
            m_api->cancelOperation(apiKeysOperation);
    }
}

void LicenseController::reset()
{
    resetLicense();
}

void LicenseController::shutdown()
{
    if (m_shuttingDown)
        return;
    if (m_api)
        m_api->setLicenseResultHandler({});
    resetLicense();
    m_shuttingDown = true;
}

void LicenseController::handleApiResult(quint64 operationId, const ApiResult &result)
{
    if (operationId == m_statusOperation && m_statusOperation != 0) {
        if (m_statusEpoch == m_epoch)
            handleStatusResult(result);
        return;
    }
    if (operationId == m_activationOperation && m_activationOperation != 0
        && m_activationEpoch == m_epoch) {
        handleActivationResult(result);
        return;
    }
    if (operationId == m_apiKeysOperation)
        handleApiKeysResult(result);
}

void LicenseController::handleStatusResult(const ApiResult &result)
{
    const QStringList requestSecrets{m_statusSecret};
    const StatusRequestKind requestKind = m_statusRequestKind;
    if (result.stale || result.cancelled) {
        clearStatusOperation();
        if (!m_statusLoaded) {
            setStatusError(tr("THE LICENSE-STATUS REQUEST WAS INTERRUPTED. REVALIDATE TO TRY AGAIN."));
            emit operationFailed(m_statusError);
        }
        return;
    }
    if (!result.ok) {
        const QString message = resultMessage(result,
            requestKind == StatusRequestKind::Lookup
                ? tr("UNABLE TO LOOK UP THE PRODUCT LICENSE.")
                : tr("UNABLE TO LOAD THE PRODUCT LICENSE STATUS."),
            requestSecrets + secretsIn(result.data));
        clearStatusOperation();
        setStatusError(message);
        emit operationFailed(message);
        return;
    }

    QVariantMap parsed;
    QString plaintext;
    if (!parseLicense(result.data, false, parsed, plaintext)) {
        wipeSecret(m_statusSecret);
        clearStatusOperation();
        setStatusError(tr("THE LICENSE SERVICE RETURNED AN INVALID STATUS RESPONSE."));
        emit operationFailed(m_statusError);
        return;
    }

    clearStatusOperation();
    setLicense(parsed);
    if (!licenseFound()) {
        // A status read never consumes the one-time activation secret. The
        // service may legitimately answer "not found" while the freshly
        // activated license is still being reconciled, and the user can only
        // copy that plaintext once. Only an explicit copy/clear, a new
        // activation, or a reset discards it.
        setMaskedSecret(QString());
    } else if (!plaintext.isEmpty()) {
        setMaskedSecret(maskSecret(plaintext));
    }
    wipeSecret(plaintext);
    setStatusLoaded(true);
    setStatusError(QString());
    emit statusRefreshed();
}

void LicenseController::handleActivationResult(const ApiResult &result)
{
    const QStringList requestSecrets{m_activationSecret};
    if (result.stale || result.cancelled) {
        clearActivationOperation();
        setPendingActivationMask(QString());
        setActivationError(tr("NO ACTIVATION RESULT WAS RECEIVED. REVALIDATE THE CURRENT LICENSE BEFORE TRYING AGAIN."));
        emit operationFailed(m_activationError);
        return;
    }
    if (!result.ok) {
        const QString message = resultMessage(result, tr("THE LICENSE COULD NOT BE ACTIVATED."),
                                              requestSecrets + secretsIn(result.data));
        clearActivationOperation();
        setPendingActivationMask(QString());
        setActivationError(message);
        emit operationFailed(message);
        return;
    }

    const QVariant validValue = result.data.value(QStringLiteral("valid"));
    if (validValue.metaType().id() != QMetaType::Bool || !validValue.toBool()) {
        const QString message = resultMessage(result, tr("THE LICENSE COULD NOT BE ACTIVATED."),
                                              requestSecrets + secretsIn(result.data));
        clearActivationOperation();
        setPendingActivationMask(QString());
        setActivationError(message);
        emit operationFailed(message);
        return;
    }

    QVariantMap parsed;
    QString plaintext;
    if (!parseLicense(result.data, true, parsed, plaintext)
        || !parsed.value(QStringLiteral("valid")).toBool()
        || parsed.value(QStringLiteral("expired")).toBool()
        || parsed.value(QStringLiteral("reason")).toString() == QLatin1String("device_mismatch")) {
        clearActivationOperation();
        setPendingActivationMask(QString());
        setActivationError(tr("THE LICENSE SERVICE RETURNED AN INVALID ACTIVATION RESPONSE."));
        emit operationFailed(m_activationError);
        return;
    }

    const QString activationMask = m_pendingActivationMask;
    clearActivationOperation();
    setPendingActivationMask(QString());
    setLicense(parsed);
    setMaskedSecret(!plaintext.isEmpty() ? maskSecret(plaintext) : activationMask);
    m_oneTimeSecret = plaintext; // transient, only if the service returned it
    m_activationCompleted = true;
    m_revealConsumed = plaintext.isEmpty();
    emit activationStateChanged();
    setStatusLoaded(true);
    setStatusError(QString());
    setActivationError(QString());

    const QVariant credits = result.data.value(QStringLiteral("credits"));
    if (credits.metaType().id() != QMetaType::QVariantMap || !applyCredits(credits.toMap()))
        clearCreditSnapshot();

    const quint64 completionEpoch = m_epoch;
    wipeSecret(plaintext);
    emit activationSucceeded();

    // A status/lookup that began before activation must not overwrite the
    // activation result. Cancel it before starting the authoritative refresh.
    if (completionEpoch != m_epoch || m_shuttingDown)
        return;
    cancelStatusOperation();
    refreshStatus();
    refreshCredits();
}

bool LicenseController::parseLicense(const QVariantMap &data, bool activation,
                                     QVariantMap &parsed, QString &plaintext) const
{
    if (data.isEmpty())
        return false;
    if (!activation && !data.contains(QStringLiteral("found"))
        && !data.contains(QStringLiteral("valid"))) {
        return false;
    }

    bool found = activation;
    bool active = found;
    bool expired = false;
    bool valid = found;
    if (!boolValue(data, QStringLiteral("found"), activation, found)
        || !boolValue(data, QStringLiteral("active"), found, active)
        || !boolValue(data, QStringLiteral("expired"), false, expired)) {
        return false;
    }
    if (data.contains(QStringLiteral("valid"))) {
        if (!boolValue(data, QStringLiteral("valid"), false, valid))
            return false;
    } else {
        valid = found && active && !expired;
    }

    QString reason;
    QString plan;
    QString product;
    QString activatedAt;
    QString expiresAt;
    QString deviceId;
    if (!textValue(data, QStringLiteral("reason"), 64, reason)
        || !textValue(data, QStringLiteral("plan"), 128, plan)
        || !textValue(data, QStringLiteral("product"), 64, product)
        || !textValue(data, QStringLiteral("activated_at"), 128, activatedAt)
        || !textValue(data, QStringLiteral("expires_at"), 128, expiresAt)
        || !textValue(data, QStringLiteral("device_id"), 128, deviceId)) {
        return false;
    }
    reason = reason.toLower();
    QDateTime activatedDate;
    QDateTime expiryDate;
    if (!dateValue(activatedAt, activatedDate) || !dateValue(expiresAt, expiryDate))
        return false;
    if (expiryDate.isValid() && expiryDate < QDateTime::currentDateTimeUtc())
        expired = true;
    // The service answers with the deployment's canonical product id, which
    // may be a renamed secondary slot. The identity check therefore compares
    // the requested product against the canonical answer instead of demanding
    // a literal match, while a fallback to the primary product stays invalid.
    if (!product.isEmpty() && m_api
        && !ApiClient::productIdentityMatches(m_api->productId(), product)) {
        return false;
    }

    bool secretsValid = true;
    const QString accessKey = secretField(data, QStringLiteral("access_key"), secretsValid);
    const QString key = secretField(data, QStringLiteral("key"), secretsValid);
    if (!secretsValid || (!accessKey.isEmpty() && !key.isEmpty() && accessKey != key))
        return false;
    plaintext = accessKey.isEmpty() ? key : accessKey;
    const QString submitted = activation ? m_activationSecret : m_statusSecret;
    // A lookup answers with the license's canonical secret, which the service
    // may recover independently of the submitted term. Status and activation
    // responses must echo the submitted key exactly.
    const bool mustMatchSubmitted = activation
                                    || m_statusRequestKind != StatusRequestKind::Lookup;
    if (!plaintext.isEmpty() && !submitted.isEmpty() && mustMatchSubmitted
        && plaintext != submitted) {
        wipeSecret(plaintext);
        return false;
    }

    const QString localDevice = m_api ? m_api->deviceId().trimmed() : QString();
    const bool mismatchedDevice = reason == QLatin1String("device_mismatch")
                                  || (!deviceId.isEmpty() && !localDevice.isEmpty()
                                      && deviceId != localDevice);
    if (mismatchedDevice)
        reason = QStringLiteral("device_mismatch");
    if (!found) {
        active = false;
        valid = false;
        expired = false;
        wipeSecret(plaintext);
    }
    if (!active || expired || mismatchedDevice)
        valid = false;
    if (!found)
        reason.clear();

    parsed = QVariantMap{
        {QStringLiteral("found"), found},
        {QStringLiteral("valid"), valid},
        {QStringLiteral("active"), active},
        {QStringLiteral("expired"), expired},
        {QStringLiteral("reason"), reason},
        {QStringLiteral("plan"), plan},
        {QStringLiteral("activatedAt"), activatedAt},
        {QStringLiteral("expiryProvided"), data.contains(QStringLiteral("expires_at"))},
        {QStringLiteral("expiresAt"), expiresAt},
        {QStringLiteral("deviceBound"), !deviceId.isEmpty() || mismatchedDevice},
        {QStringLiteral("product"), product},
    };
    return true;
}

bool LicenseController::applyCredits(const QVariantMap &credits)
{
    const auto total = numberValue(credits.value(QStringLiteral("total")));
    if (!total)
        return false;
    double purchased = *total;
    double bonus = 0.0;
    if (credits.contains(QStringLiteral("credit_balance"))) {
        const auto value = numberValue(credits.value(QStringLiteral("credit_balance")));
        if (!value)
            return false;
        purchased = *value;
    }
    if (credits.contains(QStringLiteral("bonus_balance"))) {
        const auto value = numberValue(credits.value(QStringLiteral("bonus_balance")));
        if (!value)
            return false;
        bonus = *value;
    }

    m_creditSnapshot = QVariantMap{
        {QStringLiteral("total"), *total},
        {QStringLiteral("purchased"), purchased},
        {QStringLiteral("bonus"), bonus},
    };
    m_preferCreditSnapshot = true;
    emit creditsChanged();
    return true;
}

void LicenseController::clearCreditSnapshot()
{
    if (m_creditSnapshot.isEmpty() && !m_preferCreditSnapshot)
        return;
    m_creditSnapshot.clear();
    m_preferCreditSnapshot = false;
    emit creditsChanged();
}

void LicenseController::handleBillingBalanceChanged()
{
    if (m_billing && m_billing->balanceLoaded())
        m_preferCreditSnapshot = false;
    emit creditsChanged();
}

void LicenseController::cancelStatusOperation()
{
    if (m_statusOperation == 0)
        return;
    const quint64 operationId = m_statusOperation;
    clearStatusOperation();
    if (m_api)
        m_api->cancelOperation(operationId);
}

void LicenseController::clearStatusOperation()
{
    wipeSecret(m_statusSecret);
    if (m_statusOperation == 0)
        return;
    m_statusOperation = 0;
    m_statusEpoch = 0;
    emit statusOperationChanged();
}

void LicenseController::clearActivationOperation()
{
    wipeSecret(m_activationSecret);
    setActivationOperation(0);
    m_activationEpoch = 0;
}

void LicenseController::clearOneTimeSecret(bool consumed)
{
    if (m_oneTimeSecret.isEmpty() && m_revealConsumed == consumed)
        return;
    wipeSecret(m_oneTimeSecret);
    m_revealConsumed = consumed;
    emit activationStateChanged();
}

void LicenseController::setLicense(const QVariantMap &license)
{
    if (m_license == license)
        return;
    m_license = license;
    emit licenseChanged();
}

void LicenseController::setMaskedSecret(const QString &masked)
{
    if (m_maskedSecret == masked)
        return;
    m_maskedSecret = masked;
    emit maskedSecretChanged();
}

void LicenseController::setPendingActivationMask(const QString &masked)
{
    if (m_pendingActivationMask == masked)
        return;
    m_pendingActivationMask = masked;
    emit pendingActivationMaskChanged();
}

void LicenseController::setStatusLoaded(bool loaded)
{
    if (m_statusLoaded == loaded)
        return;
    m_statusLoaded = loaded;
    emit statusLoadedChanged();
}

void LicenseController::setStatusError(const QString &error)
{
    if (m_statusError == error)
        return;
    m_statusError = error;
    emit statusErrorChanged();
}

void LicenseController::setActivationError(const QString &error)
{
    if (m_activationError == error)
        return;
    m_activationError = error;
    emit activationErrorChanged();
}

void LicenseController::setActivationOperation(quint64 operationId)
{
    if (m_activationOperation == operationId)
        return;
    m_activationOperation = operationId;
    emit activationOperationChanged();
}

QString LicenseController::resultMessage(const ApiResult &result, const QString &fallback,
                                         const QStringList &secrets) const
{
    QString message = result.message.trimmed();
    if (message.isEmpty())
        message = result.serverMessage.trimmed();
    if (message.isEmpty())
        message = fallback;
    message = sanitizedMessage(message, secrets);
    if (result.retryAfterSeconds > 0) {
        message = tr("%1 TRY AGAIN IN %2 SECONDS.")
                      .arg(message)
                      .arg(qBound(0, result.retryAfterSeconds, 86400));
    }
    return message;
}

QString LicenseController::sanitizedMessage(QString message, const QStringList &secrets) const
{
    constexpr qsizetype maximumMessageLength = 1024;
    for (QChar &character : message) {
        const ushort code = character.unicode();
        if ((code < 0x20 && character != QLatin1Char('\n') && character != QLatin1Char('\t'))
            || code == 0x7f) {
            character = QLatin1Char(' ');
        }
    }
    for (const QString &secret : secrets) {
        if (secret.isEmpty())
            continue;
        const QString replacement = QStringLiteral("[PROTECTED KEY]");
        message.replace(secret, replacement, Qt::CaseInsensitive);
        const QString encoded = QString::fromLatin1(QUrl::toPercentEncoding(secret));
        if (encoded != secret)
            message.replace(encoded, replacement, Qt::CaseInsensitive);
    }
    message = message.trimmed();
    if (message.size() > maximumMessageLength)
        message = message.left(maximumMessageLength);
    return message;
}

QStringList LicenseController::secretsIn(const QVariantMap &data) const
{
    QStringList secrets;
    for (const QString &field : {QStringLiteral("access_key"), QStringLiteral("key")}) {
        const QVariant value = data.value(field);
        if (value.metaType().id() != QMetaType::QString)
            continue;
        const QString secret = normalizedKey(value.toString());
        if (!secret.isEmpty() && !secrets.contains(secret))
            secrets.append(secret);
    }
    return secrets;
}

quint64 LicenseController::nextEpoch()
{
    ++m_epoch;
    if (m_epoch == 0)
        ++m_epoch;
    return m_epoch;
}
