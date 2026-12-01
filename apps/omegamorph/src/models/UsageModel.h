#pragma once

#include <QByteArray>
#include <QDate>
#include <QDateTime>
#include <QJsonArray>
#include <QJsonObject>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include <optional>

struct UsageLedgerEntry
{
    QString id;
    double delta = 0.0;
    double balanceAfter = 0.0;
    bool hasBalanceAfter = false;
    QString kind;
    QString refId;
    QString note;
    QDateTime createdAt;
    QString modelId;
    QString apiKeyId;
    int sourceIndex = 0;

    QVariantMap toVariantMap() const;
};

struct UsageAggregate
{
    QVariantList chartData;
    QVariantList modelSeries;
    QVariantList chartSeries;
    QVariantList spendEntries;
    QVariantList purchaseEntries;
    QStringList models;
    QStringList apiKeys;
    double totalSpend = 0.0;
    double totalPurchases = 0.0;
    double totalRefunds = 0.0;
    double totalCreditsAdded = 0.0;
    int spendEntryCount = 0;
    int purchaseEntryCount = 0;
    bool stacked = false;
    bool hasModelMetadata = false;
    bool hasKeyMetadata = false;
    bool hasPartialModelAttribution = false;
    bool hasPartialKeyAttribution = false;
};

class UsageModel : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString groupBy READ groupBy WRITE setGroupBy NOTIFY groupByChanged)
    Q_PROPERTY(QString modelFilter READ modelFilter WRITE setModelFilter NOTIFY modelFilterChanged)
    Q_PROPERTY(QString model READ modelFilter WRITE setModelFilter NOTIFY modelFilterChanged)
    Q_PROPERTY(QString apiKeyFilter READ apiKeyFilter WRITE setApiKeyFilter NOTIFY apiKeyFilterChanged)
    Q_PROPERTY(QString apiKeyId READ apiKeyFilter WRITE setApiKeyFilter NOTIFY apiKeyFilterChanged)
    Q_PROPERTY(int ledgerCount READ ledgerCount NOTIFY ledgerChanged)
    Q_PROPERTY(int count READ ledgerCount NOTIFY ledgerChanged)
    Q_PROPERTY(QVariantList ledgerEntries READ ledgerEntries NOTIFY ledgerChanged)
    Q_PROPERTY(QVariantList spendEntries READ spendEntries NOTIFY usageChanged)
    Q_PROPERTY(QVariantList purchaseEntries READ purchaseEntries NOTIFY usageChanged)
    Q_PROPERTY(QVariantList chartData READ chartData NOTIFY usageChanged)
    Q_PROPERTY(QVariantList modelSeries READ modelSeries NOTIFY usageChanged)
    Q_PROPERTY(QVariantList chartSeries READ chartSeries NOTIFY usageChanged)
    Q_PROPERTY(QVariantList apiKeyOptions READ apiKeyOptions NOTIFY usageChanged)
    Q_PROPERTY(QStringList models READ models NOTIFY usageChanged)
    Q_PROPERTY(QStringList apiKeys READ apiKeys NOTIFY usageChanged)
    Q_PROPERTY(double totalSpend READ totalSpend NOTIFY usageChanged)
    Q_PROPERTY(double totalPurchases READ totalPurchases NOTIFY usageChanged)
    Q_PROPERTY(double totalRefunds READ totalRefunds NOTIFY usageChanged)
    Q_PROPERTY(double totalCreditsAdded READ totalCreditsAdded NOTIFY usageChanged)
    Q_PROPERTY(double netCredits READ netCredits NOTIFY usageChanged)
    Q_PROPERTY(int spendEntryCount READ spendEntryCount NOTIFY usageChanged)
    Q_PROPERTY(int purchaseEntryCount READ purchaseEntryCount NOTIFY usageChanged)
    Q_PROPERTY(bool stacked READ stacked NOTIFY usageChanged)
    Q_PROPERTY(bool canFilterByModel READ canFilterByModel NOTIFY usageChanged)
    Q_PROPERTY(bool canFilterByKey READ canFilterByKey NOTIFY usageChanged)
    Q_PROPERTY(bool hasPartialModelAttribution READ hasPartialModelAttribution NOTIFY usageChanged)
    Q_PROPERTY(bool hasPartialKeyAttribution READ hasPartialKeyAttribution NOTIFY usageChanged)
    Q_PROPERTY(QString modelFilterUnavailableReason READ modelFilterUnavailableReason NOTIFY usageChanged)
    Q_PROPERTY(QString keyFilterUnavailableReason READ keyFilterUnavailableReason NOTIFY usageChanged)
    Q_PROPERTY(QString filterLimitation READ filterLimitation NOTIFY usageChanged)

