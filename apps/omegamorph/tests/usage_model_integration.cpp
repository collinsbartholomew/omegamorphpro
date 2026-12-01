#include "usage_model_integration.h"

#include "models/UsageModel.h"

#include <QCoreApplication>
#include <QtTest/QtTest>

#include <cmath>

namespace {
QJsonObject entry(double delta, const QString &createdAt, const QString &kind,
                  const QString &model = {}, const QString &key = {})
{
    return {
        {QStringLiteral("_id"), createdAt + model + key + QString::number(delta)},
        {QStringLiteral("delta"), delta},
        {QStringLiteral("kind"), kind},
        {QStringLiteral("created_at"), createdAt},
        {QStringLiteral("note"), QStringLiteral("usage")},
        {QStringLiteral("ref_id"), createdAt + model + key + QString::number(delta)},
        {QStringLiteral("model"), model},
        {QStringLiteral("api_key_id"), key}
    };
}

QJsonArray fixtureEntries()
{
    return {
        entry(-2.0, QStringLiteral("2026-11-25T12:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy"), QStringLiteral("key-1")),
        entry(-3.0, QStringLiteral("2026-11-18T12:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy-restyle-2"), QStringLiteral("key-2")),
        entry(5.0, QStringLiteral("2026-11-20T12:00:00Z"), QStringLiteral("purchase")),
        entry(1.0, QStringLiteral("2026-11-21T12:00:00Z"), QStringLiteral("refund")),
        entry(0.0, QStringLiteral("2026-11-22T12:00:00Z"), QStringLiteral("noop"))
    };
}
}

void UsageModelIntegrationTest::latest_50_entries_are_kept_newest_first()
{
    QJsonArray entries;
    entries.append(entry(0.0, QStringLiteral("invalid"), QStringLiteral("generation")));
    for (int index = 0; index < 55; ++index) {
        entries.append(entry(-index, QStringLiteral("2026-%1-%2T00:00:00Z")
            .arg(1 + index / 28, 2, 10, QLatin1Char('0')).arg(1 + index % 28, 2, 10, QLatin1Char('0')),
            QStringLiteral("generation"), QStringLiteral("lucy"), QStringLiteral("key")));
    }
    UsageModel model;
    model.setLedger(entries);
    QCOMPARE(model.ledgerCount(), 50);
    QCOMPARE(model.spendEntryCount(), 50);
    QVERIFY(model.ledgerEntries().first().toMap().value(QStringLiteral("created_at")).toString()
            >= model.ledgerEntries().last().toMap().value(QStringLiteral("created_at")).toString());
}

void UsageModelIntegrationTest::spend_purchase_refund_and_zero_semantics()
{
    UsageModel model;
    model.setLedger(fixtureEntries());
    QCOMPARE(model.totalSpend(), 5.0);
    QCOMPARE(model.totalPurchases(), 5.0);
    QCOMPARE(model.totalRefunds(), 1.0);
    QCOMPARE(model.totalCreditsAdded(), 6.0);
    QCOMPARE(model.netCredits(), 1.0);
    QCOMPARE(model.spendEntryCount(), 2);
    QCOMPARE(model.purchaseEntryCount(), 2);
}

void UsageModelIntegrationTest::day_week_month_buckets_in_utc()
{
    UsageModel model;
    model.setGroupBy(QStringLiteral("day"));
    model.setLedger(fixtureEntries());
    QCOMPARE(model.chartData().size(), 4);
    model.setGroupBy(QStringLiteral("week"));
    QStringList starts;
    for (const QVariant &row : model.chartData())
        starts.append(row.toMap().value(QStringLiteral("periodStart")).toString());
    QCOMPARE(starts, QStringList({QStringLiteral("2026-11-16"), QStringLiteral("2026-11-23")}));
    model.setGroupBy(QStringLiteral("month"));
    QCOMPARE(model.chartData().size(), 1);
    QCOMPARE(model.chartData().first().toMap().value(QStringLiteral("label")).toString(), QStringLiteral("2026-11"));
    QCOMPARE(model.chartData().first().toMap().value(QStringLiteral("periodStart")).toString(), QStringLiteral("2026-11-01"));
}

