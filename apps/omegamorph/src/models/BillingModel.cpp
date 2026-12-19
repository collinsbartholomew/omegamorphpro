#include "BillingModel.h"

#include "services/ApiClient.h"

#include <QMetaType>
#include <QSet>

#include <cmath>

namespace {

std::optional<double> number(const QVariant &value)
{
    const int type = value.metaType().id();
    if (type != QMetaType::Double && type != QMetaType::Float && type != QMetaType::Int
        && type != QMetaType::UInt && type != QMetaType::LongLong && type != QMetaType::ULongLong
        && type != QMetaType::Short && type != QMetaType::UShort) {
        return std::nullopt;
    }
    bool ok = false;
    const double result = value.toDouble(&ok);
    if (!ok || !std::isfinite(result))
        return std::nullopt;
    return result;
}

QString normalizedProvider(const QString &provider)
{
    const QString value = provider.trimmed().toLower();
    if (value == QLatin1String("crypto") || value == QLatin1String("usdt"))
        return QStringLiteral("nowpayments");
    if (value.size() > 32 || value.isEmpty())
        return {};
    for (const QChar character : value) {
        if (!character.isLetterOrNumber() && character != QLatin1Char('-') && character != QLatin1Char('_'))
            return {};
    }
    return value;
}

QString boundedText(const QVariant &value, qsizetype limit)
{
    if (value.metaType().id() != QMetaType::QString)
        return {};
    const QString text = value.toString().trimmed();
    if (text.size() > limit)
        return {};
    for (const QChar character : text) {
        const ushort unicode = character.unicode();
        if ((unicode < 0x20 && character != QLatin1Char('\n') && character != QLatin1Char('\t')) || unicode == 0x7f)
            return {};
    }
    return text;
}

// A currency code is server-driven. An unusable value (empty, non-string or
// carrying punctuation) must not invalidate an otherwise valid package
// catalog: the order request then omits the currency and the billing service
// applies its own configured default.
QString normalizedCurrency(const QVariant &value)
{
    const QString text = boundedText(value, 8);
    if (text.isEmpty())
        return {};
    for (const QChar character : text) {
        if (!character.isLetterOrNumber())
            return {};
    }
    return text.toUpper();
}

}

BillingModel::BillingModel(ApiClient *apiClient, QObject *parent)
    : QObject(parent)
    , m_api(apiClient)
    , m_settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"))
{
    m_lowCreditThreshold = m_settings.value(QStringLiteral("billing/lowCreditThreshold"),
                                             m_lowCreditThreshold).toInt();
    m_criticalCreditThreshold = m_settings.value(QStringLiteral("billing/criticalCreditThreshold"),
                                                  m_criticalCreditThreshold).toInt();
    m_pollTimer.setSingleShot(true);
    connect(&m_pollTimer, &QTimer::timeout, this, [this] {
        m_nextPollDelayMs = 0;
        emitPollingChanged();
        dispatchPoll();
    });
    if (m_api) {
        connect(m_api.data(), &ApiClient::requestFinished, this,
                [this](quint64 operationId, const ApiResult &result) {
            handleApiResult(operationId, result);
        });
        connect(m_api.data(), &QObject::destroyed, this, [this] {
            shutdown();
        });
    }
    restorePendingOrder();
}

BillingModel::~BillingModel()
{
    shutdown();
}

double BillingModel::creditBalance() const { return m_creditBalance; }
double BillingModel::bonusBalance() const { return m_bonusBalance; }
double BillingModel::totalCredits() const { return m_totalCredits; }
QString BillingModel::plan() const { return m_plan; }
bool BillingModel::balanceLoaded() const { return m_balanceLoaded; }
QString BillingModel::balanceError() const { return m_balanceError; }
int BillingModel::lowCreditThreshold() const { return m_lowCreditThreshold; }
int BillingModel::criticalCreditThreshold() const { return m_criticalCreditThreshold; }

bool BillingModel::balanceLoading() const
{
    for (const Request &request : std::as_const(m_requests)) {
        if (request.kind == RequestKind::Balance)
            return true;
    }
    return false;
}