public:
    static constexpr int LedgerLimit = 50;

    explicit UsageModel(QObject *parent = nullptr);

    QString groupBy() const;
    QString modelFilter() const;
    QString apiKeyFilter() const;
    int ledgerCount() const;
    QVariantList ledgerEntries() const;
    QVariantList spendEntries() const;
    QVariantList purchaseEntries() const;
    QVariantList chartData() const;
    QVariantList modelSeries() const;
    QVariantList chartSeries() const;
    QVariantList apiKeyOptions() const;
    QStringList models() const;
    QStringList apiKeys() const;
    double totalSpend() const;
    double totalPurchases() const;
    double totalRefunds() const;
    double totalCreditsAdded() const;
    double netCredits() const;
    int spendEntryCount() const;
    int purchaseEntryCount() const;
    bool stacked() const;
    bool canFilterByModel() const;
    bool canFilterByKey() const;
    bool hasPartialModelAttribution() const;
    bool hasPartialKeyAttribution() const;
    QString modelFilterUnavailableReason() const;
    QString keyFilterUnavailableReason() const;
    QString filterLimitation() const;

    static QString normalizeGroupBy(const QString &groupBy);
    static QDateTime parseTimestamp(const QJsonValue &value);
    static QDate bucketStart(const QDateTime &timestamp, const QString &groupBy);
    static QString bucketLabel(const QDateTime &timestamp, const QString &groupBy);
    static QString verifiedModelId(const QJsonObject &entry);
    static QString verifiedApiKeyId(const QJsonObject &entry);
    static std::optional<UsageLedgerEntry> parseEntry(const QJsonObject &object, int sourceIndex = 0);
    static QList<UsageLedgerEntry> parseLedger(const QJsonArray &ledger);
    static QList<UsageLedgerEntry> parseLedger(const QVariantList &ledger);
    static UsageAggregate aggregate(const QList<UsageLedgerEntry> &entries,
                                    const QString &groupBy = QStringLiteral("day"),
                                    const QString &modelFilter = QStringLiteral("all"),
                                    const QString &apiKeyFilter = QStringLiteral("all"));

public slots:
    void setGroupBy(const QString &groupBy);
    void setModelFilter(const QString &modelFilter);
    void setApiKeyFilter(const QString &apiKeyFilter);
    void setLedger(const QJsonArray &ledger);
    void setLedger(const QVariantList &ledger);
    bool setLedgerData(const QVariant &ledger);
    bool setLedgerJson(const QByteArray &json);
    void clear();

signals:
    void groupByChanged();
    void modelFilterChanged();
    void apiKeyFilterChanged();
    void ledgerChanged();
    void usageChanged();

private:
    void rebuild();
    void setEntries(const QList<UsageLedgerEntry> &entries);

    QList<UsageLedgerEntry> m_entries;
    QVariantList m_ledgerEntries;
    UsageAggregate m_aggregate;
    QString m_groupBy = QStringLiteral("day");
    QString m_modelFilter = QStringLiteral("all");
    QString m_apiKeyFilter = QStringLiteral("all");
};