void UsageModelIntegrationTest::verified_attribution_and_filters()
{
    UsageModel model;
    model.setLedger(fixtureEntries());
    QVERIFY(model.canFilterByModel());
    QVERIFY(model.canFilterByKey());
    QCOMPARE(model.models(), QStringList({QStringLiteral("lucy"), QStringLiteral("lucy-restyle-2")}));
    QCOMPARE(model.apiKeys(), QStringList({QStringLiteral("key-1"), QStringLiteral("key-2")}));
    QVERIFY(model.stacked());
    QCOMPARE(model.chartSeries().size(), 2);
    model.setModelFilter(QStringLiteral("lucy"));
    QCOMPARE(model.totalSpend(), 2.0);
    model.setApiKeyFilter(QStringLiteral("key-2"));
    QCOMPARE(model.totalSpend(), 0.0);
    model.setModelFilter(QStringLiteral("unknown"));
    QCOMPARE(model.modelFilter(), QStringLiteral("all"));
    model.setApiKeyFilter(QStringLiteral("unknown"));
    QCOMPARE(model.apiKeyFilter(), QStringLiteral("all"));
    QCOMPARE(model.totalSpend(), 5.0);
}

void UsageModelIntegrationTest::partial_and_conflicting_attribution()
{
    UsageModel model;
    model.setLedger(QJsonArray::fromVariantList({
        entry(-2.0, QStringLiteral("2026-11-25T12:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy")),
        entry(-1.0, QStringLiteral("2026-11-24T12:00:00Z"), QStringLiteral("generation"))
    }));
    QVERIFY(model.hasPartialModelAttribution());
    QVERIFY(model.filterLimitation().contains(QStringLiteral("Some spend")));

    UsageModel conflicting;
    QJsonObject item = entry(-2.0, QStringLiteral("2026-11-25T12:00:00Z"), QStringLiteral("generation"));
    item.insert(QStringLiteral("note"), QStringLiteral("model=lucy,model=lucy-vton"));
    conflicting.setLedger(QJsonArray::fromVariantList({item}));
    QVERIFY(!conflicting.canFilterByModel());
    QVERIFY(!conflicting.modelFilterUnavailableReason().isEmpty());
}

void UsageModelIntegrationTest::group_by_chart_and_signal_contract()
{
    UsageModel model;
    QSignalSpy usageSpy(&model, &UsageModel::usageChanged);
    QSignalSpy ledgerSpy(&model, &UsageModel::ledgerChanged);
    QSignalSpy groupSpy(&model, &UsageModel::groupByChanged);
    model.setLedger(fixtureEntries());
    model.setGroupBy(QStringLiteral("week"));
    QCOMPARE(usageSpy.count(), 2);
    QCOMPARE(ledgerSpy.count(), 1);
    QCOMPARE(groupSpy.count(), 1);
    QCOMPARE(model.chartData().size(), 2);
    double spend = 0.0;
    double purchases = 0.0;
    double refunds = 0.0;
    double creditsAdded = 0.0;
    for (const QVariant &row : model.chartData()) {
        spend += row.toMap().value(QStringLiteral("value")).toDouble();
        purchases += row.toMap().value(QStringLiteral("purchases")).toDouble();
        refunds += row.toMap().value(QStringLiteral("refunds")).toDouble();
        creditsAdded += row.toMap().value(QStringLiteral("creditsAdded")).toDouble();
    }
    QCOMPARE(spend, 5.0);
    QCOMPARE(purchases, 5.0);
    QCOMPARE(refunds, 1.0);
    QCOMPARE(creditsAdded, 6.0);
}