QVariantList BillingModel::packages() const { return m_packages; }
QStringList BillingModel::providers() const { return m_providers; }
QString BillingModel::selectedPackageKey() const
{
    return m_customSelected ? QStringLiteral("custom") : m_selectedPackageKey;
}
QString BillingModel::selectedProvider() const { return m_selectedProvider; }
QString BillingModel::currency() const { return m_currency; }
bool BillingModel::packagesLoaded() const { return m_packagesLoaded; }
QString BillingModel::packagesError() const { return m_packagesError; }
bool BillingModel::customSelected() const { return m_customSelected; }
double BillingModel::customAmountUsd() const { return m_customAmountUsd; }
int BillingModel::customMinUsd() const { return CustomMinimumUsd; }
int BillingModel::customMaxUsd() const { return CustomMaximumUsd; }

bool BillingModel::packagesLoading() const
{
    for (const Request &request : std::as_const(m_requests)) {
        if (request.kind == RequestKind::Packages)
            return true;
    }
    return false;
}

QVariantMap BillingModel::selectedPackage() const
{
    if (m_customSelected) {
        return QVariantMap{
            {QStringLiteral("key"), QStringLiteral("custom")},
            {QStringLiteral("id"), QStringLiteral("custom")},
            {QStringLiteral("name"), tr("CUSTOM AMOUNT")},
            {QStringLiteral("custom"), true},
            {QStringLiteral("supported"), false},
            {QStringLiteral("price_usd"), m_customAmountUsd},
            {QStringLiteral("priceUsd"), m_customAmountUsd}
        };
    }
    return packageForKey(m_selectedPackageKey);
}

bool BillingModel::customAmountValid() const
{
    return std::isfinite(m_customAmountUsd)
        && m_customAmountUsd >= CustomMinimumUsd
        && m_customAmountUsd <= CustomMaximumUsd
        && std::floor(m_customAmountUsd) == m_customAmountUsd;
}

QString BillingModel::customAmountError() const
{
    if (m_customAmountUsd == 0.0)
        return {};
    if (!std::isfinite(m_customAmountUsd) || m_customAmountUsd < CustomMinimumUsd
        || m_customAmountUsd > CustomMaximumUsd) {
        return tr("ENTER A WHOLE-DOLLAR AMOUNT FROM $%1 TO $%2.")
            .arg(CustomMinimumUsd).arg(CustomMaximumUsd);
    }
    if (std::floor(m_customAmountUsd) != m_customAmountUsd)
        return tr("ENTER A WHOLE-DOLLAR AMOUNT.");
    return {};
}

QString BillingModel::customAmountHint() const
{
    return tr("CUSTOM AMOUNTS FROM $%1 TO $%2 ARE SHOWN FOR PARITY, BUT THIS BILLING SERVICE ONLY ACCEPTS LISTED PACKAGES.")
        .arg(CustomMinimumUsd).arg(CustomMaximumUsd);
}

bool BillingModel::customPurchaseSupported() const { return false; }

QString BillingModel::customUnavailableReason() const
{
    return tr("CUSTOM PURCHASES ARE UNAVAILABLE WITH THIS BILLING SERVICE. CHOOSE A LISTED PACKAGE.");
}

bool BillingModel::canCheckout() const
{
    if (!m_api || m_shuttingDown || !m_packagesLoaded || m_customSelected
        || m_selectedPackageKey.isEmpty() || m_selectedProvider.isEmpty()
        || !m_pendingOrderId.isEmpty()) {
        return false;
    }
    for (const Request &request : std::as_const(m_requests)) {
        if (request.kind == RequestKind::Create || request.kind == RequestKind::Verify
            || request.kind == RequestKind::Cancel) {
            return false;
        }
    }
    return !packageForKey(m_selectedPackageKey).isEmpty();
}

QString BillingModel::checkoutUnavailableReason() const
{
    if (m_customSelected)
        return customUnavailableReason();
    if (!m_pendingOrderId.isEmpty())
        return tr("A PAYMENT IS ALREADY IN PROGRESS.");
    if (m_shuttingDown)
        return tr("THE BILLING SERVICE IS SHUTTING DOWN.");
    if (orderBusy())
        return tr("A PAYMENT REQUEST IS ALREADY IN PROGRESS.");
    if (!m_packagesLoaded)
        return tr("CREDIT PACKAGES HAVE NOT LOADED YET.");
    if (m_selectedPackageKey.isEmpty() || packageForKey(m_selectedPackageKey).isEmpty())
        return tr("CHOOSE A CREDIT PACKAGE.");
    if (m_selectedProvider.isEmpty() || !providerAvailable(m_selectedProvider))
        return tr("NO PAYMENT PROVIDER IS AVAILABLE.");
    if (!m_api)
        return tr("THE BILLING SERVICE IS NOT CONFIGURED.");
    return {};
}

