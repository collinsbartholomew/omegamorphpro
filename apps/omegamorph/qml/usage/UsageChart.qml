pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls

Item {
    id: root

    property var chartData: []
    property var chartSeries: []
    readonly property var effectiveSeries: chartSeries && chartSeries.length > 0 ? chartSeries : [{ id: "value", dataKey: "value" }]
    property string groupBy: "day"
    property bool stacked: false
    property real totalSpend: 0
    property int plotHeight: Metrics.spacing6xl * 3
    property int minimumSlotWidth: Metrics.spacing4xl
    readonly property int periodCount: chartData && chartData.length !== undefined ? chartData.length : 0
    readonly property var chartColors: [Colors.chart1, Colors.chart2, Colors.chart3, Colors.chart4, Colors.chart5]
    readonly property real maximumValue: calculateMaximum()
    readonly property string visibleSummary: qsTr("%1 CREDITS ACROSS %2 PERIODS").arg(formatCredits(totalSpend)).arg(periodCount)
    readonly property string accessibleSummary: buildAccessibleSummary()
    readonly property real yAxisWidth: {
        let desired = Metrics.spacing4xl
        for (let index = 0; index <= 4; ++index) {
            desired = Math.max(desired, yAxisFontMetrics.advanceWidth(formatAxisCredits(maximumValue * index / 4)) + Metrics.spacingXs)
        }
        return Math.ceil(Math.min(desired, Math.max(Metrics.spacing4xl, width / 3)))
    }

    objectName: "usageChart"
    implicitWidth: Metrics.contentWidth
    implicitHeight: layout.implicitHeight

    Accessible.role: Accessible.List
    Accessible.name: qsTr("CREDIT SPEND GROUPED BY %1").arg(groupName(groupBy))
    Accessible.description: root.accessibleSummary
    Accessible.focusable: false

    function finiteNumber(value) {
        const numeric = Number(value)
        return Number.isFinite(numeric) ? numeric : 0
    }

    function formatCredits(value, fractionDigits) {
        const numeric = finiteNumber(value)
        const precision = fractionDigits === undefined ? 3 : Math.max(0, Math.min(6, Math.floor(finiteNumber(fractionDigits))))
        const scale = Math.pow(10, precision)
        const rounded = Math.round(numeric * scale) / scale
        const negative = rounded < 0
        const parts = Math.abs(rounded).toString().split(".")
        const digits = parts[0]
        let formatted = ""
        for (let index = 0; index < digits.length; ++index) {
            if (index > 0 && (digits.length - index) % 3 === 0)
                formatted += ","
            formatted += digits.charAt(index)
        }
        if (parts.length > 1)
            formatted += "." + parts[1]
        return negative ? "-" + formatted : formatted
    }

    function formatAxisCredits(value) {
        return formatCredits(value, 6)
    }

    function groupName(value) {
        if (value === "week")
            return qsTr("WEEK")
        if (value === "month")
            return qsTr("MONTH")
        return qsTr("DAY")
    }

    function periodLabel(row) {
        if (row === null || row === undefined)
            return ""
        return String(row.label !== undefined ? row.label : row.periodStart !== undefined ? row.periodStart : "")
    }

    function compactPeriodLabel(row) {
        const label = periodLabel(row)
        // Native bucket labels are ISO dates (yyyy-MM-dd); the year is redundant
        // only on the dense day axis, which is the one grouping that compacts.
        if (groupBy !== "day" || label.length < 6)
            return label
        return label.substring(5)
    }

    function accessiblePeriodLabel(row) {
        const label = periodLabel(row)
        if (groupBy === "week")
            return qsTr("WEEK OF %1").arg(label)
        if (groupBy === "month")
            return qsTr("MONTH %1").arg(label)
        return qsTr("DAY %1").arg(label)
    }

    function seriesKey(series) {
        if (series !== null && typeof series === "object") {
            if (series.dataKey !== undefined)
                return String(series.dataKey)
            if (series.id !== undefined)
                return String(series.id)
        }
        return "value"
    }

    function seriesName(series, index) {
        if (series !== null && typeof series === "object") {
            if (series.name !== undefined)
                return String(series.name)
            if (series.label !== undefined)
                return String(series.label)
        }
        return qsTr("SERIES %1").arg(index + 1)
    }

    function isUnattributedSeries(series) {
        if (series === null || series === undefined || typeof series !== "object")
            return false
        // The native series id and data key are stable identifiers; the series
        // name is a translatable string and must never be matched on.
        return String(series.id) === "unattributed" || String(series.dataKey) === "unattributed"
    }

    function seriesColor(series, index) {
        if (isUnattributedSeries(series))
            return Colors.mutedForeground
        return chartColors[index % chartColors.length]
    }

    function valueForSeries(row, series) {
        if (row === null || row === undefined)
            return 0
        const key = seriesKey(series)
        const value = key === "value" && row.value === undefined && row.spend !== undefined ? row.spend : row[key]
        return Math.max(0, finiteNumber(value))
    }

    function bucketTotal(row) {
        if (row === null || row === undefined)
            return 0
        const value = row.spend !== undefined ? row.spend : row.value
        return Math.max(0, finiteNumber(value))
    }

    function calculateMaximum() {
        let maximum = 0
        for (let index = 0; index < periodCount; ++index)
            maximum = Math.max(maximum, bucketTotal(chartData[index]))
        return maximum
    }

    function stackedValueBefore(row, seriesIndex) {
        let total = 0
        for (let index = 0; index < seriesIndex; ++index)
            total += valueForSeries(row, effectiveSeries[index])
        return total
    }

    function breakdown(row) {
        const lines = [accessiblePeriodLabel(row), qsTr("TOTAL: %1 CREDITS").arg(formatCredits(bucketTotal(row)))]
        if (stacked) {
            for (let index = 0; index < effectiveSeries.length; ++index) {
                const value = valueForSeries(row, effectiveSeries[index])
                if (value > 0)
                    lines.push(qsTr("%1: %2 CREDITS").arg(seriesName(effectiveSeries[index], index)).arg(formatCredits(value)))
            }
        }
        return lines.join("\n")
    }

    function oneLineBreakdown(row) {
        if (!stacked)
            return qsTr("%1 CREDITS").arg(formatCredits(bucketTotal(row)))
        const parts = []
        for (let index = 0; index < effectiveSeries.length; ++index) {
            const value = valueForSeries(row, effectiveSeries[index])
            if (value > 0)
                parts.push(qsTr("%1 %2").arg(seriesName(effectiveSeries[index], index)).arg(formatCredits(value)))
        }
        if (parts.length === 0)
            return qsTr("%1 CREDITS").arg(formatCredits(bucketTotal(row)))
        return qsTr("%1 CREDITS; %2").arg(formatCredits(bucketTotal(row))).arg(parts.join(qsTr(", ")))
    }

    function buildAccessibleSummary() {
        if (periodCount === 0)
            return qsTr("NO CREDIT SPENDING PERIODS ARE AVAILABLE.")
        const periods = []
        for (let index = 0; index < periodCount; ++index) {
            const row = chartData[index]
            periods.push(qsTr("%1: %2").arg(accessiblePeriodLabel(row)).arg(oneLineBreakdown(row)))
        }
        return qsTr("TOTAL %1 CREDITS IN %2 PERIODS. %3").arg(formatCredits(totalSpend)).arg(periodCount).arg(periods.join(qsTr("; ")))
    }

    FontMetrics {
        id: yAxisFontMetrics

        font: Theme.fontMonoTiny
    }

    Column {
        id: layout

        width: parent.width
        spacing: Metrics.spacingMd

        Column {
            width: parent.width
            spacing: Metrics.spacingXs

            Text {
                width: parent.width
                text: qsTr("SPEND BY PERIOD")
                color: Colors.foreground
                font: Theme.fontStrong
                elide: Text.ElideRight
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Text {
                id: summaryText

                width: parent.width
                text: root.visibleSummary
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }
        }

        Flow {
            width: parent.width
            height: visible ? implicitHeight : 0
            visible: root.stacked && root.effectiveSeries.length > 0
            spacing: Metrics.spacingMd
            Accessible.role: Accessible.List
            Accessible.name: qsTr("MODEL LEGEND")

            Repeater {
                model: root.effectiveSeries

                delegate: Item {
                    id: legendItem

                    required property var modelData
                    required property int index
                    readonly property string legendName: root.seriesName(modelData, index)

                    width: Math.min(root.width, legendSwatch.width + Metrics.spacingXs + legendLabel.implicitWidth)
                    height: Math.max(legendSwatch.height, legendLabel.implicitHeight)
                    Accessible.role: Accessible.ListItem
                    Accessible.name: legendName
                    Accessible.focusable: false

                    Rectangle {
                        id: legendSwatch

                        width: Metrics.spacingMd
                        height: Metrics.spacingMd
                        anchors.verticalCenter: parent.verticalCenter
                        color: root.seriesColor(legendItem.modelData, legendItem.index)
                        radius: Metrics.radiusXs
                        Accessible.ignored: true
                    }

                    Text {
                        id: legendLabel

                        anchors.left: legendSwatch.right
                        anchors.leftMargin: Metrics.spacingXs
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(implicitWidth, Math.max(0, root.width - legendSwatch.width - Metrics.spacingXs))
                        text: legendItem.legendName
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }
            }
        }

        Item {
            id: plotContainer

            width: parent.width
            height: root.plotHeight + Metrics.spacing3xl

            Item {
                id: yAxis

                objectName: "usageYAxis"
                anchors.left: parent.left
                anchors.top: parent.top
                width: root.yAxisWidth
                height: root.plotHeight

                Repeater {
                    model: 5

                    delegate: Text {
                        required property int index

                        x: 0
                        y: Math.max(0, Math.min(parent.height - implicitHeight, parent.height - (index / 4) * parent.height - implicitHeight / 2))
                        width: parent.width
                        text: root.formatAxisCredits(root.maximumValue * index / 4)
                        color: Colors.mutedForeground
                        font: Theme.fontMonoTiny
                        horizontalAlignment: Text.AlignRight
                        elide: Text.ElideLeft
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }
            }

            Flickable {
                id: chartScroll

                objectName: "usageChartScroll"
                anchors.left: yAxis.right
                anchors.leftMargin: Metrics.spacingSm
                anchors.right: parent.right
                anchors.top: parent.top
                height: plotContainer.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                contentWidth: chartCanvas.width
                contentHeight: chartCanvas.height
                ScrollBar.horizontal: StyledScrollBar {
                    policy: ScrollBar.AsNeeded
                }

                Item {
                    id: chartCanvas

                    objectName: "usageChartCanvas"
                    width: Math.max(chartScroll.width, root.periodCount * root.minimumSlotWidth)
                    height: root.plotHeight + Metrics.spacing2xl

                    Repeater {
                        model: 5

                        delegate: Rectangle {
                            required property int index

                            x: 0
                            y: root.plotHeight - (index / 4) * root.plotHeight
                            width: chartCanvas.width
                            height: index === 0 ? Metrics.borderWidth : Metrics.dividerHeight
                            color: index === 0 ? Colors.border : Colors.borderSubtle
                            Accessible.ignored: true
                        }
                    }

                    Row {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        width: parent.width
                        height: parent.height
                        spacing: Metrics.spacingNone

                        Repeater {
                            model: root.chartData

                            delegate: Item {
                                id: bucket

                                required property var modelData
                                required property int index
                                readonly property real bucketValue: root.bucketTotal(modelData)
                                readonly property real visualHeight: root.maximumValue > 0 ? bucketValue / root.maximumValue * root.plotHeight : 0

                                width: chartCanvas.width / Math.max(1, root.periodCount)
                                height: chartCanvas.height

                                Item {
                                    id: barHit

                                    objectName: "usageBar"
                                    width: Math.min(Metrics.spacing3xl, Math.max(Metrics.spacingSm, bucket.width - Metrics.spacingSm))
                                    height: root.plotHeight
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    anchors.top: parent.top
                                    activeFocusOnTab: true

                                    Accessible.role: Accessible.ListItem
                                    Accessible.name: qsTr("%1: %2 CREDITS").arg(root.accessiblePeriodLabel(bucket.modelData)).arg(root.formatCredits(bucket.bucketValue))
                                    Accessible.description: root.breakdown(bucket.modelData)
                                    Accessible.focusable: true

                                    Repeater {
                                        model: root.effectiveSeries

                                        delegate: Rectangle {
                                            id: segment

                                            required property var modelData
                                            required property int index
                                            readonly property real segmentValue: root.valueForSeries(bucket.modelData, modelData)
                                            readonly property real segmentHeight: root.maximumValue > 0 ? segmentValue / root.maximumValue * root.plotHeight : 0

                                            x: 0
                                            y: root.plotHeight - (root.maximumValue > 0 ? root.stackedValueBefore(bucket.modelData, index) / root.maximumValue * root.plotHeight : 0) - segmentHeight
                                            width: barHit.width
                                            height: segmentHeight
                                            visible: segmentValue > 0 && segmentHeight > 0
                                            color: root.seriesColor(modelData, index)
                                            Accessible.ignored: true
                                        }
                                    }

                                    Rectangle {
                                        x: -Metrics.spacingXs
                                        y: Math.max(-Metrics.spacingXs, root.plotHeight - Math.max(Metrics.minimumTargetSize, bucket.visualHeight) - Metrics.spacingXs)
                                        width: barHit.width + Metrics.spacingXs * 2
                                        height: Math.min(root.plotHeight + Metrics.spacingXs * 2, Math.max(Metrics.minimumTargetSize, bucket.visualHeight) + Metrics.spacingXs * 2)
                                        visible: barHit.activeFocus
                                        color: Colors.transparent
                                        border.width: Metrics.focusRingWidth
                                        border.color: Colors.focusRingStrong
                                        radius: Metrics.radiusXs
                                        Accessible.ignored: true
                                    }

                                    MouseArea {
                                        id: mouseArea

                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        Accessible.ignored: true
                                        onPressed: barHit.forceActiveFocus(Qt.MouseFocusReason)
                                    }

                                    Tooltip {
                                        objectName: "usageBarTooltip"
                                        parent: barHit
                                        text: root.breakdown(bucket.modelData)
                                        shown: barHit.activeFocus || mouseArea.containsMouse
                                        x: (barHit.width - width) / 2
                                        y: -implicitHeight - Metrics.spacingSm
                                        showDelay: 0
                                        maxWidth: Metrics.tooltipMaxWidth
                                    }

                                    Keys.onSpacePressed: function(event) {
                                        event.accepted = true
                                    }
                                    Keys.onReturnPressed: function(event) {
                                        event.accepted = true
                                    }
                                    Keys.onEnterPressed: function(event) {
                                        event.accepted = true
                                    }
                                    onActiveFocusChanged: {
                                        if (!activeFocus)
                                            return
                                        const left = bucket.x
                                        const right = left + bucket.width
                                        if (left < chartScroll.contentX)
                                            chartScroll.contentX = left
                                        else if (right > chartScroll.contentX + chartScroll.width)
                                            chartScroll.contentX = right - chartScroll.width
                                    }
                                }

                                Text {
                                    anchors.top: barHit.bottom
                                    anchors.topMargin: Metrics.spacingSm
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    width: parent.width
                                    text: root.compactPeriodLabel(bucket.modelData)
                                    color: barHit.activeFocus ? Colors.foreground : Colors.mutedForeground
                                    font: Theme.fontMonoTiny
                                    horizontalAlignment: Text.AlignHCenter
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    Accessible.ignored: true
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