// ---------------------------------------------------------------------------
// Repeat Stage 4 audit lane: regression coverage for the semantics the
// usage service/model audit must revalidate. The class lives in this .cpp
// (the header is owned by the original Stage 4 lane) and is executed by the
// custom main() below together with the original test class.
// ---------------------------------------------------------------------------
class UsageModelStage4AuditTest : public QObject
{
    Q_OBJECT

private slots:
    void fractional_precision_is_never_rounded();
    void invalid_entries_are_dropped_before_the_latest_50_cap();
    void timestamps_are_normalized_to_utc_buckets();
    void zero_and_negative_zero_deltas_are_ignored();
    void kind_driven_refund_semantics();
    void attribution_sources_conflicts_and_reserved_ids();
    void loading_error_and_stale_boundary_inputs();
    void refresh_replaces_instead_of_merging();
    void filter_reset_when_a_new_ledger_drops_attribution();
    void qml_chart_data_and_series_compatibility();
};

void UsageModelStage4AuditTest::fractional_precision_is_never_rounded()
{
    UsageModel model;
    model.setLedger(QJsonArray{
        entry(-0.001, QStringLiteral("2026-11-25T00:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy")),
        entry(-0.002, QStringLiteral("2026-11-25T01:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy")),
        entry(-0.007, QStringLiteral("2026-11-25T02:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy")),
        entry(0.001, QStringLiteral("2026-11-25T03:00:00Z"), QStringLiteral("bonus")),
    });
    QCOMPARE(model.spendEntryCount(), 3);
    QVERIFY(qAbs(model.totalSpend() - 0.010) < 1e-12);
    QVERIFY(qAbs(model.totalCreditsAdded() - 0.001) < 1e-12);
    QCOMPARE(model.chartData().size(), 1);
    QVERIFY(qAbs(model.chartData().first().toMap().value(QStringLiteral("value")).toDouble() - 0.010) < 1e-12);
    // A single fractional delta survives parsing and serialization bit-exactly.
    UsageModel single;
    single.setLedger(QJsonArray{entry(-0.001, QStringLiteral("2026-11-25T00:00:00Z"), QStringLiteral("generation"))});
    QCOMPARE(single.ledgerEntries().first().toMap().value(QStringLiteral("delta")).toDouble(), -0.001);
    QVERIFY(qAbs(single.totalSpend() - 0.001) < 1e-15);
}

void UsageModelStage4AuditTest::invalid_entries_are_dropped_before_the_latest_50_cap()
{
    QJsonArray entries;
    for (int index = 0; index < 60; ++index) {
        const QString stamp = QDate(2026, 1, 1).addDays(index).toString(QStringLiteral("yyyy-MM-dd"))
            + QStringLiteral("T00:00:00Z");
        if (index % 6 == 5) {
            // No created_at: invalid, must not consume one of the 50 slots.
            entries.append(QJsonObject{
                {QStringLiteral("_id"), QStringLiteral("bad-%1").arg(index)},
                {QStringLiteral("delta"), -1.0},
                {QStringLiteral("kind"), QStringLiteral("generation")},
            });
            continue;
        }
        entries.append(entry(-1.0, stamp, QStringLiteral("generation")));
    }
    UsageModel model;
    model.setLedger(entries);
    QCOMPARE(model.ledgerCount(), UsageModel::LedgerLimit);
    QCOMPARE(model.spendEntryCount(), UsageModel::LedgerLimit);
    // Newest valid entry first; index 59 is invalid, so the newest valid is 58.
    const QString newest = QDate(2026, 1, 1).addDays(58).toString(QStringLiteral("yyyy-MM-dd"));
    QVERIFY(model.ledgerEntries().first().toMap().value(QStringLiteral("created_at")).toString()
            .startsWith(newest));
    // Equal timestamps keep source order (earlier array position ranks newer).
    UsageModel tied;
    tied.setLedger(QJsonArray{
        entry(-1.0, QStringLiteral("2026-11-25T00:00:00Z"), QStringLiteral("generation")),
        entry(-2.0, QStringLiteral("2026-11-25T00:00:00Z"), QStringLiteral("generation")),
    });
    QCOMPARE(tied.ledgerEntries().first().toMap().value(QStringLiteral("delta")).toDouble(), -1.0);
    QCOMPARE(tied.ledgerEntries().last().toMap().value(QStringLiteral("delta")).toDouble(), -2.0);
}

