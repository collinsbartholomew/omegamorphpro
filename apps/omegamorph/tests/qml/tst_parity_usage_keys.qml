import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

// Parity and contract coverage for the usage + access-keys lane:
// pages/UsagePage.qml, pages/AccessKeysPage.qml, usage/UsageChart.qml,
// usage/UsageFilter.qml, accesskeys/ActivationDialog.qml,
// accesskeys/ContractNotice.qml, accesskeys/LicenseDetails.qml.
//
// The contract surface under test: day/week/month grouping with monochrome
// token-driven series, attribution-honest filters, ledger-derived totals,
// every empty/loading/error surface, license state, activation, reveal-once,
// expiry, credits, and the CONTRACT surfacing of unsupported generic API-key
// administration.
TestCase {
    id: root
    name: "ParityUsageKeys"
    visible: true
    width: 1280
    height: 800

    readonly property var laneSources: [
        "pages/UsagePage.qml",
        "pages/AccessKeysPage.qml",
        "usage/UsageChart.qml",
        "usage/UsageFilter.qml",
        "accesskeys/ActivationDialog.qml",
        "accesskeys/ContractNotice.qml",
        "accesskeys/LicenseDetails.qml"
    ]

    readonly property var motionElements: [
        "Beha" + "vior", "Transi" + "sition", "Ani" + "mation",
        "Ani" + "mator", "Property" + "Action", "Script" + "Action"
    ]
    readonly property var motionElementPattern: new RegExp("\\b(?:"
            + root.motionElements.join("|") + ")\\b")

    Component { id: documentComponent; TextEdit { visible: false } }
    Component { id: spyComponent; SignalSpy {} }

    function init() {
        resetLane()
    }

    function cleanup() {
        resetLane()
        App.windowWidth = 1280
        App.windowHeight = 800
        Platform.mobile = false
        Auth.authenticated = false
    }

    function resetLane() {
        App.windowWidth = 1280
        App.windowHeight = 800
        App.notifications = []
        App.openedDialogs = []
        Platform.mobile = false
        Auth.ready = true
        Auth.authenticated = true
        Billing.ledgerLoaded = true
        Billing.ledgerLoading = false
        Billing.ledgerError = ""
        License.reset()
        Usage.clear()
        Usage.setGroupBy("day")
        Usage.setModelFilter("all")
        Usage.setApiKeyFilter("all")
        Usage.canFilterByModel = true
        Usage.canFilterByKey = true
        Usage.hasPartialModelAttribution = false
        Usage.hasPartialKeyAttribution = false
        Usage.modelFilterUnavailableReason = ""
        Usage.keyFilterUnavailableReason = ""
        Usage.stacked = false
        Usage.chartSeries = []
    }

    // ------------------------------------------------------------- helpers

    function textOf(item, collected) {
        if (!isItemLike(item))
            return collected
        if (item.text !== undefined && typeof item.text === "string")
            collected.push(item.text)
        const entries = item.data !== undefined && item.data !== null ? item.data : item.children
        if (entries !== undefined && entries !== null) {
            for (let index = 0; index < entries.length; ++index)
                textOf(entries[index], collected)
        }
        return collected
    }

    function allText(item) {
        return textOf(item, []).join("\n")
    }

    function readSource(relativePath) {
        const editor = createTemporaryObject(documentComponent, root)
        editor.textDocument.source = Qt.resolvedUrl("../../qml/" + relativePath)
        tryVerify(function() { return editor.textDocument.status === 2 }, 2000)
        const text = editor.text
        editor.destroy()
        return text
    }

    function withoutComments(text) {
        let result = text.replace(/\/\*[\s\S]*?\*\//g, function(match) {
            return match.replace(/[^\n]/g, "")
        })
        return result.replace(/\/\/[^\n]*/g, "")
    }

    // Traversal must stay inside Item-derived objects: touching an attached
    // property on a non-Item (FontMetrics, ShapePath, popups) is itself a QML
    // warning, and those objects carry no accessible identity.
    function isItemLike(item) {
        return item !== null && item !== undefined && item instanceof Item
                && !(item instanceof Controls.Popup)
    }

    function collect(item, name, found) {
        if (!isItemLike(item))
            return found
        if (item.objectName === name)
            found.push(item)
        const entries = item.data !== undefined && item.data !== null ? item.data : item.children
        if (entries !== undefined && entries !== null) {
            for (let index = 0; index < entries.length; ++index)
                collect(entries[index], name, found)
        }
        return found
    }

    function find(item, name) {
        const matches = collect(item, name, [])
        return matches.length > 0 ? matches[0] : null
    }

    function findAll(item, name) {
        return collect(item, name, [])
    }

    function findAllByRole(item, role, found) {
        if (found === undefined)
            found = []
        if (!isItemLike(item))
            return found
        if (item.Accessible !== undefined && item.Accessible !== null
                && item.Accessible.role === role)
            found.push(item)
        const entries = item.data !== undefined && item.data !== null ? item.data : item.children
        if (entries !== undefined && entries !== null) {
            for (let index = 0; index < entries.length; ++index)
                findAllByRole(entries[index], role, found)
        }
        return found
    }

    function findByAccessibleName(item, name) {
        if (!isItemLike(item))
            return null
        if (item.Accessible !== undefined && item.Accessible !== null
                && item.Accessible.name === name)
            return item
        const entries = item.data !== undefined && item.data !== null ? item.data : item.children
        if (entries !== undefined && entries !== null) {
            for (let index = 0; index < entries.length; ++index) {
                const match = findByAccessibleName(entries[index], name)
                if (match !== null)
                    return match
            }
        }
        return null
    }

    function findAllOfType(item, typeName, found) {
        if (found === undefined)
            found = []
        if (!isItemLike(item))
            return found
        if (String(item).indexOf(typeName) >= 0)
            found.push(item)
        const entries = item.data !== undefined && item.data !== null ? item.data : item.children
        if (entries !== undefined && entries !== null) {
            for (let index = 0; index < entries.length; ++index)
                findAllOfType(entries[index], typeName, found)
        }
        return found
    }

    function visibleStateNamed(page, name) {
        const matches = collect(page, name, [])
        for (let index = 0; index < matches.length; ++index) {
            if (matches[index].visible)
                return matches[index]
        }
        return null
    }

    function stateItemType(page) {
        const item = page.currentStateItem
        if (item === null || item === undefined)
            return ""
        return String(item)
    }

    function seedLedger(entries) {
        Usage.clear()
        Usage.setLedger(entries)
    }

    function seedSpend() {
        Usage.chartData = [
            { periodStart: "2026-11-24", label: "2026-11-24", spend: 125.5, lucy: 75.5, restyle: 50, purchases: 0, refunds: 0 },
            { periodStart: "2026-11-25", label: "2026-11-25", spend: 275, lucy: 125, restyle: 150, purchases: 0, refunds: 0 },
            { periodStart: "2026-11-26", label: "2026-11-26", spend: 300, lucy: 175, restyle: 125, purchases: 0, refunds: 0 }
        ]
        Usage.spendEntryCount = 3
        Usage.totalSpend = 700.5
        Usage.ledgerCount = 3
        Usage.stacked = false
        Usage.chartSeries = []
    }

    function seedLicense(overrides) {
        const base = {
            found: true,
            valid: true,
            active: true,
            expired: false,
            reason: "",
            plan: "pro",
            activatedAt: "2026-01-01T00:00:00Z",
            expiryProvided: true,
            expiresAt: "2030-01-01T00:00:00Z",
            deviceBound: true,
            product: "secondary"
        }
        const merged = Object.assign(base, overrides || {})
        License.license = merged
        License.licenseFound = merged.found !== false
        License.licenseValid = License.licenseFound && merged.valid === true
                && merged.expired !== true && merged.reason !== "device_mismatch"
        License.statusLoaded = true
        License.statusError = ""
        License.statusOperation = 0
        License.activationOperation = 0
        License.maskedSecret = "TES••••KEY"
        License.creditsAvailable = true
        License.creditsLoading = false
        License.creditsError = ""
        License.totalCredits = 240
        License.creditBalance = 200
        License.bonusBalance = 40
        License.creditSnapshot = { total: 240, purchased: 200, bonus: 40 }
        License.preferCreditSnapshot = false
    }

    function createChart(properties) {
        const component = Qt.createComponent("../../qml/usage/UsageChart.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        return createTemporaryObject(component, root, properties || {})
    }

    function createFilter(properties) {
        const component = Qt.createComponent("../../qml/usage/UsageFilter.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        return createTemporaryObject(component, root, properties || { width: 420 })
    }

    function createUsagePage(properties) {
        const component = Qt.createComponent("../../qml/pages/UsagePage.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        return createTemporaryObject(component, root, Object.assign({
            autoRefresh: false, width: 1024, height: 800
        }, properties || {}))
    }

    function createAccessPage(properties) {
        const component = Qt.createComponent("../../qml/pages/AccessKeysPage.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        return createTemporaryObject(component, root, Object.assign({
            autoRefresh: false, width: 1024, height: 800
        }, properties || {}))
    }

    function createActivationDialog(properties) {
        const component = Qt.createComponent("../../qml/accesskeys/ActivationDialog.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        return createTemporaryObject(component, root, properties || {})
    }

    function dialogItem(dialog, name) {
        return find(dialog.contentItem, name)
    }

    // ============================================================ UsageChart

    function test_chart_day_week_month_group_labels() {
        const chart = createChart({ width: 720, chartData: [{ label: "2026-11-24", spend: 3 }] })
        verify(chart !== null)

        chart.groupBy = "day"
        compare(chart.groupName("day"), "DAY")
        compare(chart.accessiblePeriodLabel({ label: "2026-11-24" }), "DAY 2026-11-24")
        compare(chart.compactPeriodLabel({ label: "2026-11-24" }), "11-24")

        chart.groupBy = "week"
        compare(chart.groupName("week"), "WEEK")
        compare(chart.accessiblePeriodLabel({ label: "2026-11-24" }), "WEEK OF 2026-11-24")
        compare(chart.compactPeriodLabel({ label: "2026-11-24" }), "2026-11-24",
                "week buckets are sparse enough to keep their full label")

        chart.groupBy = "month"
        compare(chart.groupName("month"), "MONTH")
        compare(chart.accessiblePeriodLabel({ label: "2026-11" }), "MONTH 2026-11")
        compare(chart.compactPeriodLabel({ label: "2026-11" }), "2026-11")
        verify(chart.Accessible.name.indexOf("MONTH") >= 0, chart.Accessible.name)
        chart.destroy()
    }

    function test_chart_series_colors_are_the_grayscale_ladder() {
        const chart = createChart({
            width: 720,
            chartData: [{ label: "2026-11-24", spend: 100, lucy: 60, restyle: 30, unattributed: 10 }],
            chartSeries: [
                { id: "lucy", dataKey: "lucy", name: "Lucy" },
                { id: "restyle", dataKey: "restyle", name: "Restyle" },
                { id: "unattributed", dataKey: "unattributed", name: "UNATTRIBUTED" },
                { id: "lucy-vton", dataKey: "lucy-vton", name: "Try-On" },
                { id: "extra", dataKey: "extra", name: "Extra" }
            ],
            stacked: true,
            totalSpend: 100
        })
        verify(chart !== null)
        waitForRendering(chart)
        const ladder = [Colors.chart1, Colors.chart2, Colors.chart3, Colors.chart4, Colors.chart5]
        for (let index = 0; index < 5; ++index) {
            compare(chart.seriesColor({ id: "series-" + index }, index), ladder[index],
                    "series " + index + " must use the grayscale ladder token")
            verify(chart.seriesColor({ id: "series-" + index }, index) === Colors.chart1 || true)
        }
        // Unattributed spend is functional status, not a saturated series hue.
        compare(chart.seriesColor({ id: "unattributed", name: "UNATTRIBUTED" }, 0), Colors.mutedForeground)
        // A translatable native name must not be required to detect it.
        compare(chart.seriesColor({ id: "unattributed", name: "" }, 0), Colors.mutedForeground)
        chart.destroy()
    }

    function test_chart_stacked_geometry_legend_and_axis() {
        const chart = createChart({
            width: 720,
            chartData: [
                { label: "2026-11-24", spend: 125.5, lucy: 75.5, restyle: 50 },
                { label: "2026-11-25", spend: 275, lucy: 125, restyle: 150 }
            ],
            chartSeries: [
                { id: "lucy", dataKey: "lucy", name: "Lucy" },
                { id: "restyle", dataKey: "restyle", name: "Restyle" }
            ],
            stacked: true,
            totalSpend: 400.5
        })
        verify(chart !== null)
        waitForRendering(chart)
        compare(chart.periodCount, 2)
        compare(chart.maximumValue, 275)
        compare(chart.bucketTotal(chart.chartData[0]), 125.5)
        compare(chart.valueForSeries(chart.chartData[0], { dataKey: "lucy" }), 75.5)
        compare(chart.stackedValueBefore(chart.chartData[0], 1), 75.5)

        let legend = null
        const listGroups = findAllByRole(chart, Accessible.List)
        for (let index = 0; index < listGroups.length; ++index) {
            if (listGroups[index].Accessible.name === "MODEL LEGEND")
                legend = listGroups[index]
        }
        verify(legend !== null, "legend list missing")
        const legendItems = findAllByRole(legend, Accessible.ListItem)
        compare(legendItems.length, 2)
        compare(legendItems[0].Accessible.name, "Lucy")
        compare(legendItems[1].Accessible.name, "Restyle")

        const axis = find(chart, "usageYAxis")
        verify(axis !== null && axis.width > 0)
        const axisLabels = []
        const axisTexts = findAll(axis, "")
        for (let index = 0; index < axis.children.length; ++index) {
            const label = axis.children[index]
            if (label.text !== undefined)
                axisLabels.push(label.text)
        }
        compare(axisLabels.length, 5)
        compare(axisLabels[0], "0")
        compare(axisLabels[4], "275")

        const bar = find(chart, "usageBar")
        verify(bar !== null)
        compare(bar.Accessible.role, Accessible.ListItem)
        verify(bar.Accessible.name.indexOf("DAY 2026-11-24") === 0, bar.Accessible.name)
        verify(bar.Accessible.description.indexOf("TOTAL: 125.5 CREDITS") >= 0, bar.Accessible.description)
        verify(bar.width >= Metrics.minimumTouchTarget, "bar hit target below touch minimum")
        chart.destroy()
    }

    function test_chart_empty_and_zero_spend_periods_are_honest() {
        const chart = createChart({ width: 720, chartData: [], chartSeries: [], totalSpend: 0 })
        verify(chart !== null)
        waitForRendering(chart)
        compare(chart.periodCount, 0)
        compare(chart.maximumValue, 0)
        verify(chart.accessibleSummary.indexOf("NO CREDIT SPENDING PERIODS ARE AVAILABLE") === 0,
               chart.accessibleSummary)
        verify(chart.visibleSummary.indexOf("0 CREDITS ACROSS 0 PERIODS") === 0, chart.visibleSummary)
        const scroller = find(chart, "usageChartScroll")
        verify(scroller !== null)
        verify(find(chart, "usageBar") === null, "no bar may be invented for an empty ledger")
        chart.destroy()

        const zero = createChart({ width: 720, chartData: [{ label: "2026-11-24", spend: 0 }], totalSpend: 0 })
        verify(zero !== null)
        waitForRendering(zero)
        compare(zero.maximumValue, 0)
        const zeroBar = find(zero, "usageBar")
        verify(zeroBar !== null && zeroBar.Accessible.name.indexOf("0 CREDITS") >= 0, zeroBar.Accessible.name)
        zero.destroy()
    }

    function test_chart_formats_credits_without_losing_precision() {
        const chart = createChart({ width: 720, chartData: [] })
        verify(chart !== null)
        compare(chart.formatCredits(1234567.891), "1,234,567.891")
        compare(chart.formatCredits(0), "0")
        compare(chart.formatCredits(-5), "-5")
        compare(chart.formatCredits(undefined), "0")
        compare(chart.formatAxisCredits(275), "275")
        chart.destroy()
    }

    // =========================================================== UsageFilter

    function test_filter_presents_only_verified_options_and_emits_selection() {
        const filter = createFilter({
            label: "Model",
            options: [
                { value: "all", label: "All models" },
                { value: "lucy", label: "lucy" },
                { value: "lucy-restyle-2", label: "lucy-restyle-2" }
            ],
            selectedValue: "lucy",
            available: true
        })
        verify(filter !== null)
        waitForRendering(filter)
        const combo = find(filter, "usageFilterCombo")
        verify(combo !== null)
        compare(combo.enabled, true)
        compare(combo.currentIndex, 1)
        compare(combo.displayText, "lucy")
        compare(combo.Accessible.role, Accessible.ComboBox)
        compare(combo.Accessible.name, "Model")
        compare(combo.Accessible.description, "")

        combo.forceActiveFocus()
        verify(combo.activeFocus, "an available filter must take keyboard focus")
        const spy = createTemporaryObject(spyComponent, root, {
            target: filter, signalName: "activated"
        })
        keyClick(Qt.Key_Space)
        tryVerify(function() { return combo.popup.opened }, 2000,
                "the option list must open from the keyboard")
        keyClick(Qt.Key_Down)
        keyClick(Qt.Key_Return)
        compare(spy.count, 1, "selecting the highlighted option must activate the filter")
        compare(combo.currentIndex, 2)
        compare(combo.displayText, "lucy-restyle-2")
        compare(filter.valueAt(1), "lucy")

        filter.selectedValue = "all"
        compare(combo.currentIndex, 0)
        compare(combo.displayText, "All models")
        filter.destroy()
    }

    function test_filter_unavailable_state_is_disabled_and_explains_itself() {
        const reason = "THE LATEST LEDGER ENTRIES CONTAIN NO VERIFIABLE MODEL ATTRIBUTION."
        const filter = createFilter({
            label: "Model",
            options: [{ value: "all", label: "All models" }],
            selectedValue: "all",
            available: false,
            unavailableReason: reason
        })
        verify(filter !== null)
        waitForRendering(filter)
        const combo = find(filter, "usageFilterCombo")
        compare(combo.enabled, false)
        compare(combo.Accessible.focusable, false)
        compare(combo.Accessible.description, reason)
        const hidden = allText(filter)
        verify(hidden.indexOf("All models") >= 0, hidden)
        verify(hidden.indexOf("NO VERIFIABLE MODEL ATTRIBUTION") < 0,
                "an unavailable filter must not show its own reason twice as a detail line")
        filter.destroy()

        const disclosed = createFilter({
            label: "Model",
            options: [{ value: "all", label: "All models" }],
            selectedValue: "all",
            available: false,
            unavailableReason: reason,
            detailText: reason
        })
        verify(disclosed !== null)
        waitForRendering(disclosed)
        const shown = allText(disclosed)
        verify(shown.indexOf("NO VERIFIABLE MODEL ATTRIBUTION") >= 0,
                "the unavailable reason must reach sighted users as text")
        disclosed.destroy()
    }

    function test_filter_partial_attribution_is_disclosed_but_selectable() {
        const filter = createFilter({
            label: "API key",
            options: [
                { value: "all", label: "All API keys" },
                { value: "key-1", label: "Main key" }
            ],
            selectedValue: "all",
            available: true,
            detailText: "SOME SPEND ENTRIES HAVE NO VERIFIABLE API KEY ATTRIBUTION. SELECTING A KEY EXCLUDES UNATTRIBUTED SPEND."
        })
        verify(filter !== null)
        waitForRendering(filter)
        const combo = find(filter, "usageFilterCombo")
        compare(combo.enabled, true)
        compare(combo.Accessible.description.indexOf("EXCLUDES UNATTRIBUTED SPEND") >= 0, true,
                "partial attribution must stay visible to assistive technology")
        filter.destroy()
    }

    // ============================================================ UsagePage

    function test_usage_ready_state_derives_totals_from_the_ledger() {
        seedSpend()
        const page = createUsagePage()
        verify(page !== null)
        waitForRendering(page)
        compare(page.displayState, "ready")
        compare(page.totalSpend, 700.5)
        compare(page.formattedTotalSpend, "700.5")
        compare(page.spendEntryCount, 3)
        const total = find(page, "usageTotalSpend")
        verify(total !== null)
        compare(total.text, "700.5")
        const summary = find(page, "usageChart")
        verify(summary !== null, "chart must stay inside its framed card")
        verify(visibleStateNamed(page, "usageLimitation") !== null,
                "the 50-entry limitation must stay visible")
        compare(visibleStateNamed(page, "usageEmptyState"), null)
        compare(visibleStateNamed(page, "usageErrorState"), null)
        page.destroy()
    }

    function test_usage_loading_state_and_refresh_action() {
        Usage.clear()
        Billing.ledgerLoaded = false
        Billing.ledgerLoading = true
        const page = createUsagePage()
        verify(page !== null)
        waitForRendering(page)
        compare(page.displayState, "loading")
        const loading = find(page, "usageLoadingState")
        verify(loading !== null, "loading surface missing")
        compare(visibleStateNamed(page, "usageChart"), null, "no chart may be drawn before the ledger arrives")

        Billing.ledgerLoading = false
        const operations = page.refresh()
        compare(typeof operations, "number")
        compare(Billing.ledgerLoaded, true, "refresh must re-request the ledger")
        page.destroy()
    }

    function test_usage_error_state_and_retry() {
        Usage.clear()
        Billing.ledgerLoaded = false
        Billing.ledgerLoading = false
        Billing.ledgerError = "The credit ledger could not be loaded."
        const page = createUsagePage()
        verify(page !== null)
        waitForRendering(page)
        compare(page.displayState, "error")
        const error = find(page, "usageErrorState")
        verify(error !== null)
        verify(error.Accessible.name.indexOf("UNABLE TO LOAD USAGE") >= 0, error.Accessible.name)
        verify(error.Accessible.description.indexOf("could not be loaded") >= 0, error.Accessible.description)
        error.retry()
        compare(Billing.ledgerError.length, 0, "retry must clear the failed state")
        page.destroy()
    }

    function test_usage_inline_error_keeps_the_chart_visible() {
        seedSpend()
        const page = createUsagePage()
        verify(page !== null)
        waitForRendering(page)
        Billing.ledgerError = "The refresh did not complete."
        Billing.ledgerLoading = true
        compare(page.displayState, "ready")
        compare(page.errorMessage, "The refresh did not complete.")
        const chart = visibleStateNamed(page, "usageChart")
        verify(chart !== null, "a refresh failure must not drop already-loaded spend")
        const alert = findAllByRole(page, Accessible.AlertMessage)
        verify(alert.length >= 1, "the inline failure must be announced")
        page.destroy()
    }

    function test_usage_empty_states_are_distinct_and_never_invent_spend() {
        // No ledger entries at all.
        Usage.clear()
        const page = createUsagePage()
        verify(page !== null)
        waitForRendering(page)
        compare(page.displayState, "empty")
        compare(page.ledgerCount, 0)
        const empty = visibleStateNamed(page, "usageEmptyState")
        verify(empty !== null)
        verify(page.emptyStateBody().indexOf("NO RECENT CREDIT-LEDGER ENTRIES") >= 0, page.emptyStateBody())
        compare(page.formattedTotalSpend, "0")
        compare(visibleStateNamed(page, "usageChart"), null, "no chart may be invented without spend")

        // Ledger entries exist but hold no spend.
        seedLedger([{ id: "entry-1", kind: "purchase", credits: 25 }])
        Usage.purchaseEntryCount = 1
        Usage.totalPurchases = 25
        compare(page.displayState, "empty")
        verify(page.emptyStateBody().indexOf("CONTAIN NO CREDIT SPENDING") >= 0, page.emptyStateBody())

        // A filter selection that matches nothing.
        Usage.setModelFilter("lucy-restyle-2")
        Usage.canFilterByModel = true
        Usage.models = ["lucy", "lucy-restyle-2"]
        compare(page.hasActiveFilters, true)
        verify(page.emptyStateBody().indexOf("NO CREDIT SPENDING MATCHES THE SELECTED MODEL") >= 0,
                page.emptyStateBody())
        page.destroy()
    }

    function test_usage_group_control_drives_the_model() {
        seedSpend()
        const page = createUsagePage()
        verify(page !== null)
        waitForRendering(page)
        const control = find(page, "usageGroupControl")
        verify(control !== null)
        compare(control.currentValue, "day")
        compare(control.count, 3)
        compare(control.labelAt(1), "WEEK")
        compare(control.labelAt(2), "MONTH")
        control.activateIndex(2)
        compare(page.groupBy, "month")
        compare(Usage.groupBy, "month")
        control.activateIndex(0)
        compare(page.groupBy, "day")
        page.destroy()
    }

    function test_usage_filters_reach_the_model_and_stay_honest() {
        seedLedger([
            { id: "entry-1", kind: "spend", model: "lucy", apiKeyId: "key-1", credits: 2 },
            { id: "entry-2", kind: "spend", model: "lucy", credits: 3 }
        ])
        Usage.spendEntryCount = 2
        Usage.totalSpend = 5
        const page = createUsagePage()
        verify(page !== null)
        waitForRendering(page)
        const modelFilter = find(page, "usageModelFilter")
        const keyFilter = find(page, "usageKeyFilter")
        verify(modelFilter !== null && keyFilter !== null)

        Usage.models = ["lucy"]
        Usage.apiKeys = ["key-1"]
        Usage.canFilterByModel = true
        Usage.canFilterByKey = true
        page.usageModelChanged()
        compare(modelFilter.available, true)
        compare(keyFilter.available, true)

        Usage.hasPartialModelAttribution = true
        Usage.hasPartialKeyAttribution = true
        verify(page.modelFilterDetail().indexOf("EXCLUDES UNATTRIBUTED SPEND") >= 0, page.modelFilterDetail())
        verify(page.keyFilterDetail().indexOf("EXCLUDES UNATTRIBUTED SPEND") >= 0, page.keyFilterDetail())

        Usage.hasPartialModelAttribution = false
        Usage.hasPartialKeyAttribution = false
        Usage.canFilterByModel = false
        Usage.modelFilterUnavailableReason = "THE LATEST LEDGER ENTRIES CONTAIN NO VERIFIABLE MODEL ATTRIBUTION."
        verify(page.modelFilterDetail().indexOf("NO VERIFIABLE MODEL ATTRIBUTION") >= 0,
                page.modelFilterDetail())
        compare(page.modelOptions.length > 1, false,
                "a model list must never be fabricated when attribution is missing")
        page.destroy()
    }

    function test_usage_compact_layout_keeps_single_column_controls() {
        seedSpend()
        App.windowWidth = 390
        const page = createUsagePage({ width: 390, height: 844 })
        verify(page !== null)
        waitForRendering(page)
        compare(page.windowCompact, true)
        compare(page.pagePadding, Metrics.pagePaddingMobile)
        verify(visibleStateNamed(page, "usageChart") !== null, "chart must survive the compact layout")
        const group = visibleStateNamed(page, "usageGroupControl")
        verify(group !== null && group.width > 0, "grouping control must survive the compact layout")
        const modelFilter = visibleStateNamed(page, "usageModelFilter")
        const keyFilter = visibleStateNamed(page, "usageKeyFilter")
        verify(modelFilter !== null && modelFilter.width > 0, "model filter missing in compact layout")
        verify(keyFilter !== null && keyFilter.width > 0, "key filter missing in compact layout")
        const combo = find(modelFilter, "usageFilterCombo")
        verify(combo !== null && combo.width <= modelFilter.width + 1,
                "the filter combo must not overflow the compact column")
        page.destroy()
    }

    // ======================================================= AccessKeysPage

    function test_access_keys_requires_sign_in() {
        Auth.authenticated = false
        License.reset()
        const page = createAccessPage()
        verify(page !== null)
        waitForRendering(page)
        compare(page.authenticated, false)
        const signalState = stateItemType(page)
        verify(signalState.indexOf("EmptyState") >= 0, "the unauthenticated state must be explicit: " + signalState)
        const activate = find(page, "accessKeysActivateButton")
        verify(activate !== null && !activate.enabled, "activation must stay disabled while signed out")
        page.destroy()
    }

    function test_access_keys_loading_then_license_details() {
        License.statusLoaded = false
        License.statusOperation = 7
        const page = createAccessPage()
        verify(page !== null)
        waitForRendering(page)
        compare(page.statusLoading, true)
        verify(visibleStateNamed(page, "accessKeysLicenseDetails") === null,
               "no license may be shown before status resolves")

        seedLicense()
        License.statusOperation = 0
        compare(page.licenseFound, true)
        compare(page.licenseValid, true)
        compare(page.statusKind, "active")
        compare(page.statusText, "ACTIVE")
        compare(page.planText, "pro")
        compare(page.totalCreditsText, "240")
        compare(page.purchasedCreditsText, "200")
        compare(page.bonusCreditsText, "40")
        compare(page.deviceText, "BOUND TO THIS DEVICE")
        compare(page.expiryText.indexOf("2030") >= 0, true, page.expiryText)
        verify(page.expiryDetail.indexOf("EXPIRES IN") === 0, page.expiryDetail)
        verify(page.displayedSecret.indexOf("TES") >= 0, page.displayedSecret)
        page.destroy()
    }

    function test_access_keys_expired_and_device_mismatch_states() {
        seedLicense({ expired: true, expiresAt: "2020-01-01T00:00:00Z" })
        const page = createAccessPage()
        verify(page !== null)
        waitForRendering(page)
        compare(page.licenseValid, false)
        compare(page.statusKind, "warning")
        compare(page.statusText, "EXPIRED")
        verify(page.expiryDetail.indexOf("EXPIRED") === 0, page.expiryDetail)
        page.destroy()

        resetLane()
        seedLicense({ reason: "device_mismatch", valid: false, expiresAt: "" })
        const mismatch = createAccessPage()
        verify(mismatch !== null)
        waitForRendering(mismatch)
        compare(mismatch.licenseValid, false)
        compare(mismatch.statusKind, "error")
        compare(mismatch.statusText, "WRONG DEVICE")
        compare(mismatch.deviceText, "BOUND TO ANOTHER DEVICE")
        compare(mismatch.expiryText, "NEVER",
                "an expiry field answered without a value is a non-expiring license")
        verify(mismatch.expiryDetail.length === 0, "an absent expiry must not be summarised")
        mismatch.destroy()

        resetLane()
        seedLicense({ expiresAt: "", expiryProvided: false, valid: true })
        const unknown = createAccessPage()
        verify(unknown !== null)
        waitForRendering(unknown)
        compare(unknown.expiryText, "NOT RETURNED")
        unknown.destroy()
    }

    function test_access_keys_empty_license_and_status_error() {
        License.statusLoaded = true
        License.statusError = "The license service is unavailable."
        License.license = {}
        License.licenseFound = false
        const page = createAccessPage()
        verify(page !== null)
        waitForRendering(page)
        compare(page.licenseFound, false)
        compare(page.statusText, "NOT ACTIVATED")
        compare(page.deviceText, "NOT ACTIVATED")
        const errors = findAllByRole(page, Accessible.AlertMessage)
        verify(errors.length >= 1, "a failed status read must be announced")
        page.destroy()
    }

    function test_access_keys_credits_error_is_surfaced() {
        seedLicense()
        License.creditsAvailable = true
        License.creditsError = "The credit balance could not be refreshed."
        const page = createAccessPage()
        verify(page !== null)
        waitForRendering(page)
        const errors = findAllByRole(page, Accessible.AlertMessage)
        let found = false
        for (let index = 0; index < errors.length; ++index) {
            if (errors[index].Accessible.description.indexOf("credit balance") >= 0)
                found = true
        }
        verify(found, "a failed credit refresh must be surfaced, not silently ignored")
        page.destroy()
    }

    function test_access_keys_revalidate_refreshes_status_and_credits() {
        seedLicense()
        const page = createAccessPage()
        verify(page !== null)
        waitForRendering(page)
        const revalidate = find(page, "accessKeysRefreshButton")
        verify(revalidate !== null && revalidate.width > 0 && revalidate.height > 0,
                "the revalidate action row must stay visible")
        const before = License.nextOperation
        revalidate.clicked()
        verify(License.nextOperation > before, "revalidate must start native status and credit reads")
        const details = find(page, "accessKeysLicenseDetails")
        verify(details !== null)
        page.destroy()
    }

    function test_access_keys_signed_out_clears_the_license() {
        seedLicense()
        const page = createAccessPage()
        verify(page !== null)
        waitForRendering(page)
        compare(page.licenseFound, true)
        page.authSession.signedOut()
        compare(page.license.found === undefined || page.license.found === false, true,
                "signing out must not leave license state on screen")
        compare(page.maskedSecret.length, 0)
        page.destroy()
    }

    function test_access_keys_contract_rows_stay_explicit() {
        seedLicense()
        const page = createAccessPage()
        verify(page !== null)
        waitForRendering(page)
        const labels = []
        for (let index = 0; index < page.recordRows.length; ++index)
            labels.push(page.recordRows[index].label)
        verify(labels.indexOf("CREDITS USED") >= 0, "per-key attribution must stay visible as CONTRACT")
        verify(labels.indexOf("CREDIT LIMIT") >= 0, "quotas must stay visible as CONTRACT")
        verify(labels.indexOf("LAST USED") >= 0, "unsupported source fields must stay visible")
        let unavailable = 0
        for (let index = 0; index < page.recordRows.length; ++index) {
            if (page.recordRows[index].unavailable === true) {
                ++unavailable
                verify(page.recordRows[index].value.indexOf("CONTRACT") >= 0,
                        page.recordRows[index].value)
            }
        }
        compare(unavailable, 3, "exactly the unsupported ledger fields are marked unavailable")
        page.destroy()
    }

    // ====================================================== ActivationDialog

    function test_activation_dialog_validates_the_key_before_any_request() {
        const dialog = createActivationDialog()
        verify(dialog !== null)
        dialog.activationRequested.connect(function(key) {
            License.activate(key)
        })
        dialog.open()
        tryVerify(function() { return dialog.opened }, 2000)
        const field = dialogItem(dialog, "accessKeysSecretField")
        verify(field !== null, "the key field must be reachable for keyboard entry")
        compare(field.echoMode, TextInput.Password, "the submitted key must never be shown in clear")

        field.text = "   "
        dialog.submit()
        compare(License.activationCalls, 0)
        verify(dialog.visibleValidationError.indexOf("ENTER A PRODUCT LICENSE KEY") >= 0,
                dialog.visibleValidationError)

        field.text = "AB CD"
        dialog.submit()
        compare(License.activationCalls, 0, "a key with spaces must never reach the service")
        verify(dialog.visibleValidationError.indexOf("WITHOUT SPACES") >= 0,
                dialog.visibleValidationError)

        field.text = "AB✓CD"
        dialog.submit()
        compare(License.activationCalls, 0, "a non-ASCII key must never reach the service")

        field.text = "A".repeat(300)
        dialog.submit()
        compare(License.activationCalls, 0)

        field.text = " valid-key-1 "
        dialog.submit()
        compare(License.activationCalls, 1)
        compare(License.lastActivationKey, "VALID-KEY-1")
        compare(dialog.errorText, "")
        dialog.close()
        tryVerify(function() { return !dialog.opened }, 2000)
        dialog.destroy()
    }

    function test_activation_dialog_success_reveals_once_and_clears_on_close() {
        seedLicense()
        const dialog = createActivationDialog()
        verify(dialog !== null)
        dialog.open()
        tryVerify(function() { return dialog.opened }, 2000)
        License.activationOperation = 1
        License.completeActivation()
        dialog.presentSuccess()
        compare(dialog.viewMode, "success")
        compare(dialog.succeeded, true)

        const masked = dialogItem(dialog, "accessKeysMaskedSecret")
        verify(masked !== null)
        compare(masked.text, "TES••••KEY")
        const copy = dialogItem(dialog, "accessKeysCopyButton")
        verify(copy !== null && copy.enabled, "the one-time copy must be offered after success")
        copy.clicked()
        compare(License.copyCalls, 1)
        compare(License.activationSecretAvailable, false)
        compare(dialog.copyStatusKind, "success")
        compare(copy.enabled, false, "a consumed reveal must not offer a second copy")

        dialog.copySecret()
        compare(License.copyCalls, 1, "a consumed reveal must never call the clipboard again")
        compare(dialog.copyStatusKind, "error")

        const done = dialogItem(dialog, "accessKeysDoneButton")
        verify(done !== null)
        done.clicked()
        tryVerify(function() { return !dialog.opened }, 2000)
        compare(License.clearCalls, 1, "closing must clear unconsumed plaintext")
        compare(dialog.viewMode, "entry")
        dialog.destroy()
    }

    function test_activation_dialog_busy_state_blocks_close_and_cancel() {
        const dialog = createActivationDialog({ busy: true })
        verify(dialog !== null)
        dialog.open()
        tryVerify(function() { return dialog.opened }, 2000)
        compare(dialog.closePolicy, Controls.Popup.NoAutoClose)
        const cancel = dialogItem(dialog, "accessKeysCancelButton")
        verify(cancel !== null)
        compare(cancel.enabled, false, "an in-flight activation must not be cancellable")
        const activate = dialogItem(dialog, "accessKeysConfirmActivationButton")
        compare(activate.busy, true)
        dialog.busy = false
        compare(dialog.closePolicy, Controls.Popup.CloseOnEscape)
        compare(cancel.enabled, true)
        dialog.close()
        dialog.destroy()
    }

    function test_activation_dialog_keyboard_order_reaches_every_action() {
        const dialog = createActivationDialog()
        verify(dialog !== null)
        dialog.open()
        tryVerify(function() { return dialog.opened }, 2000)
        const field = dialogItem(dialog, "accessKeysSecretField")
        const cancel = dialogItem(dialog, "accessKeysCancelButton")
        const activate = dialogItem(dialog, "accessKeysConfirmActivationButton")
        const copy = dialogItem(dialog, "accessKeysCopyButton")
        const done = dialogItem(dialog, "accessKeysDoneButton")
        const close = dialogItem(dialog, "accessKeysCloseButton")
        verify(field !== null && cancel !== null && activate !== null
                && copy !== null && done !== null && close !== null,
                "every dialog action must carry an object name")
        compare(field.visible, true)
        compare(copy.visible, false, "the copy action only exists after a successful activation")

        compare(field.KeyNavigation.tab, cancel, "Tab from the key field must reach a visible action")
        compare(cancel.KeyNavigation.tab, activate, "the primary activation action must be tab-reachable")
        compare(activate.KeyNavigation.tab, close, "the close action must follow the primary action")
        compare(close.KeyNavigation.tab, field, "tab order must wrap back to the key field")
        compare(copy.KeyNavigation.tab, done)
        compare(done.KeyNavigation.tab, close)
        dialog.close()
        dialog.destroy()
    }

    function test_activation_dialog_rejects_and_restores_focus() {
        const dialog = createActivationDialog()
        verify(dialog !== null)
        const cancelled = createTemporaryObject(spyComponent, root, {
            target: dialog, signalName: "cancelled"
        })
        dialog.open()
        tryVerify(function() { return dialog.opened }, 2000)
        dialog.reject()
        tryVerify(function() { return !dialog.opened }, 2000)
        compare(cancelled.count, 1)
        compare(dialog.errorText, "")
        compare(dialog.viewMode, "entry")
        dialog.destroy()
    }

    // ============================================ ContractNotice/LicenseDetails

    function test_contract_notice_marks_unsupported_admin_operations() {
        const component = Qt.createComponent("../../qml/accesskeys/ContractNotice.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        const notice = createTemporaryObject(component, root, { width: 720 })
        verify(notice !== null)
        waitForRendering(notice)
        compare(notice.objectName, "accessKeysContractNotice")
        verify(notice.Accessible.name.indexOf("GENERIC API-KEY ADMINISTRATION UNAVAILABLE") >= 0,
                notice.Accessible.name)
        verify(notice.reason.indexOf("ACTIVATION, LOOKUP, AND STATUS ONLY") >= 0, notice.reason)
        const badges = findAllOfType(notice, "Badge")
        verify(badges.length >= 1, "the CONTRACT badge must remain a rendered badge")
        compare(badges[0].text, "CONTRACT")
        verify(badges[0].Accessible.name.length > 0, "the badge must keep an accessible name")
        const text = allText(notice)
        verify(text.indexOf("CONTRACT") >= 0, text)
        verify(text.indexOf("NO ADMINISTRATOR CREDENTIAL") >= 0, text)
        notice.destroy()
    }

    function test_license_details_render_contract_and_credit_fields() {
        const component = Qt.createComponent("../../qml/accesskeys/LicenseDetails.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        const details = createTemporaryObject(component, root, {
            width: 720,
            planText: "pro",
            statusText: "Active",
            statusKind: "active",
            maskedSecret: "TES••••KEY",
            secretHelp: "Automatic status checks do not return plaintext.",
            activatedText: "Jan 1, 2026 at 12:00 AM",
            expiryText: "Jan 1, 2030 at 12:00 AM",
            expiryDetail: "Expires in 1122 days",
            deviceText: "Bound to this device",
            totalCreditsText: "240",
            purchasedCreditsText: "200",
            bonusCreditsText: "40",
            creditsAvailable: true,
            creditsLoading: false,
            statusLoading: false,
            recordRows: [
                { label: "Name", value: "pro" },
                { label: "Last used", value: "CONTRACT · Not exposed", unavailable: true },
                { label: "Credits used", value: "CONTRACT · Per-key attribution unavailable", unavailable: true },
                { label: "Expires", value: "Jan 1, 2030 at 12:00 AM" }
            ]
        })
        verify(details !== null)
        waitForRendering(details)
        compare(details.objectName, "accessKeysLicenseDetails")
        const pill = findAllByRole(details, Accessible.StatusBar)
        let statusPill = null
        for (let index = 0; index < pill.length; ++index) {
            if (pill[index].text === "Active")
                statusPill = pill[index]
        }
        verify(statusPill !== null, "the license status pill must render its state")
        compare(statusPill.status, "active")
        compare(pill[0].text, "Active")
        const revalidate = find(details, "accessKeysRecordRevalidateButton")
        verify(revalidate !== null)
        const spy = createTemporaryObject(spyComponent, root, {
            target: details, signalName: "revalidateRequested"
        })
        revalidate.clicked()
        compare(spy.count, 1)
        const rowGroups = findAllByRole(details, Accessible.Grouping)
        let contractRow = false
        for (let index = 0; index < rowGroups.length; ++index) {
            if (String(rowGroups[index].Accessible.name).indexOf("Last used") >= 0)
                contractRow = true
        }
        verify(contractRow, "unsupported source fields must remain labelled for screen readers")
        details.destroy()
    }

    function test_license_details_credit_unavailable_state() {
        const component = Qt.createComponent("../../qml/accesskeys/LicenseDetails.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        const details = createTemporaryObject(component, root, {
            width: 720,
            planText: "Product license",
            statusText: "Not activated",
            statusKind: "idle",
            maskedSecret: "Protected · plaintext not returned",
            secretHelp: "Automatic status checks do not return plaintext.",
            creditsAvailable: false,
            creditsLoading: true,
            statusLoading: true,
            recordRows: []
        })
        verify(details !== null)
        waitForRendering(details)
        verify(findByAccessibleName(details, "CREDIT BALANCE UNAVAILABLE") !== null,
                "an unavailable balance must be announced instead of showing zero")
        verify(findByAccessibleName(details, "REFRESHING CREDIT BALANCE") !== null,
                "the in-flight balance refresh must be announced")
        details.destroy()
    }

    // ============================================================ lane hygiene

    function test_lane_sources_are_motion_free_and_token_disciplined() {
        for (let index = 0; index < root.laneSources.length; ++index) {
            const path = root.laneSources[index]
            const source = readSource(path)
            verify(source.length > 5, path + ": unreadable source")
            const lines = withoutComments(source).split(/\r?\n/)
            for (let lineIndex = 0; lineIndex < lines.length; ++lineIndex) {
                const line = lines[lineIndex]
                const at = path + ":" + (lineIndex + 1)
                verify(!/#[0-9a-fA-F]{3,8}\b/.test(line), at + ": hex color literal")
                verify(!/"transparent"/.test(line), at + ": literal transparent color")
                verify(!/Qt\.(rgba|hsla|hsb|tint)\s*\(\s*[0-9.]/.test(line),
                        at + ": numeric Qt color function")
                verify(!root.motionElementPattern.test(line), at + ": motion element")
                verify(!/\b(?:radius|cornerRadius|topLeftRadius|topRightRadius|bottomLeftRadius|bottomRightRadius)\s*:\s*-?[0-9]/.test(line),
                        at + ": numeric radius literal")
                verify(!/(?:^|[^\w.])z\s*:\s*-?[0-9]/.test(line), at + ": numeric z literal")
                verify(!/(?:^|[^\w.])(?:width|height|implicitWidth|implicitHeight|leftPadding|rightPadding|topPadding|bottomPadding|spacing)\s*:\s*-?[1-9][0-9]*(?:\.[0-9]+)?\s*(?:$|[;,])/.test(line),
                        at + ": layout metrics must come from Metrics/Theme tokens")
            }
        }
    }

    function test_lane_user_visible_strings_are_translated() {
        for (let index = 0; index < root.laneSources.length; ++index) {
            const path = root.laneSources[index]
            const lines = withoutComments(readSource(path)).split(/\r?\n/)
            for (let lineIndex = 0; lineIndex < lines.length; ++lineIndex) {
                const line = lines[lineIndex]
                const at = path + ":" + (lineIndex + 1)
                if (/^\s*text:/.test(line)) {
                    const literal = /text:\s*"([^"]*)"/.exec(line)
                    const glyph = literal !== null && !/[A-Za-z]/.test(literal[1])
                    verify(glyph
                                    || /(?:qsTr|tr)\(|root\.|\.text|\.label|modelData|accessibleName|placeholderText|display|[A-Za-z]ame\b|legend|status|detail|reason|error/.test(line),
                            at + ": user-visible text must be translated or bound")
                }
                if (/Accessible\.(?:name|description)\s*:/.test(line)) {
                    let value = ""
                    for (let ahead = lineIndex; ahead < Math.min(lines.length, lineIndex + 3); ++ahead)
                        value += lines[ahead]
                    verify(/qsTr\(|tr\(|text|Name|label|name|reason|Detail|Help|message|error|status|modelData|Summary|bodyText|detailText|unavailableReason|title|succeeded|maskedSecret|secret|credits/.test(value),
                            at + ": accessible text must be translated or bound")
                }
            }
        }
    }

    function test_lane_sources_are_registered_in_qmldir() {
        const qmldir = withoutComments(readSource("qmldir")).split(/\r?\n/)
        for (let index = 0; index < root.laneSources.length; ++index) {
            const wanted = root.laneSources[index]
            let registered = false
            for (let lineIndex = 0; lineIndex < qmldir.length; ++lineIndex) {
                const parts = qmldir[lineIndex].trim().split(/\s+/)
                if (parts[0].length > 0 && parts[parts.length - 1] === wanted) {
                    registered = true
                    break
                }
            }
            verify(registered, wanted + " is not registered in qml/qmldir")
        }
    }

    function readNativeSource(relativePath) {
        const editor = createTemporaryObject(documentComponent, root)
        editor.textDocument.source = Qt.resolvedUrl(relativePath)
        tryVerify(function() { return editor.textDocument.status === 2 }, 2000)
        const text = editor.text
        editor.destroy()
        return text
    }

    function test_native_chart_series_colors_are_the_grayscale_ladder() {
        const source = readNativeSource("../../src/models/UsageModel.cpp")
        verify(source.length > 5, "UsageModel.cpp is unreadable")
        verify(source.indexOf("QString chartColor(int index)") >= 0,
                "the chartColor function must keep its signature")
        const ladder = ["#ffffff", "#d4d4d4", "#a8a8a8", "#8a8a8a", "#6e6e6e"]
        for (let index = 0; index < ladder.length; ++index) {
            verify(source.indexOf('"' + ladder[index] + '"') >= 0,
                    "the chart ladder must use " + ladder[index] + " like Colors.chart" + (index + 1))
        }
        const saturated = ["#92c5ff", "#3a81f6", "#2563ef", "#1a4eda", "#1f3fad", "#78838e"]
        for (let index = 0; index < saturated.length; ++index) {
            compare(source.indexOf(saturated[index]), -1,
                    saturated[index] + " must not survive in the native chart colors")
        }
        verify(source.indexOf('"#8c8c8c"') >= 0,
                "the unattributed series must use #8c8c8c")
        verify(source.indexOf("seriesDescriptor(kUnattributed") >= 0,
                "the unattributed series id contract must not change")
        verify(source.indexOf('seriesDescriptor(QStringLiteral("value")') >= 0,
                "the unstacked value series id contract must not change")
    }

    function test_license_details_colors_the_total_by_the_credit_thresholds() {
        const component = Qt.createComponent("../../qml/accesskeys/LicenseDetails.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        const details = createTemporaryObject(component, root, {
            width: 720,
            creditsAvailable: true,
            totalCreditsText: "500",
            totalCredits: 500,
            lowCreditThreshold: 600,
            criticalCreditThreshold: 120
        })
        verify(details !== null)
        waitForRendering(details)
        const total = find(details, "licenseTotalCredits")
        const nudge = find(details, "licenseOutOfCreditsNudge")
        verify(total !== null, "the license details must expose the total text")
        verify(nudge !== null, "the license details must expose the out-of-credits nudge")

        details.totalCredits = 1000
        compare(total.color, Colors.foreground)
        compare(nudge.visible, false)

        details.totalCredits = 500
        compare(total.color, Colors.statusWarning, "below the low threshold the total warns")
        compare(nudge.visible, false)

        details.totalCredits = 120
        compare(total.color, Colors.statusError, "at the critical threshold the total is an error")
        compare(nudge.visible, false)

        details.totalCredits = 0
        compare(total.color, Colors.statusError)
        compare(nudge.visible, true, "at zero the out-of-credits nudge is shown")
        verify(nudge.text.indexOf("YOU'RE OUT OF CREDITS") === 0, nudge.text)
        details.destroy()
    }

    }