quint64 BillingModel::refreshBalance()
{
    if (!m_api || m_shuttingDown) {
        setBalanceError(tr("THE BILLING SERVICE IS NOT CONFIGURED."));
        return 0;
    }
    for (auto iterator = m_requests.cbegin(); iterator != m_requests.cend(); ++iterator) {
        if (iterator->kind == RequestKind::Balance)
            return iterator.key();
    }
    setBalanceError(QString());
    const quint64 operationId = m_api->fetchCreditsBalance();
    if (operationId == 0) {
        setBalanceError(tr("THE BALANCE REQUEST COULD NOT BE STARTED."));
        return 0;
    }
    trackRequest(operationId, RequestKind::Balance);
    return operationId;
}

quint64 BillingModel::refreshPackages()
{
    if (!m_api || m_shuttingDown) {
        setPackagesError(tr("THE BILLING SERVICE IS NOT CONFIGURED."));
        return 0;
    }
    for (auto iterator = m_requests.cbegin(); iterator != m_requests.cend(); ++iterator) {
        if (iterator->kind == RequestKind::Packages)
            return iterator.key();
    }
    setPackagesError(QString());
    const quint64 operationId = m_api->fetchPaymentPackages();
    if (operationId == 0) {
        setPackagesError(tr("THE PACKAGE REQUEST COULD NOT BE STARTED."));
        return 0;
    }
    trackRequest(operationId, RequestKind::Packages);
    return operationId;
}

void BillingModel::selectPackage(const QString &packageKey)
{
    if (packageKey.trimmed().compare(QStringLiteral("custom"), Qt::CaseInsensitive) == 0) {
        selectCustomPack();
        return;
    }
    const QString key = packageKey.trimmed();
    if (packageForKey(key).isEmpty())
        return;
    const bool changed = m_customSelected || m_selectedPackageKey != key;
    m_selectedPackageKey = key;
    m_customSelected = false;
    if (changed) {
        emit selectionChanged();
        emit checkoutStateChanged();
    }
}

void BillingModel::selectCustomPack()
{
    if (m_customSelected)
        return;
    m_customSelected = true;
    emit selectionChanged();
    emit checkoutStateChanged();
}

void BillingModel::selectCustomPackage(double amountUsd)
{
    setCustomAmountUsd(amountUsd);
    selectCustomPack();
}

void BillingModel::setCustomAmountUsd(double amountUsd)
{
    const double next = std::isfinite(amountUsd) ? amountUsd : 0.0;
    if (m_customAmountUsd == next)
        return;
    m_customAmountUsd = next;
    emit customAmountChanged();
    emit selectionChanged();
    emit checkoutStateChanged();
}

void BillingModel::clearCustomAmount()
{
    setCustomAmountUsd(0.0);
}

void BillingModel::setSelectedProvider(const QString &provider)
{
    const QString normalized = normalizedProvider(provider);
    if (normalized.isEmpty() || !m_providers.contains(normalized) || m_selectedProvider == normalized)
        return;
    m_selectedProvider = normalized;
    emit selectedProviderChanged();
    emit checkoutStateChanged();
}

void BillingModel::setProvider(const QString &provider)
{
    setSelectedProvider(provider);
}

QVariantMap BillingModel::packageForKey(const QString &packageKey) const
{
    const QString key = packageKey.trimmed();
    for (const QVariant &value : m_packages) {
        const QVariantMap package = value.toMap();
        if (package.value(QStringLiteral("key")).toString() == key)
            return package;
    }
    return {};
}

bool BillingModel::providerAvailable(const QString &provider) const
{
    const QString normalized = normalizedProvider(provider);
    return !normalized.isEmpty() && m_providers.contains(normalized);
}