void UsageModelStage4AuditTest::timestamps_are_normalized_to_utc_buckets()
{
    UsageModel model;
    // 2026-11-25T01:00:00+05:00 is 2026-11-24T20:00:00Z: the UTC day bucket shifts.
    model.setLedger(QJsonArray{
        entry(-1.0, QStringLiteral("2026-11-25T01:00:00+05:00"), QStringLiteral("generation")),
    });
    QCOMPARE(model.chartData().size(), 1);
    QCOMPARE(model.chartData().first().toMap().value(QStringLiteral("periodStart")).toString(),
             QStringLiteral("2026-11-24"));

    // Epoch seconds, epoch millis, extended JSON $numberLong, and numeric string agree.
    UsageModel epochs;
    const QJsonObject seconds{
        {QStringLiteral("delta"), -1.0},
        {QStringLiteral("created_at"), 1764115200.0},
    };
    QJsonObject millis{
        {QStringLiteral("delta"), -2.0},
    };
    millis.insert(QStringLiteral("created_at"),
                  QJsonObject{{QStringLiteral("$date"),
                               QJsonObject{{QStringLiteral("$numberLong"), QStringLiteral("1764115200000")}}}});
    const QJsonObject numericString{
        {QStringLiteral("delta"), -3.0},
        {QStringLiteral("created_at"), QStringLiteral("1764115200")},
    };
    epochs.setLedger(QJsonArray{seconds, millis, numericString});
    QCOMPARE(epochs.ledgerCount(), 3);
    QCOMPARE(epochs.chartData().size(), 1);
    QCOMPARE(epochs.chartData().first().toMap().value(QStringLiteral("label")).toString(),
             QStringLiteral("2025-11-26"));
    QVERIFY(qAbs(epochs.totalSpend() - 6.0) < 1e-12);

    // Week bucket uses the ISO Monday; 2027-01-01 (Friday) belongs to the week of 2026-12-28.
    UsageModel weekModel;
    weekModel.setLedger(QJsonArray{entry(-1.0, QStringLiteral("2027-01-01T00:00:00Z"), QStringLiteral("generation"))});
    weekModel.setGroupBy(QStringLiteral("week"));
    QCOMPARE(weekModel.chartData().first().toMap().value(QStringLiteral("periodStart")).toString(),
             QStringLiteral("2026-12-28"));
    // Group-by values normalize: unknown becomes day, matching is case-insensitive.
    weekModel.setGroupBy(QStringLiteral("MONTH"));
    QCOMPARE(weekModel.groupBy(), QStringLiteral("month"));
    weekModel.setGroupBy(QStringLiteral("nonsense"));
    QCOMPARE(weekModel.groupBy(), QStringLiteral("day"));
}

void UsageModelStage4AuditTest::zero_and_negative_zero_deltas_are_ignored()
{
    UsageModel model;
    QJsonObject negativeZero{
        {QStringLiteral("delta"), -0.0},
        {QStringLiteral("kind"), QStringLiteral("generation")},
        {QStringLiteral("created_at"), QStringLiteral("2026-11-25T00:00:00Z")},
    };
    model.setLedger(QJsonArray{
        entry(0.0, QStringLiteral("2026-11-25T00:00:00Z"), QStringLiteral("purchase")),
        negativeZero,
    });
    QCOMPARE(model.ledgerCount(), 2);          // kept in the ledger view
    QCOMPARE(model.spendEntryCount(), 0);      // but never counted as spend
    QCOMPARE(model.purchaseEntryCount(), 0);   // nor as purchases
    QCOMPARE(model.totalCreditsAdded(), 0.0);
    QCOMPARE(model.chartData().size(), 0);     // and not bucketed
}

