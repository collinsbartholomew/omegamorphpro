#include "UsageModel.h"

#include <QJsonDocument>
#include <QJsonParseError>
#include <QJsonValue>
#include <QMap>
#include <QRegularExpression>
#include <QSet>
#include <QTimeZone>
#include <QVariant>

#include <algorithm>
#include <cmath>
#include <utility>

namespace {

const auto kAll = QStringLiteral("all");
const auto kUnattributed = QStringLiteral("unattributed");

QString normalizedFilter(const QString &value)
{
    const QString filter = value.trimmed();
    return filter.isEmpty() || filter.compare(kAll, Qt::CaseInsensitive) == 0 ? kAll : filter;
}

std::optional<double> finiteNumber(const QJsonValue &value)
{
    if (!value.isDouble())
        return std::nullopt;
    const double number = value.toDouble();
    return std::isfinite(number) ? std::optional<double>(number) : std::nullopt;
}

bool validIdentifier(const QString &value)
{
    static const QRegularExpression pattern(QStringLiteral("^[A-Za-z0-9](?:[A-Za-z0-9._:@/-]{0,126}[A-Za-z0-9])?$"));
    return value.size() <= 128 && pattern.match(value).hasMatch();
}

QString identifierValue(const QJsonValue &value)
{
    if (!value.isString())
        return {};
    const QString identifier = value.toString().trimmed();
    return validIdentifier(identifier) ? identifier : QString();
}

bool reservedChartKey(const QString &value)
{
    static const QSet<QString> reserved = {
        QStringLiteral("label"), QStringLiteral("value"), QStringLiteral("spend"),
        QStringLiteral("purchases"), QStringLiteral("refunds"), QStringLiteral("creditsAdded"),
        QStringLiteral("periodStart"), QStringLiteral("bucketStart"), QStringLiteral("entryCount")
    };
    return reserved.contains(value);
}

void collectObjectValues(const QJsonObject &object, bool model, QSet<QString> &values)
{
    const QStringList keys = model
        ? QStringList{QStringLiteral("model"), QStringLiteral("model_id")}
        : QStringList{QStringLiteral("api_key_id"), QStringLiteral("apiKeyId"),
                      QStringLiteral("api_key"), QStringLiteral("key_id")};
    for (const QString &key : keys) {
        const QString value = identifierValue(object.value(key));
        if (!value.isEmpty())
            values.insert(value);
    }
}

void collectTextValues(const QString &text, bool model, QSet<QString> &values)
{
    const QString bounded = text.left(16384).trimmed();
    if (bounded.isEmpty())
        return;

    if (bounded.startsWith(QLatin1Char('{'))) {
        QJsonParseError error{};
        const QJsonDocument document = QJsonDocument::fromJson(bounded.toUtf8(), &error);
        if (error.error == QJsonParseError::NoError && document.isObject()) {
            const QJsonObject object = document.object();
            collectObjectValues(object, model, values);
            if (object.value(QStringLiteral("metadata")).isObject())
                collectObjectValues(object.value(QStringLiteral("metadata")).toObject(), model, values);
        }
    }

    static const QRegularExpression modelPattern(
        QStringLiteral(R"((?:^|[\s,;|])(?:model|model_id)\s*(?:=|:)\s*([A-Za-z0-9](?:[A-Za-z0-9._:@/-]{0,126}[A-Za-z0-9])?)(?=$|[\s,;|]))"),
        QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression keyPattern(
        QStringLiteral(R"((?:^|[\s,;|])(?:api_key_id|apiKeyId|api_key|key_id)\s*(?:=|:)\s*([A-Za-z0-9](?:[A-Za-z0-9._:@/-]{0,126}[A-Za-z0-9])?)(?=$|[\s,;|]))"),
        QRegularExpression::CaseInsensitiveOption);

    const QRegularExpression &pattern = model ? modelPattern : keyPattern;
    auto matches = pattern.globalMatch(bounded);
    while (matches.hasNext()) {
        const QString value = matches.next().captured(1);
        if (validIdentifier(value))
            values.insert(value);
    }
}

QString verifiedAttribution(const QJsonObject &entry, bool model)
{
    QSet<QString> values;
    collectObjectValues(entry, model, values);
    if (entry.value(QStringLiteral("metadata")).isObject())
        collectObjectValues(entry.value(QStringLiteral("metadata")).toObject(), model, values);

    for (const QString &field : {QStringLiteral("note"), QStringLiteral("ref_id")}) {
        if (entry.value(field).isString())
            collectTextValues(entry.value(field).toString(), model, values);
    }

    return values.size() == 1 ? *values.constBegin() : QString();
}

QDateTime normalizedUtc(QDateTime timestamp)
{
    if (!timestamp.isValid())
        return {};
    if (timestamp.timeSpec() == Qt::LocalTime) {
        timestamp = QDateTime(timestamp.date(), timestamp.time(), QTimeZone::UTC);
    } else {
        timestamp = timestamp.toTimeZone(QTimeZone::UTC);
    }
    if (!timestamp.isValid() || timestamp.date().year() < 1 || timestamp.date().year() > 9999)
        return {};
    return timestamp;
}

QDateTime timestampFromEpoch(qint64 value)
{
    constexpr qint64 millisecondThreshold = 100000000000LL;
    if (value > -millisecondThreshold && value < millisecondThreshold)
        return normalizedUtc(QDateTime::fromSecsSinceEpoch(value, QTimeZone::UTC));
    return normalizedUtc(QDateTime::fromMSecsSinceEpoch(value, QTimeZone::UTC));
}

QList<UsageLedgerEntry> latestEntries(QList<UsageLedgerEntry> entries)
{
    entries.erase(std::remove_if(entries.begin(), entries.end(), [](const UsageLedgerEntry &entry) {
        return !entry.createdAt.isValid() || !std::isfinite(entry.delta);
    }), entries.end());
    std::stable_sort(entries.begin(), entries.end(), [](const UsageLedgerEntry &left, const UsageLedgerEntry &right) {
        if (left.createdAt != right.createdAt)
            return left.createdAt > right.createdAt;
        return left.sourceIndex < right.sourceIndex;
    });
    if (entries.size() > UsageModel::LedgerLimit)
        entries.resize(UsageModel::LedgerLimit);
    return entries;
}

bool isRefund(const UsageLedgerEntry &entry)
{
    const QString kind = entry.kind.trimmed().toLower();
    return kind == QStringLiteral("refund") || kind.endsWith(QStringLiteral("_refund"));
}

QString chartColor(int index)
{
    static const QStringList colors = {
        QStringLiteral("#92c5ff"), QStringLiteral("#3a81f6"), QStringLiteral("#2563ef"),
        QStringLiteral("#1a4eda"), QStringLiteral("#1f3fad")
    };
    return colors.at(index % colors.size());
}

QVariantMap seriesDescriptor(const QString &id, const QString &label, const QString &dataKey,
                             const QString &color, bool addStack)
{
    QVariantMap series{
        {QStringLiteral("id"), id},
        {QStringLiteral("name"), label},
        {QStringLiteral("label"), label},
        {QStringLiteral("dataKey"), dataKey},
        {QStringLiteral("color"), color}
    };
    if (addStack)
        series.insert(QStringLiteral("stackId"), QStringLiteral("usage"));
    return series;
}

struct Bucket
{
    double spend = 0.0;
    double purchases = 0.0;
    double refunds = 0.0;
    double creditsAdded = 0.0;
    double unattributed = 0.0;
    int entryCount = 0;
    QMap<QString, double> modelSpend;
};

}

QVariantMap UsageLedgerEntry::toVariantMap() const
{
    QVariantMap result{
        {QStringLiteral("id"), id},
        {QStringLiteral("_id"), id},
        {QStringLiteral("delta"), delta},
        {QStringLiteral("kind"), kind},
        {QStringLiteral("ref_id"), refId},
        {QStringLiteral("note"), note},
        {QStringLiteral("created_at"), createdAt.toUTC().toString(Qt::ISODateWithMs)}
    };
    if (hasBalanceAfter)
        result.insert(QStringLiteral("balance_after"), balanceAfter);
    if (!modelId.isEmpty())
        result.insert(QStringLiteral("model"), modelId);
    if (!apiKeyId.isEmpty())
        result.insert(QStringLiteral("apiKeyId"), apiKeyId);
    return result;
}

UsageModel::UsageModel(QObject *parent)
    : QObject(parent)
{
}

QString UsageModel::groupBy() const
{
    return m_groupBy;
}

QString UsageModel::modelFilter() const
{
    return m_modelFilter;
}

QString UsageModel::apiKeyFilter() const
{
    return m_apiKeyFilter;
}

int UsageModel::ledgerCount() const
{
    return static_cast<int>(m_entries.size());
}

QVariantList UsageModel::ledgerEntries() const
{
    return m_ledgerEntries;
}

QVariantList UsageModel::spendEntries() const
{
    return m_aggregate.spendEntries;
}

QVariantList UsageModel::purchaseEntries() const
{
    return m_aggregate.purchaseEntries;
}

QVariantList UsageModel::chartData() const
{
    return m_aggregate.chartData;
}

QVariantList UsageModel::modelSeries() const
{
    return m_aggregate.modelSeries;
}

QVariantList UsageModel::chartSeries() const
{
    return m_aggregate.chartSeries;
}

QVariantList UsageModel::apiKeyOptions() const
{
    QVariantList options;
    options.reserve(m_aggregate.apiKeys.size());
    for (const QString &id : m_aggregate.apiKeys) {
        options.append(QVariantMap{
            {QStringLiteral("id"), id},
            {QStringLiteral("name"), id}
        });
    }
    return options;
}

QStringList UsageModel::models() const
{
    return m_aggregate.models;
}

QStringList UsageModel::apiKeys() const
{
    return m_aggregate.apiKeys;
}

double UsageModel::totalSpend() const
{
    return m_aggregate.totalSpend;
}

double UsageModel::totalPurchases() const
{
    return m_aggregate.totalPurchases;
}

double UsageModel::totalRefunds() const
{
    return m_aggregate.totalRefunds;
}

double UsageModel::totalCreditsAdded() const
{
    return m_aggregate.totalCreditsAdded;
}

double UsageModel::netCredits() const
{
    return m_aggregate.totalCreditsAdded - m_aggregate.totalSpend;
}

int UsageModel::spendEntryCount() const
{
    return m_aggregate.spendEntryCount;
}

int UsageModel::purchaseEntryCount() const
{
    return m_aggregate.purchaseEntryCount;
}

bool UsageModel::stacked() const
{
    return m_aggregate.stacked;
}

bool UsageModel::canFilterByModel() const
{
    return m_aggregate.hasModelMetadata;
}

bool UsageModel::canFilterByKey() const
{
    return m_aggregate.hasKeyMetadata;
}

bool UsageModel::hasPartialModelAttribution() const
{
    return m_aggregate.hasPartialModelAttribution;
}

bool UsageModel::hasPartialKeyAttribution() const
{
    return m_aggregate.hasPartialKeyAttribution;
}

QString UsageModel::modelFilterUnavailableReason() const
{
    if (m_aggregate.hasModelMetadata)
        return {};
    return QStringLiteral("The latest ledger entries contain no verifiable model attribution.");
}

QString UsageModel::keyFilterUnavailableReason() const
{
    if (m_aggregate.hasKeyMetadata)
        return {};
    return QStringLiteral("The latest ledger entries contain no verifiable API key attribution.");
}

QString UsageModel::filterLimitation() const
{
    QStringList limitations;
    if (!m_aggregate.hasModelMetadata) {
        limitations.append(modelFilterUnavailableReason());
    } else if (m_aggregate.hasPartialModelAttribution) {
        limitations.append(QStringLiteral("Some spend entries have no verifiable model attribution."));
    }
    if (!m_aggregate.hasKeyMetadata) {
        limitations.append(keyFilterUnavailableReason());
    } else if (m_aggregate.hasPartialKeyAttribution) {
        limitations.append(QStringLiteral("Some spend entries have no verifiable API key attribution."));
    }
    return limitations.join(QLatin1Char(' '));
}

QString UsageModel::normalizeGroupBy(const QString &groupBy)
{
    const QString normalized = groupBy.trimmed().toLower();
    if (normalized == QStringLiteral("week") || normalized == QStringLiteral("month"))
        return normalized;
    return QStringLiteral("day");
}

QDateTime UsageModel::parseTimestamp(const QJsonValue &value)
{
    if (value.isObject()) {
        const QJsonObject object = value.toObject();
        if (object.contains(QStringLiteral("$date"))) {
            const QJsonValue date = object.value(QStringLiteral("$date"));
            if (date.isObject()) {
                const QJsonValue milliseconds = date.toObject().value(QStringLiteral("$numberLong"));
                if (milliseconds.isString()) {
                    bool valid = false;
                    const qint64 epoch = milliseconds.toString().toLongLong(&valid);
                    if (valid)
                        return normalizedUtc(QDateTime::fromMSecsSinceEpoch(epoch, QTimeZone::UTC));
                }
            }
            return parseTimestamp(date);
        }
        if (object.contains(QStringLiteral("$numberLong")))
            return parseTimestamp(object.value(QStringLiteral("$numberLong")));
        return {};
    }

    if (value.isDouble()) {
        const double number = value.toDouble();
        constexpr double minimumTimestamp = -62135596800000.0;
        constexpr double maximumTimestamp = 253402300799999.0;
        if (!std::isfinite(number) || number < minimumTimestamp || number > maximumTimestamp)
            return {};
        return timestampFromEpoch(static_cast<qint64>(number));
    }

    if (!value.isString())
        return {};
    const QString text = value.toString().trimmed();
    if (text.isEmpty())
        return {};

    QDateTime timestamp = QDateTime::fromString(text, Qt::ISODateWithMs);
    if (!timestamp.isValid())
        timestamp = QDateTime::fromString(text, Qt::ISODate);
    if (timestamp.isValid())
        return normalizedUtc(timestamp);

    bool integer = false;
    const qint64 epoch = text.toLongLong(&integer);
    static const QRegularExpression integerPattern(QStringLiteral("^-?\\d{1,18}$"));
    if (integer && integerPattern.match(text).hasMatch())
        return timestampFromEpoch(epoch);

    static const QStringList formats = {
        QStringLiteral("yyyy-MM-dd HH:mm:ss.zzz"),
        QStringLiteral("yyyy-MM-dd HH:mm:ss")
    };
    for (const QString &format : formats) {
        timestamp = QDateTime::fromString(text, format);
        if (timestamp.isValid())
            return normalizedUtc(timestamp);
    }
    return {};
}

QDate UsageModel::bucketStart(const QDateTime &timestamp, const QString &groupBy)
{
    const QDateTime utc = normalizedUtc(timestamp);
    if (!utc.isValid())
        return {};
    const QDate date = utc.date();
    const QString group = normalizeGroupBy(groupBy);
    if (group == QStringLiteral("week"))
        return date.addDays(1 - date.dayOfWeek());
    if (group == QStringLiteral("month"))
        return QDate(date.year(), date.month(), 1);
    return date;
}

QString UsageModel::bucketLabel(const QDateTime &timestamp, const QString &groupBy)
{
    const QDate start = bucketStart(timestamp, groupBy);
    if (!start.isValid())
        return {};
    if (normalizeGroupBy(groupBy) == QStringLiteral("month"))
        return start.toString(QStringLiteral("yyyy-MM"));
    return start.toString(QStringLiteral("yyyy-MM-dd"));
}

QString UsageModel::verifiedModelId(const QJsonObject &entry)
{
    return verifiedAttribution(entry, true);
}

QString UsageModel::verifiedApiKeyId(const QJsonObject &entry)
{
    return verifiedAttribution(entry, false);
}

std::optional<UsageLedgerEntry> UsageModel::parseEntry(const QJsonObject &object, int sourceIndex)
{
    const auto delta = finiteNumber(object.value(QStringLiteral("delta")));
    const QDateTime createdAt = parseTimestamp(object.value(QStringLiteral("created_at")));
    if (!delta || !createdAt.isValid())
        return std::nullopt;

    UsageLedgerEntry entry;
    entry.id = object.value(QStringLiteral("_id")).toString(object.value(QStringLiteral("id")).toString());
    entry.delta = *delta;
    if (const auto balance = finiteNumber(object.value(QStringLiteral("balance_after")))) {
        entry.balanceAfter = *balance;
        entry.hasBalanceAfter = true;
    }
    entry.kind = object.value(QStringLiteral("kind")).toString().left(128);
    entry.refId = object.value(QStringLiteral("ref_id")).toString().left(16384);
    entry.note = object.value(QStringLiteral("note")).toString().left(16384);
    entry.createdAt = createdAt;
    entry.modelId = verifiedModelId(object);
    if (reservedChartKey(entry.modelId))
        entry.modelId.clear();
    entry.apiKeyId = verifiedApiKeyId(object);
    entry.sourceIndex = sourceIndex;
    return entry;
}

QList<UsageLedgerEntry> UsageModel::parseLedger(const QJsonArray &ledger)
{
    QList<UsageLedgerEntry> entries;
    entries.reserve(std::min<qsizetype>(ledger.size(), LedgerLimit));
    for (qsizetype index = 0; index < ledger.size(); ++index) {
        if (!ledger.at(index).isObject())
            continue;
        auto entry = parseEntry(ledger.at(index).toObject(), static_cast<int>(index));
        if (entry)
            entries.append(std::move(*entry));
    }
    return latestEntries(std::move(entries));
}

QList<UsageLedgerEntry> UsageModel::parseLedger(const QVariantList &ledger)
{
    QJsonArray array;
    for (const QVariant &entry : ledger)
        array.append(QJsonValue::fromVariant(entry));
    return parseLedger(array);
}

UsageAggregate UsageModel::aggregate(const QList<UsageLedgerEntry> &input, const QString &groupBy,
                                     const QString &modelFilter, const QString &apiKeyFilter)
{
    const QList<UsageLedgerEntry> entries = latestEntries(input);
    const QString group = normalizeGroupBy(groupBy);
    const QString selectedModel = normalizedFilter(modelFilter);
    const QString selectedKey = normalizedFilter(apiKeyFilter);

    UsageAggregate result;
    QSet<QString> availableModels;
    QSet<QString> availableKeys;
    int spendTotal = 0;
    int modelAttributed = 0;
    int keyAttributed = 0;

    for (const UsageLedgerEntry &entry : entries) {
        if (entry.delta >= 0.0)
            continue;
        ++spendTotal;
        const bool hasModel = validIdentifier(entry.modelId) && !reservedChartKey(entry.modelId);
        const bool hasKey = validIdentifier(entry.apiKeyId);
        if (hasModel) {
            availableModels.insert(entry.modelId);
            ++modelAttributed;
        }
        if (hasKey) {
            availableKeys.insert(entry.apiKeyId);
            ++keyAttributed;
        }
    }

    result.models = QStringList(availableModels.values());
    result.models.sort(Qt::CaseSensitive);
    result.apiKeys = QStringList(availableKeys.values());
    result.apiKeys.sort(Qt::CaseSensitive);
    result.hasModelMetadata = modelAttributed > 0;
    result.hasKeyMetadata = keyAttributed > 0;
    result.hasPartialModelAttribution = modelAttributed > 0 && modelAttributed < spendTotal;
    result.hasPartialKeyAttribution = keyAttributed > 0 && keyAttributed < spendTotal;

    QMap<QDate, Bucket> buckets;
    QSet<QString> presentModels;
    double unattributedSpend = 0.0;

    for (const UsageLedgerEntry &entry : entries) {
        const QString model = validIdentifier(entry.modelId) && !reservedChartKey(entry.modelId)
            ? entry.modelId : QString();
        const QString key = validIdentifier(entry.apiKeyId) ? entry.apiKeyId : QString();
        if (selectedModel != kAll && model != selectedModel)
            continue;
        if (selectedKey != kAll && key != selectedKey)
            continue;

        if (entry.delta < 0.0) {
            const double spend = -entry.delta;
            const QDate start = bucketStart(entry.createdAt, group);
            if (!start.isValid())
                continue;
            Bucket &bucket = buckets[start];
            bucket.spend += spend;
            ++bucket.entryCount;
            result.totalSpend += spend;
            ++result.spendEntryCount;
            result.spendEntries.append(entry.toVariantMap());
            if (model.isEmpty()) {
                bucket.unattributed += spend;
                unattributedSpend += spend;
            } else {
                bucket.modelSpend[model] += spend;
                presentModels.insert(model);
            }
        } else if (entry.delta > 0.0) {
            const QDate start = bucketStart(entry.createdAt, group);
            if (!start.isValid())
                continue;
            Bucket &bucket = buckets[start];
            bucket.creditsAdded += entry.delta;
            ++bucket.entryCount;
            result.totalCreditsAdded += entry.delta;
            ++result.purchaseEntryCount;
            result.purchaseEntries.append(entry.toVariantMap());
            if (isRefund(entry)) {
                bucket.refunds += entry.delta;
                result.totalRefunds += entry.delta;
            } else {
                bucket.purchases += entry.delta;
                result.totalPurchases += entry.delta;
            }
        }
    }

    QStringList seriesModels(presentModels.values());
    seriesModels.sort(Qt::CaseSensitive);
    result.stacked = selectedModel == kAll && seriesModels.size() > 1;
    result.modelSeries.reserve(seriesModels.size());
    for (const QString &model : seriesModels) {
        result.modelSeries.append(seriesDescriptor(model, model, model,
                                                   chartColor(result.models.indexOf(model)), result.stacked));
    }

    QString unattributedKey = kUnattributed;
    while (presentModels.contains(unattributedKey))
        unattributedKey.prepend(QLatin1Char('_'));
    const bool showUnattributed = result.stacked && unattributedSpend > 0.0;

    if (result.stacked) {
        result.chartSeries = result.modelSeries;
        if (showUnattributed) {
            result.chartSeries.append(seriesDescriptor(kUnattributed, QStringLiteral("Unattributed"),
                                                       unattributedKey, QStringLiteral("#78838e"), true));
        }
    } else {
        result.chartSeries.append(seriesDescriptor(QStringLiteral("value"), QStringLiteral("Value"),
                                                   QStringLiteral("value"), QStringLiteral("#0037ff"), false));
    }

    for (auto iterator = buckets.cbegin(); iterator != buckets.cend(); ++iterator) {
        const Bucket &bucket = iterator.value();
        QVariantMap row;
        for (const QString &model : seriesModels)
            row.insert(model, bucket.modelSpend.value(model));
        if (showUnattributed)
            row.insert(unattributedKey, bucket.unattributed);
        row.insert(QStringLiteral("label"), bucketLabel(QDateTime(iterator.key(), QTime(0, 0), QTimeZone::UTC), group));
        row.insert(QStringLiteral("value"), bucket.spend);
        row.insert(QStringLiteral("spend"), bucket.spend);
        row.insert(QStringLiteral("purchases"), bucket.purchases);
        row.insert(QStringLiteral("refunds"), bucket.refunds);
        row.insert(QStringLiteral("creditsAdded"), bucket.creditsAdded);
        row.insert(QStringLiteral("periodStart"), iterator.key().toString(QStringLiteral("yyyy-MM-dd")));
        row.insert(QStringLiteral("bucketStart"), iterator.key().toString(QStringLiteral("yyyy-MM-dd")));
        row.insert(QStringLiteral("entryCount"), bucket.entryCount);
        result.chartData.append(row);
    }

    return result;
}

void UsageModel::setGroupBy(const QString &groupBy)
{
    const QString normalized = normalizeGroupBy(groupBy);
    if (m_groupBy == normalized)
        return;
    m_groupBy = normalized;
    emit groupByChanged();
    rebuild();
}

void UsageModel::setModelFilter(const QString &modelFilter)
{
    QString normalized = normalizedFilter(modelFilter);
    if (normalized != kAll && (!m_aggregate.hasModelMetadata || !m_aggregate.models.contains(normalized)))
        normalized = kAll;
    if (m_modelFilter == normalized)
        return;
    m_modelFilter = normalized;
    emit modelFilterChanged();
    rebuild();
}

void UsageModel::setApiKeyFilter(const QString &apiKeyFilter)
{
    QString normalized = normalizedFilter(apiKeyFilter);
    if (normalized != kAll && (!m_aggregate.hasKeyMetadata || !m_aggregate.apiKeys.contains(normalized)))
        normalized = kAll;
    if (m_apiKeyFilter == normalized)
        return;
    m_apiKeyFilter = normalized;
    emit apiKeyFilterChanged();
    rebuild();
}

void UsageModel::setLedger(const QJsonArray &ledger)
{
    setEntries(parseLedger(ledger));
}

void UsageModel::setLedger(const QVariantList &ledger)
{
    setEntries(parseLedger(ledger));
}

bool UsageModel::setLedgerData(const QVariant &ledger)
{
    if (ledger.metaType().id() == QMetaType::QJsonArray) {
        setLedger(ledger.value<QJsonArray>());
        return true;
    }
    if (ledger.metaType().id() == QMetaType::QVariantList) {
        setLedger(ledger.toList());
        return true;
    }
    if (ledger.metaType().id() == QMetaType::QJsonDocument) {
        const QJsonDocument document = ledger.value<QJsonDocument>();
        if (document.isArray()) {
            setLedger(document.array());
            return true;
        }
        if (document.isObject())
            return setLedgerData(document.object().toVariantMap());
    }
    if (ledger.metaType().id() == QMetaType::QJsonObject)
        return setLedgerData(ledger.value<QJsonObject>().toVariantMap());
    if (ledger.metaType().id() == QMetaType::QVariantMap) {
        const QVariantMap object = ledger.toMap();
        for (const QString &key : {QStringLiteral("ledger"), QStringLiteral("entries"),
                                   QStringLiteral("items"), QStringLiteral("data")}) {
            if (object.contains(key))
                return setLedgerData(object.value(key));
        }
    }
    clear();
    return false;
}

bool UsageModel::setLedgerJson(const QByteArray &json)
{
    QJsonParseError error{};
    const QJsonDocument document = QJsonDocument::fromJson(json, &error);
    if (error.error != QJsonParseError::NoError) {
        clear();
        return false;
    }
    return setLedgerData(QVariant::fromValue(document));
}

void UsageModel::clear()
{
    setLedger(QJsonArray{});
}

void UsageModel::setEntries(const QList<UsageLedgerEntry> &entries)
{
    m_entries = latestEntries(entries);
    m_ledgerEntries.clear();
    m_ledgerEntries.reserve(m_entries.size());
    for (const UsageLedgerEntry &entry : m_entries)
        m_ledgerEntries.append(entry.toVariantMap());
    emit ledgerChanged();
    rebuild();
}

void UsageModel::rebuild()
{
    UsageAggregate next = aggregate(m_entries, m_groupBy, m_modelFilter, m_apiKeyFilter);
    bool modelReset = false;
    bool keyReset = false;
    if (m_modelFilter != kAll && (!next.hasModelMetadata || !next.models.contains(m_modelFilter))) {
        m_modelFilter = kAll;
        modelReset = true;
    }
    if (m_apiKeyFilter != kAll && (!next.hasKeyMetadata || !next.apiKeys.contains(m_apiKeyFilter))) {
        m_apiKeyFilter = kAll;
        keyReset = true;
    }
    if (modelReset || keyReset)
        next = aggregate(m_entries, m_groupBy, m_modelFilter, m_apiKeyFilter);
    m_aggregate = std::move(next);
    if (modelReset)
        emit modelFilterChanged();
    if (keyReset)
        emit apiKeyFilterChanged();
    emit usageChanged();
}
