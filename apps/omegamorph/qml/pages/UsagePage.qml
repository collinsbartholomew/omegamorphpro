pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../usage"

Item {
    id: root

    property var usageModel: Usage
    property var billingModel: Billing
    property bool autoRefresh: true
    property bool teardownStarted: false
    property bool loading: billingModel && billingModel.ledgerLoading !== undefined ? billingModel.ledgerLoading : false
    property bool loaded: billingModel && billingModel.ledgerLoaded !== undefined ? billingModel.ledgerLoaded : false
    property string errorMessage: billingModel && billingModel.ledgerError !== undefined ? billingModel.ledgerError : ""
    readonly property bool windowCompact: App.windowWidth < Metrics.mobileBreakpoint
    readonly property int pagePadding: windowCompact ? Metrics.pagePaddingMobile : App.windowWidth >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide : Metrics.pagePadding
    readonly property bool deferredState: root.displayState === "error" || root.displayState === "empty"
    readonly property var chartData: usageModel && usageModel.chartData !== undefined ? usageModel.chartData : []
    readonly property var chartSeries: usageModel && usageModel.chartSeries !== undefined ? usageModel.chartSeries : []
    readonly property int ledgerCount: usageModel && usageModel.ledgerCount !== undefined ? usageModel.ledgerCount : 0
    readonly property int spendEntryCount: usageModel && usageModel.spendEntryCount !== undefined ? usageModel.spendEntryCount : 0
    readonly property real totalSpend: usageModel && usageModel.totalSpend !== undefined ? finiteNumber(usageModel.totalSpend) : 0
    readonly property string formattedTotalSpend: chart.formatCredits(totalSpend)
    readonly property string groupBy: usageModel && usageModel.groupBy !== undefined ? usageModel.groupBy : "day"
    readonly property string modelFilter: usageModel && usageModel.modelFilter !== undefined ? usageModel.modelFilter : "all"
    readonly property string apiKeyFilter: usageModel && usageModel.apiKeyFilter !== undefined ? usageModel.apiKeyFilter : "all"
    readonly property bool hasActiveFilters: modelFilter !== "all" || apiKeyFilter !== "all"
    readonly property bool hasSpend: spendEntryCount > 0 && chartData.length > 0
    readonly property string displayState: hasSpend ? "ready" : (loading || !loaded && errorMessage.length === 0) ? "loading" : errorMessage.length > 0 ? "error" : "empty"
    readonly property var groupOptions: [
        { value: "day", label: qsTr("DAY") },
        { value: "week", label: qsTr("WEEK") },
        { value: "month", label: qsTr("MONTH") }
    ]
    readonly property var modelOptions: buildModelOptions()
    readonly property var keyOptions: buildKeyOptions()

    objectName: "usagePage"
    implicitWidth: Metrics.contentWidth
    implicitHeight: Metrics.windowHeight
    clip: true

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("USAGE")
    Accessible.description: qsTr("CREDIT SPENDING CALCULATED FROM THE LATEST SERVER LEDGER ENTRIES")
    Accessible.focusable: false

    function focusPage() {
        pageHeading.forceActiveFocus(Qt.OtherFocusReason)
    }

    function finiteNumber(value) {
        const numeric = Number(value)
        return Number.isFinite(numeric) ? numeric : 0
    }

    function buildModelOptions() {
        const options = [{ value: "all", label: qsTr("ALL MODELS") }]
        if (!usageModel || usageModel.canFilterByModel !== true || usageModel.models === undefined)
            return options
        for (let index = 0; index < usageModel.models.length; ++index) {
            const id = String(usageModel.models[index])
            options.push({ value: id, label: id })
        }
        return options
    }

    function buildKeyOptions() {
        const options = [{ value: "all", label: qsTr("ALL API KEYS") }]
        if (!usageModel || usageModel.canFilterByKey !== true)
            return options
        if (usageModel.apiKeyOptions !== undefined && usageModel.apiKeyOptions.length > 0) {
            for (let index = 0; index < usageModel.apiKeyOptions.length; ++index) {
                const option = usageModel.apiKeyOptions[index]
                const id = String(option.id !== undefined ? option.id : option.value)
                const label = String(option.name !== undefined ? option.name : option.label !== undefined ? option.label : id)
                options.push({ value: id, label: label })
            }
            return options
        }
        if (usageModel.apiKeys !== undefined) {
            for (let index = 0; index < usageModel.apiKeys.length; ++index) {
                const id = String(usageModel.apiKeys[index])
                options.push({ value: id, label: id })
            }
        }
        return options
    }

    function modelFilterDetail() {
        if (!usageModel)
            return ""
        if (usageModel.canFilterByModel !== true)
            return String(usageModel.modelFilterUnavailableReason)
        if (usageModel.hasPartialModelAttribution === true)
            return qsTr("SOME SPEND ENTRIES HAVE NO VERIFIABLE MODEL ATTRIBUTION. SELECTING A MODEL EXCLUDES UNATTRIBUTED SPEND.")
        return ""
    }

    function keyFilterDetail() {
        if (!usageModel)
            return ""
        if (usageModel.canFilterByKey !== true)
            return String(usageModel.keyFilterUnavailableReason)
        if (usageModel.hasPartialKeyAttribution === true)
            return qsTr("SOME SPEND ENTRIES HAVE NO VERIFIABLE API KEY ATTRIBUTION. SELECTING A KEY EXCLUDES UNATTRIBUTED SPEND.")
        return ""
    }

    function emptyStateBody() {
        if (ledgerCount === 0)
            return qsTr("THE SERVER RETURNED NO RECENT CREDIT-LEDGER ENTRIES. USAGE APPEARS HERE AFTER ACCOUNT ACTIVITY.")
        if (hasActiveFilters)
            return qsTr("NO CREDIT SPENDING MATCHES THE SELECTED MODEL AND API KEY FILTERS IN THE AVAILABLE RECENT LEDGER ENTRIES (UP TO 50).")
        return qsTr("THE AVAILABLE RECENT LEDGER ENTRIES (UP TO 50) CONTAIN NO CREDIT SPENDING. PURCHASES, BONUSES, AND REFUNDS ARE NOT COUNTED AS SPEND.")
    }

    function refresh() {
        if (root.teardownStarted)
            return 0
        if (billingModel && billingModel.refreshLedger !== undefined)
            return billingModel.refreshLedger()
        return 0
    }

    Component.onCompleted: {
        if (autoRefresh && !loaded && !loading)
            refreshTimer.restart()
    }
    Component.onDestruction: {
        refreshTimer.stop()
        root.teardownStarted = true
    }

    Timer {
        id: refreshTimer

        interval: 0
        repeat: false
        onTriggered: root.refresh()
    }

    Flickable {
        id: flickable

        anchors.fill: parent
        contentWidth: width
        contentHeight: contentColumn.y + contentColumn.implicitHeight + root.pagePadding
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("USAGE VERTICAL SCROLL BAR")
        }

        ColumnLayout {
            id: contentColumn

            x: Math.max(root.pagePadding, (flickable.width - width) / 2)
            y: root.pagePadding
            width: Math.max(0, Math.min(Metrics.contentWidthWide, flickable.width - 2 * root.pagePadding))
            height: Math.max(implicitHeight, flickable.height - 2 * root.pagePadding)
            spacing: Metrics.contentGap

            GridLayout {
                Layout.fillWidth: true
                columns: root.windowCompact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingMd

                Column {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingXs

                    Text {
                        id: pageHeading

                        width: parent.width
                        activeFocusOnTab: false
                        text: qsTr("USAGE")
                        color: Colors.foreground
                        font: Theme.fontHeadline
                        wrapMode: Text.WordWrap
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                        Accessible.focusable: true
                    }

                    Text {
                        width: parent.width
                        text: qsTr("MONITOR YOUR API USAGE AND SPENDING")
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                SecondaryButton {
                    objectName: "usageRefreshButton"
                    Layout.alignment: root.windowCompact ? Qt.AlignLeft : Qt.AlignRight | Qt.AlignVCenter
                    Layout.maximumWidth: contentColumn.width
                    Layout.preferredHeight: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                    text: root.loading ? qsTr("REFRESHING…") : qsTr("REFRESH")
                    compact: true
                    busy: root.loading
                    accessibleName: qsTr("REFRESH USAGE LEDGER")
                    accessibleDescription: qsTr("FETCH THE LATEST CREDIT-LEDGER ENTRIES FROM THE SERVER")
                    onClicked: root.refresh()
                }
            }

            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.spacing6xl * 3
                visible: root.displayState === "loading"

                BusyIndicator {
                    objectName: "usageLoadingState"
                    anchors.centerIn: parent
                    running: parent.visible
                    size: Metrics.iconXl
                    text: qsTr("LOADING RECENT USAGE…")
                    showText: true
                }
            }

            Card {
                id: summaryCard

                Layout.fillWidth: true
                visible: root.displayState === "ready"
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                Accessible.name: qsTr("TOTAL SPEND: %1 CREDITS").arg(root.formattedTotalSpend)
                Accessible.description: qsTr("CALCULATED FROM NEGATIVE DELTAS IN THE VISIBLE SERVER-LEDGER SELECTION")

                Column {
                    id: summaryColumn

                    width: parent.width
                    spacing: Metrics.spacingSm

                    Text {
                        text: qsTr("TOTAL SPEND")
                        color: Colors.mutedForeground
                        font: Theme.fontLabel
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Row {
                        width: parent.width
                        spacing: Metrics.spacingSm

                        Text {
                            id: totalValue

                            objectName: "usageTotalSpend"
                            width: Math.max(0, parent.width - creditsLabel.width - parent.spacing)
                            text: root.formattedTotalSpend
                            color: Colors.foreground
                            font: Theme.fontDisplay
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            Accessible.ignored: true
                        }

                        Text {
                            id: creditsLabel

                            anchors.baseline: totalValue.baseline
                            width: Math.min(implicitWidth, Math.max(0, parent.width / 2))
                            text: qsTr("CREDITS")
                            elide: Text.ElideRight
                            color: Colors.mutedForeground
                            font: Theme.fontTitle
                            textFormat: Text.PlainText
                            Accessible.ignored: true
                        }
                    }

                    Text {
                        width: parent.width
                        text: qsTr("NEGATIVE SERVER-LEDGER DELTAS IN THE CURRENT SELECTION")
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        width: parent.width
                        text: qsTr("SPEND ENTRIES: %1 · GROUPED BY %2").arg(root.spendEntryCount).arg(chart.groupName(root.groupBy))
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }
            }

            Card {
                id: filterCard

                Layout.fillWidth: true
                visible: root.displayState === "ready" || root.displayState === "empty"
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                Accessible.name: qsTr("USAGE GROUPING AND ATTRIBUTION FILTERS")

                Column {
                    id: filterColumn

                    width: parent.width
                    spacing: Metrics.spacingLg

                    Text {
                        width: parent.width
                        text: qsTr("VIEW OPTIONS")
                        color: Colors.foreground
                        font: Theme.fontTitle
                        textFormat: Text.PlainText
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                    }

                    GridLayout {
                        width: parent.width
                        columns: width >= Metrics.tabletBreakpoint ? 3 : 1
                        columnSpacing: Metrics.spacingLg
                        rowSpacing: Metrics.spacingLg

                        Item {
                            Layout.fillWidth: true
                            implicitHeight: groupColumn.implicitHeight

                            Column {
                                id: groupColumn

                                width: parent.width
                                spacing: Metrics.spacingSm

                                Text {
                                    width: parent.width
                                    text: qsTr("GROUP BY")
                                    color: Colors.foreground
                                    font: Theme.fontLabel
                                    wrapMode: Text.WordWrap
                                    textFormat: Text.PlainText
                                    Accessible.ignored: true
                                }

                                SegmentedControl {
                                    objectName: "usageGroupControl"
                                    width: parent.width
                                    model: root.groupOptions
                                    currentValue: root.groupBy
                                    equalWidths: true
                                    variant: "default"
                                    accessibleName: qsTr("GROUP USAGE BY DAY, WEEK, OR MONTH")
                                    onActivated: function(value) {
                                        if (root.usageModel)
                                            root.usageModel.groupBy = value
                                    }
                                }
                            }
                        }

                        UsageFilter {
                            objectName: "usageModelFilter"
                            Layout.fillWidth: true
                            label: qsTr("MODEL")
                            options: root.modelOptions
                            selectedValue: root.modelFilter
                            available: root.usageModel && root.usageModel.canFilterByModel === true && root.modelOptions.length > 1
                            unavailableReason: root.usageModel ? String(root.usageModel.modelFilterUnavailableReason) : ""
                            detailText: root.modelFilterDetail()
                            accessibleName: qsTr("FILTER USAGE BY MODEL")
                            onActivated: function(value) {
                                if (root.usageModel)
                                    root.usageModel.setModelFilter(value)
                            }
                        }

                        UsageFilter {
                            objectName: "usageKeyFilter"
                            Layout.fillWidth: true
                            label: qsTr("API KEY")
                            options: root.keyOptions
                            selectedValue: root.apiKeyFilter
                            available: root.usageModel && root.usageModel.canFilterByKey === true && root.keyOptions.length > 1
                            unavailableReason: root.usageModel ? String(root.usageModel.keyFilterUnavailableReason) : ""
                            detailText: root.keyFilterDetail()
                            accessibleName: qsTr("FILTER USAGE BY API KEY")
                            onActivated: function(value) {
                                if (root.usageModel)
                                    root.usageModel.setApiKeyFilter(value)
                            }
                        }
                    }
                }
            }

            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.iconLg
                visible: root.loading && root.hasSpend

                BusyIndicator {
                    anchors.centerIn: parent
                    running: parent.visible
                    size: Metrics.iconMd
                    text: qsTr("REFRESHING USAGE…")
                    showText: true
                }
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: inlineErrorColumn.implicitHeight + Metrics.cardPaddingCompact * 2
                visible: root.errorMessage.length > 0 && root.hasSpend
                color: Colors.errorMuted
                border.width: Metrics.borderWidth
                border.color: Colors.destructive
                radius: Metrics.radiusBase
                Accessible.role: Accessible.AlertMessage
                Accessible.name: qsTr("USAGE REFRESH FAILED")
                Accessible.description: root.errorMessage

                Column {
                    id: inlineErrorColumn

                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.margins: Metrics.cardPaddingCompact
                    spacing: Metrics.spacingMd

                    Text {
                        width: parent.width
                        text: root.errorMessage
                        color: Colors.foreground
                        font: Theme.fontBody
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    SecondaryButton {
                        width: Math.min(implicitWidth, parent.width)
                        height: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                        text: qsTr("TRY AGAIN")
                        compact: true
                        busy: root.loading
                        accessibleName: qsTr("RETRY LOADING USAGE")
                        onClicked: root.refresh()
                    }
                }
            }

            Card {
                Layout.fillWidth: true
                visible: root.displayState === "ready"
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                Accessible.name: qsTr("CREDIT SPEND OVER TIME")
                Accessible.description: chart.accessibleSummary

                UsageChart {
                    id: chart

                    width: parent.width
                    chartData: root.chartData
                    chartSeries: root.chartSeries
                    groupBy: root.groupBy
                    stacked: root.usageModel && root.usageModel.stacked === true
                    totalSpend: root.totalSpend
                }
            }

            Item {
                Layout.fillHeight: true
                Layout.minimumHeight: 0
                visible: root.deferredState
            }

            ErrorState {
                objectName: "usageErrorState"
                Layout.alignment: Qt.AlignHCenter
                Layout.maximumWidth: parent.width
                visible: root.displayState === "error"
                title: qsTr("UNABLE TO LOAD USAGE")
                message: root.errorMessage
                retryText: qsTr("TRY AGAIN")
                retryBusy: root.loading
                onRetry: root.refresh()
            }

            EmptyState {
                objectName: "usageEmptyState"
                Layout.alignment: Qt.AlignHCenter
                Layout.maximumWidth: parent.width
                visible: root.displayState === "empty"
                title: qsTr("NO CREDIT SPENDING TO SHOW")
                body: root.emptyStateBody()
                actionText: qsTr("REFRESH LEDGER")
                actionBusy: root.loading
                onAction: root.refresh()
            }

            Item {
                Layout.fillHeight: true
                Layout.minimumHeight: 0
                visible: root.deferredState
            }

            Column {
                Layout.fillWidth: true
                spacing: Metrics.spacingXs

                Text {
                    objectName: "usageLimitation"
                    width: parent.width
                    text: qsTr("LIMITED TO THE LATEST 50 CREDIT-LEDGER ENTRIES. OLDER ACTIVITY IS EXCLUDED, SO TOTALS ARE NOT LIFETIME TOTALS.")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    lineHeight: Theme.leadingNormal
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.StaticText
                    Accessible.name: text
                    Accessible.focusable: false
                }

                Text {
                    width: parent.width
                    visible: root.displayState === "ready" || root.displayState === "empty"
                    text: qsTr("MODEL AND API KEY FILTERS USE ONLY VERIFIABLE ATTRIBUTION CARRIED BY THOSE ENTRIES; MISSING ATTRIBUTION IS NEVER INFERRED.")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    lineHeight: Theme.leadingNormal
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.StaticText
                    Accessible.name: text
                    Accessible.focusable: false
                }
            }
        }
    }
}