void UsageModelStage4AuditTest::kind_driven_refund_semantics()
{
    UsageModel model;
    model.setLedger(QJsonArray{
        entry(2.0, QStringLiteral("2026-11-25T00:00:00Z"), QStringLiteral("TOP_UP_REFUND")),
        entry(-3.0, QStringLiteral("2026-11-25T01:00:00Z"), QStringLiteral("purchase")), // negative delta: spend
        entry(4.0, QStringLiteral("2026-11-25T02:00:00Z"), QStringLiteral("Refund")),
    });
    QCOMPARE(model.spendEntryCount(), 1);
    QCOMPARE(model.totalSpend(), 3.0);
    QCOMPARE(model.purchaseEntryCount(), 2);
    QCOMPARE(model.totalRefunds(), 6.0);
    QCOMPARE(model.totalPurchases(), 0.0);
    QCOMPARE(model.totalCreditsAdded(), 6.0);
    QCOMPARE(model.netCredits(), 3.0);
}

void UsageModelStage4AuditTest::attribution_sources_conflicts_and_reserved_ids()
{
    const QString at = QStringLiteral("2026-11-25T00:00:00Z");
    // Metadata-only, note JSON, note text, ref_id text, and camelCase key are all verifiable.
    QJsonObject metadataOnly{
        {QStringLiteral("delta"), -1.0}, {QStringLiteral("created_at"), at},
        {QStringLiteral("metadata"), QJsonObject{{QStringLiteral("model_id"), QStringLiteral("lucy")}}},
    };
    QVERIFY(UsageModel::parseEntry(metadataOnly)->modelId == QStringLiteral("lucy"));
    QJsonObject noteJson{
        {QStringLiteral("delta"), -1.0}, {QStringLiteral("created_at"), at},
        {QStringLiteral("note"), QStringLiteral("{\"model\": \"lucy\"}")},
    };
    QVERIFY(UsageModel::parseEntry(noteJson)->modelId == QStringLiteral("lucy"));
    QJsonObject refText{
        {QStringLiteral("delta"), -1.0}, {QStringLiteral("created_at"), at},
        {QStringLiteral("ref_id"), QStringLiteral("session api_key_id: key-9")},
    };
    QVERIFY(UsageModel::parseEntry(refText)->apiKeyId == QStringLiteral("key-9"));
    QJsonObject camelKey{
        {QStringLiteral("delta"), -1.0}, {QStringLiteral("created_at"), at},
        {QStringLiteral("apiKeyId"), QStringLiteral("key-1")},
    };
    QVERIFY(UsageModel::parseEntry(camelKey)->apiKeyId == QStringLiteral("key-1"));
    // Conflicting evidence is never fabricated into an attribution.
    QJsonObject conflict{
        {QStringLiteral("delta"), -1.0}, {QStringLiteral("created_at"), at},
        {QStringLiteral("model"), QStringLiteral("a")},
        {QStringLiteral("note"), QStringLiteral("model=b")},
    };
    QVERIFY(UsageModel::parseEntry(conflict)->modelId.isEmpty());
    // Reserved chart keys and invalid identifiers are refused.
    QJsonObject reserved{
        {QStringLiteral("delta"), -1.0}, {QStringLiteral("created_at"), at},
        {QStringLiteral("model"), QStringLiteral("value")},
    };
    QVERIFY(UsageModel::parseEntry(reserved)->modelId.isEmpty());
    QJsonObject invalidChars{
        {QStringLiteral("delta"), -1.0}, {QStringLiteral("created_at"), at},
        {QStringLiteral("model"), QStringLiteral("bad model!")},
    };
    QVERIFY(UsageModel::parseEntry(invalidChars)->modelId.isEmpty());

    UsageModel model;
    model.setLedger(QJsonArray{
        entry(-1.0, at, QStringLiteral("generation"), QStringLiteral("lucy"), QStringLiteral("key-1")),
        entry(-2.0, QStringLiteral("2026-11-24T00:00:00Z"), QStringLiteral("generation")),
    });
    QCOMPARE(model.models(), QStringList({QStringLiteral("lucy")}));
    QCOMPARE(model.apiKeys(), QStringList({QStringLiteral("key-1")}));
    QVERIFY(model.hasPartialModelAttribution());
    QVERIFY(model.hasPartialKeyAttribution());
    QVERIFY(model.filterLimitation().contains(QStringLiteral("Some spend")));
    QVERIFY(model.canFilterByModel());
    QVERIFY(model.canFilterByKey());
}