bool BillingModel::setCustomAmountText(const QString &text)
{
    QString normalized = text.trimmed();
    normalized.remove(QLatin1Char('$'));
    normalized.remove(QLatin1Char(','));
    normalized.remove(QLatin1Char(' '));
    bool ok = false;
    const double amount = normalized.toDouble(&ok);
    setCustomAmountUsd(ok ? amount : 0.0);
    selectCustomPack();
    return ok && customAmountValid();
}

bool BillingModel::applyBalanceUpdate(const QVariantMap &balance)
{
    QVariantMap values = balance;
    if (values.value(QStringLiteral("balance")).metaType().id() == QMetaType::QVariantMap)
        values = values.value(QStringLiteral("balance")).toMap();

    double credit = m_creditBalance;
    double bonus = m_bonusBalance;
    double total = m_totalCredits;
    bool recognized = false;
    bool hasParts = false;
    if (values.contains(QStringLiteral("credit_balance"))) {
        const auto parsed = number(values.value(QStringLiteral("credit_balance")));
        if (!parsed || *parsed < 0.0)
            return false;
        credit = *parsed;
        recognized = true;
        hasParts = true;
    }
    if (values.contains(QStringLiteral("bonus_balance"))) {
        const auto parsed = number(values.value(QStringLiteral("bonus_balance")));
        if (!parsed || *parsed < 0.0)
            return false;
        bonus = *parsed;
        recognized = true;
        hasParts = true;
    }
    const QString totalKey = values.contains(QStringLiteral("total"))
        ? QStringLiteral("total") : QStringLiteral("credits");
    if (values.contains(totalKey)) {
        const auto parsed = number(values.value(totalKey));
        if (!parsed || *parsed < 0.0)
            return false;
        total = *parsed;
        recognized = true;
    } else if (hasParts) {
        total = credit + bonus;
    }
    if (!recognized || !std::isfinite(total))
        return false;

    int lowThreshold = m_lowCreditThreshold;
    int criticalThreshold = m_criticalCreditThreshold;
    if (values.contains(QStringLiteral("low_credit_threshold"))) {
        const auto parsed = number(values.value(QStringLiteral("low_credit_threshold")));
        if (parsed && *parsed >= 0.0)
            lowThreshold = static_cast<int>(*parsed);
    }
    if (values.contains(QStringLiteral("critical_credit_threshold"))) {
        const auto parsed = number(values.value(QStringLiteral("critical_credit_threshold")));
        if (parsed && *parsed >= 0.0)
            criticalThreshold = static_cast<int>(*parsed);
    }

    const bool valuesChanged = m_creditBalance != credit || m_bonusBalance != bonus || m_totalCredits != total;
    const bool loadedChanged = !m_balanceLoaded;
    m_creditBalance = credit;
    m_bonusBalance = bonus;
    m_totalCredits = total;
    m_balanceLoaded = true;
    ++m_balanceEpoch;
    if (m_lowCreditThreshold != lowThreshold || m_criticalCreditThreshold != criticalThreshold) {
        m_lowCreditThreshold = lowThreshold;
        m_criticalCreditThreshold = criticalThreshold;
        emit creditThresholdsChanged();
    }
    if (values.contains(QStringLiteral("plan"))) {
        const QVariant planValue = values.value(QStringLiteral("plan"));
        const QString nextPlan = planValue.isNull() ? QString() : boundedText(planValue, 128);
        if (m_plan != nextPlan) {
            m_plan = nextPlan;
            emit planChanged();
        }
    }
    if (valuesChanged)
        emit balanceChanged();
    if (loadedChanged)
        emit balanceLoadedChanged();
    return true;
}

