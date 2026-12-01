pragma Singleton
import QtQuick

QtObject {
    property string groupBy: "day"
    property string modelFilter: "all"
    property string apiKeyFilter: "all"
    property int ledgerCount: 2
    property int count: ledgerCount
    property var ledgerEntries: []
    property var spendEntries: []
    property var purchaseEntries: []
    property var chartData: [
        { periodStart: "2026-01-01", label: "Jan 1", value: 3.5, purchases: 25, refunds: 0 },
        { periodStart: "2026-01-02", label: "Jan 2", value: 4, purchases: 0, refunds: 0 }
    ]
    property var modelSeries: []
    property var chartSeries: []
    property var apiKeyOptions: [{ value: "key-1", label: "Main key" }]
    property var models: ["lucy", "lucy-restyle-2"]
    property var apiKeys: ["key-1"]
    property real totalSpend: 7.5
    property real totalPurchases: 25
    property real totalRefunds: 0
    property real totalCreditsAdded: 25
    property real netCredits: 17.5
    property int spendEntryCount: 2
    property int purchaseEntryCount: 1
    property bool stacked: false
    property bool canFilterByModel: true
    property bool canFilterByKey: true
    property bool hasPartialModelAttribution: false
    property bool hasPartialKeyAttribution: false
    property string modelFilterUnavailableReason: ""
    property string keyFilterUnavailableReason: ""
    property string filterLimitation: ""

    signal ledgerChanged()
    signal usageChanged()

    function setGroupBy(value) {
        const normalized = String(value)
        if (normalized !== "day" && normalized !== "week" && normalized !== "month")
            return
        groupBy = normalized
        groupByChanged()
        usageChanged()
    }

    function setModelFilter(value) {
        const normalized = String(value)
        modelFilter = normalized === "all" || models.indexOf(normalized) >= 0 ? normalized : "all"
        modelFilterChanged()
        usageChanged()
    }

    function setApiKeyFilter(value) {
        const normalized = String(value)
        apiKeyFilter = normalized === "all" || apiKeys.indexOf(normalized) >= 0 ? normalized : "all"
        apiKeyFilterChanged()
        usageChanged()
    }

    function setLedger(entries) {
        ledgerEntries = entries
        ledgerCount = entries.length
        ledgerChanged()
        usageChanged()
    }

    function setLedgerData(entries) {
        setLedger(entries)
        return true
    }

    function clear() {
        ledgerEntries = []
        spendEntries = []
        purchaseEntries = []
        chartData = []
        modelSeries = []
        chartSeries = []
        ledgerCount = 0
        spendEntryCount = 0
        purchaseEntryCount = 0
        totalSpend = 0
        totalPurchases = 0
        totalRefunds = 0
        totalCreditsAdded = 0
        netCredits = 0
        ledgerChanged()
        usageChanged()
    }
}