void UsageModelStage4AuditTest::loading_error_and_stale_boundary_inputs()
{
    // The service layer (ApiClient generations, BillingModel result guards,
    // and the main.cpp ok-only wiring) ensures stale or cancelled responses
    // never reach the model. The model-side boundary contract is: failed or
    // unrecognized loads clear the ledger and report failure; successful
    // loads replace it. These tests pin that boundary.
    UsageModel model;
    QSignalSpy ledgerSpy(&model, &UsageModel::ledgerChanged);
    QSignalSpy usageSpy(&model, &UsageModel::usageChanged);

    model.setLedger(fixtureEntries());
    QCOMPARE(model.ledgerCount(), 5);
    QCOMPARE(ledgerSpy.count(), 1);
    QCOMPARE(usageSpy.count(), 1);

    // Malformed JSON: rejected and cleared.
    QVERIFY(!model.setLedgerJson(QByteArrayLiteral("{not json")));
    QCOMPARE(model.ledgerCount(), 0);
    // Valid JSON array: accepted.
    const QByteArray valid = QJsonDocument(fixtureEntries()).toJson();
    QVERIFY(model.setLedgerJson(valid));
    QCOMPARE(model.ledgerCount(), 5);
    // Unrecognized shapes: rejected and cleared.
    QVERIFY(!model.setLedgerData(QVariant()));
    QCOMPARE(model.ledgerCount(), 0);
    QVERIFY(!model.setLedgerData(QVariantMap{{QStringLiteral("unexpected"), 1}}));
    QCOMPARE(model.ledgerCount(), 0);
    // Accepted shapes: QVariantList, QJsonDocument array, wrapper maps.
    QVERIFY(model.setLedgerData(QVariant(fixtureEntries().toVariantList())));
    QCOMPARE(model.ledgerCount(), 5);
    QVERIFY(model.setLedgerData(QVariant::fromValue(QJsonDocument(fixtureEntries()))));
    QCOMPARE(model.ledgerCount(), 5);
    QVERIFY(model.setLedgerData(QVariantMap{{QStringLiteral("entries"), fixtureEntries().toVariantList()}}));
    QCOMPARE(model.ledgerCount(), 5);
    QVERIFY(model.setLedgerData(QVariantMap{{QStringLiteral("data"),
        QVariant(QVariantList{QVariantMap{{QStringLiteral("delta"), -1.0},
            {QStringLiteral("created_at"), QStringLiteral("2026-11-25T00:00:00Z")}}})}}));
    QCOMPARE(model.ledgerCount(), 1);
    // JSON object wrapper with a "ledger" key.
    QVERIFY(model.setLedgerJson(QJsonDocument(QJsonObject{
        {QStringLiteral("ledger"), fixtureEntries()}}).toJson()));
    QCOMPARE(model.ledgerCount(), 5);
    // Every load attempt emitted exactly one ledgerChanged + usageChanged pair.
    QCOMPARE(ledgerSpy.count(), 10);
    QCOMPARE(usageSpy.count(), 10);
    model.clear();
    QCOMPARE(model.ledgerCount(), 0);
    QCOMPARE(ledgerSpy.count(), 11);
    QCOMPARE(usageSpy.count(), 11);
}

void UsageModelStage4AuditTest::refresh_replaces_instead_of_merging()
{
    // A refresh delivers a whole new latest-50 snapshot; the model replaces,
    // never merges, so totals reflect exactly the newest payload.
    UsageModel model;
    model.setLedger(QJsonArray{entry(-5.0, QStringLiteral("2026-11-25T00:00:00Z"), QStringLiteral("generation"))});
    QCOMPARE(model.totalSpend(), 5.0);
    model.setLedger(QJsonArray{entry(-1.5, QStringLiteral("2026-11-26T00:00:00Z"), QStringLiteral("generation")),
                               entry(10.0, QStringLiteral("2026-11-26T01:00:00Z"), QStringLiteral("purchase"))});
    QCOMPARE(model.ledgerCount(), 2);
    QCOMPARE(model.totalSpend(), 1.5);
    QCOMPARE(model.totalPurchases(), 10.0);
    QCOMPARE(model.netCredits(), 8.5);
}

