#pragma once

#include <QObject>

// Deterministic integration tests for the UsageModel credit-ledger service.
//
// Coverage contract (docs/API_MAPPING.md, "Credits, plans, and billing"):
//  - GET /credits/ledger supplies the latest 50 entries with delta,
//    balance_after, kind, ref_id, note, created_at; the model must keep the
//    latest 50 valid entries.
//  - Negative deltas are consumed credits (spend); positive deltas are
//    purchases/bonuses (refunds when kind says so); zero deltas are ignored.
//  - Timestamps (normalized to UTC) determine day/week/month buckets.
//  - Model/API-key filters exist only with verifiable attribution in
//    note/ref_id/metadata; nothing is ever fabricated.
//  - The QML-facing property/slot surface must stay stable.
//
// All fixtures use fixed UTC instants so results do not depend on the
// machine clock or local timezone.
class UsageModelIntegrationTest : public QObject
{
    Q_OBJECT

private slots:
    void latest_50_entries_are_kept_newest_first();
    void spend_purchase_refund_and_zero_semantics();
    void day_week_month_buckets_in_utc();
    void verified_attribution_and_filters();
    void partial_and_conflicting_attribution();
    void group_by_chart_and_signal_contract();
};