bool BillingModel::applyPackages(const QVariantMap &catalog)
{
    if (catalog.contains(QStringLiteral("packages"))
        && catalog.value(QStringLiteral("packages")).metaType().id() != QMetaType::QVariantList) {
        return false;
    }
    // The provider rail is a list of names. A JSON list and a native string
    // list are both accepted so an externally applied catalog is not rejected
    // for its container type.
    const QVariant providerValue = catalog.value(QStringLiteral("providers"));
    if (catalog.contains(QStringLiteral("providers"))
        && providerValue.metaType().id() != QMetaType::QVariantList
        && providerValue.metaType().id() != QMetaType::QStringList) {
        return false;
    }

    const QVariantList input = catalog.value(QStringLiteral("packages")).toList();
    QVariantList parsedPackages;
    QSet<QString> keys;
    for (const QVariant &value : input) {
        if (value.metaType().id() != QMetaType::QVariantMap)
            continue;
        const QVariantMap package = value.toMap();
        const QString key = boundedText(package.value(QStringLiteral("key")), 64);
        if (key.isEmpty() || keys.contains(key))
            continue;
        for (const QChar character : key) {
            if (!character.isLetterOrNumber() && character != QLatin1Char('-') && character != QLatin1Char('_'))
                return false;
        }
        const auto credits = number(package.value(QStringLiteral("credits")));
        const auto priceUsd = number(package.value(QStringLiteral("price_usd")));
        if (!credits || *credits <= 0.0 || !priceUsd || *priceUsd < 0.0)
            continue;
        double priceNgnKobo = 0.0;
        if (package.contains(QStringLiteral("price_ngn_kobo"))) {
            const auto parsed = number(package.value(QStringLiteral("price_ngn_kobo")));
            if (!parsed || *parsed < 0.0)
                continue;
            priceNgnKobo = *parsed;
        }
        QString name = boundedText(package.value(QStringLiteral("name")), 160);
        if (name.isEmpty())
            name = key;
        keys.insert(key);
        parsedPackages.append(QVariantMap{
            {QStringLiteral("key"), key},
            {QStringLiteral("id"), key},
            {QStringLiteral("name"), name},
            {QStringLiteral("credits"), *credits},
            {QStringLiteral("price_usd"), *priceUsd},
            {QStringLiteral("priceUsd"), *priceUsd},
            {QStringLiteral("price_ngn_kobo"), priceNgnKobo},
            {QStringLiteral("priceNgnKobo"), priceNgnKobo},
            {QStringLiteral("popular"), package.value(QStringLiteral("popular")).toBool()}
        });
    }
    if (!input.isEmpty() && parsedPackages.isEmpty())
        return false;

    QStringList parsedProviders;
    const QVariantList providerInput = catalog.value(QStringLiteral("providers")).toList();
    for (const QVariant &value : providerInput) {
        const QString provider = normalizedProvider(value.toString());
        if (!provider.isEmpty() && !parsedProviders.contains(provider))
            parsedProviders.append(provider);
    }

    QString nextCurrency = m_currency;
    if (catalog.contains(QStringLiteral("currency")))
        nextCurrency = normalizedCurrency(catalog.value(QStringLiteral("currency")));

    const bool loadedChanged = !m_packagesLoaded;
    m_packages = parsedPackages;
    m_providers = parsedProviders;
    m_currency = nextCurrency;
    m_packagesLoaded = true;
    ++m_packagesEpoch;

    if (!m_selectedPackageKey.isEmpty() && packageForKey(m_selectedPackageKey).isEmpty())
        m_selectedPackageKey.clear();
    if (m_selectedPackageKey.isEmpty()) {
        for (const QVariant &value : m_packages) {
            const QVariantMap package = value.toMap();
            if (package.value(QStringLiteral("popular")).toBool()) {
                m_selectedPackageKey = package.value(QStringLiteral("key")).toString();
                break;
            }
        }
        if (m_selectedPackageKey.isEmpty() && !m_packages.isEmpty())
            m_selectedPackageKey = m_packages.first().toMap().value(QStringLiteral("key")).toString();
    }
    if (!m_providers.contains(m_selectedProvider))
        m_selectedProvider = m_providers.isEmpty() ? QString() : m_providers.first();

    emit packagesChanged();
    emit providersChanged();
    emit selectionChanged();
    emit selectedProviderChanged();
    emit checkoutStateChanged();
    if (loadedChanged)
        emit packagesLoadedChanged();
    return true;
}

void BillingModel::setBalanceError(const QString &error)
{
    if (m_balanceError == error)
        return;
    m_balanceError = error;
    emit balanceErrorChanged();
}

void BillingModel::setPackagesError(const QString &error)
{
    if (m_packagesError == error)
        return;
    m_packagesError = error;
    emit packagesErrorChanged();
}