void UsageModelStage4AuditTest::filter_reset_when_a_new_ledger_drops_attribution()
{
    UsageModel model;
    model.setLedger(QJsonArray{
        entry(-1.0, QStringLiteral("2026-11-25T00:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy"), QStringLiteral("k1")),
    });
    model.setModelFilter(QStringLiteral("lucy"));
    model.setApiKeyFilter(QStringLiteral("k1"));
    QCOMPARE(model.modelFilter(), QStringLiteral("lucy"));
    QCOMPARE(model.apiKeyFilter(), QStringLiteral("k1"));
    QCOMPARE(model.totalSpend(), 1.0);

    QSignalSpy modelSpy(&model, &UsageModel::modelFilterChanged);
    QSignalSpy keySpy(&model, &UsageModel::apiKeyFilterChanged);
    model.setLedger(QJsonArray{
        entry(-5.0, QStringLiteral("2026-11-26T00:00:00Z"), QStringLiteral("generation"), QStringLiteral("other"), QStringLiteral("k2")),
    });
    QCOMPARE(model.modelFilter(), QStringLiteral("all"));
    QCOMPARE(model.apiKeyFilter(), QStringLiteral("all"));
    QCOMPARE(model.totalSpend(), 5.0);
    QCOMPARE(model.models(), QStringList({QStringLiteral("other")}));
    QCOMPARE(model.apiKeys(), QStringList({QStringLiteral("k2")}));
    QCOMPARE(modelSpy.count(), 1);
    QCOMPARE(keySpy.count(), 1);

    // Unknown filter values fall back to "all" and never stick.
    model.setModelFilter(QStringLiteral("not-a-model"));
    QCOMPARE(model.modelFilter(), QStringLiteral("all"));
    model.setApiKeyFilter(QStringLiteral("not-a-key"));
    QCOMPARE(model.apiKeyFilter(), QStringLiteral("all"));
    // Empty and case-insensitive "all" normalize to the sentinel.
    model.setModelFilter(QStringLiteral("  "));
    QCOMPARE(model.modelFilter(), QStringLiteral("all"));
    model.setApiKeyFilter(QStringLiteral("ALL"));
    QCOMPARE(model.apiKeyFilter(), QStringLiteral("all"));
}

void UsageModelStage4AuditTest::qml_chart_data_and_series_compatibility()
{
    // UsageChart.qml (post Stage 3) reads rows by series.dataKey (falling back
    // to id, then row.value/row.spend) and special-cases a series with
    // id "unattributed" + name "Unattributed". UsagePage.qml binds chartData,
    // chartSeries, stacked, groupBy, models, apiKeys, apiKeyOptions.
    UsageModel model;
    model.setLedger(QJsonArray{
        entry(-2.0, QStringLiteral("2026-11-25T12:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy"), QStringLiteral("key-1")),
        entry(-3.0, QStringLiteral("2026-11-25T13:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy-restyle-2"), QStringLiteral("key-2")),
        entry(-1.0, QStringLiteral("2026-11-25T14:00:00Z"), QStringLiteral("generation")),
        entry(5.0, QStringLiteral("2026-11-26T12:00:00Z"), QStringLiteral("purchase")),
    });
    QVERIFY(model.stacked());
    QCOMPARE(model.chartSeries().size(), 3); // two models + unattributed

    QStringList dataKeys;
    for (const QVariant &series : model.chartSeries()) {
        const QVariantMap descriptor = series.toMap();
        for (const QString &key : {QStringLiteral("id"), QStringLiteral("name"),
                                   QStringLiteral("label"), QStringLiteral("dataKey"),
                                   QStringLiteral("color")})
            QVERIFY2(descriptor.contains(key), qPrintable(key));
        QVERIFY(descriptor.contains(QStringLiteral("stackId")));
        dataKeys.append(descriptor.value(QStringLiteral("dataKey")).toString());
    }
    QVERIFY(dataKeys.contains(QStringLiteral("lucy")));
    QVERIFY(dataKeys.contains(QStringLiteral("lucy-restyle-2")));
    QVERIFY(dataKeys.contains(QStringLiteral("unattributed")));
    const QVariantMap unattributed = model.chartSeries().last().toMap();
    QCOMPARE(unattributed.value(QStringLiteral("id")).toString(), QStringLiteral("unattributed"));
    QCOMPARE(unattributed.value(QStringLiteral("name")).toString(), QStringLiteral("Unattributed"));

    QCOMPARE(model.chartData().size(), 2); // 2026-11-25 and 2026-11-26
    for (const QVariant &row : model.chartData()) {
        const QVariantMap map = row.toMap();
        for (const QString &key : {QStringLiteral("label"), QStringLiteral("value"),
                                   QStringLiteral("spend"), QStringLiteral("purchases"),
                                   QStringLiteral("refunds"), QStringLiteral("creditsAdded"),
                                   QStringLiteral("periodStart"), QStringLiteral("bucketStart"),
                                   QStringLiteral("entryCount")})
            QVERIFY2(map.contains(key), qPrintable(key));
        for (const QString &dataKey : dataKeys)
            QVERIFY2(map.contains(dataKey), qPrintable(dataKey));
        QCOMPARE(map.value(QStringLiteral("value")).toDouble(), map.value(QStringLiteral("spend")).toDouble());
    }
    // Stacked series values sum to the bucket total.
    const QVariantMap first = model.chartData().first().toMap();
    double stackedSum = 0.0;
    for (const QString &dataKey : dataKeys)
        stackedSum += first.value(dataKey).toDouble();
    QVERIFY(qAbs(stackedSum - first.value(QStringLiteral("value")).toDouble()) < 1e-12);
    QCOMPARE(first.value(QStringLiteral("value")).toDouble(), 6.0);

    // apiKeyOptions expose id/name pairs for the QML combo model.
    QCOMPARE(model.apiKeyOptions().size(), 2);
    for (const QVariant &option : model.apiKeyOptions()) {
        QVERIFY(option.toMap().contains(QStringLiteral("id")));
        QVERIFY(option.toMap().contains(QStringLiteral("name")));
    }

    // Non-stacked (single model) and empty shapes stay compatible with the
    // UsageChart effectiveSeries fallback [{ id: "value", dataKey: "value" }].
    UsageModel single;
    single.setLedger(QJsonArray{entry(-2.0, QStringLiteral("2026-11-25T12:00:00Z"), QStringLiteral("generation"), QStringLiteral("lucy"))});
    QVERIFY(!single.stacked());
    QCOMPARE(single.chartSeries().size(), 1);
    const QVariantMap valueSeries = single.chartSeries().first().toMap();
    QCOMPARE(valueSeries.value(QStringLiteral("id")).toString(), QStringLiteral("value"));
    QCOMPARE(valueSeries.value(QStringLiteral("dataKey")).toString(), QStringLiteral("value"));
    QVERIFY(!valueSeries.contains(QStringLiteral("stackId")));
    QVERIFY(single.chartData().first().toMap().contains(QStringLiteral("value")));

    UsageModel empty;
    QCOMPARE(empty.chartData().size(), 0);
    QCOMPARE(empty.chartSeries().size(), 0); // QML falls back to the value series
    QCOMPARE(empty.ledgerCount(), 0);
}

int main(int argc, char *argv[])
{
    QCoreApplication app(argc, argv);
    int status = 0;
    {
        UsageModelIntegrationTest original;
        status |= QTest::qExec(&original, argc, argv);
    }
    {
        UsageModelStage4AuditTest audit;
        status |= QTest::qExec(&audit, argc, argv);
    }
    return status;
}
#include "usage_model_integration.moc"
