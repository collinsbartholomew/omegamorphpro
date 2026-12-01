import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "UsageChartVisual"
    visible: true
    width: 800
    height: 600

    function findByObjectName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.objectName === name)
            return item
        const entries = item.data !== undefined && item.data !== null ? item.data : item.children
        if (entries !== undefined && entries !== null) {
            for (let index = 0; index < entries.length; ++index) {
                const match = findByObjectName(entries[index], name)
                if (match !== null)
                    return match
            }
        }
        return null
    }

    function findByAccessibleName(item, name) {
        if (item === null || item === undefined)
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

    function test_chart_renders_spending_and_axis() {
        const chart = createTemporaryObject(Qt.createComponent("../../qml/usage/UsageChart.qml"), root, {
            width: 720,
            chartData: [
                { label: "2026-11-24", spend: 125.5, lucy: 75.5, restyle: 50 },
                { label: "2026-11-25", spend: 275, lucy: 125, restyle: 150 },
                { label: "2026-11-26", spend: 300, lucy: 175, restyle: 125 }
            ],
            chartSeries: [
                { id: "lucy", dataKey: "lucy", name: "Lucy" },
                { id: "restyle", dataKey: "restyle", name: "Restyle" }
            ],
            stacked: true,
            totalSpend: 700.5,
            groupBy: "day"
        })
        verify(chart !== null)
        compare(chart.maximumValue, 300)
        compare(chart.periodCount, 3)
        compare(chart.yAxisWidth > 0, true)
        waitForRendering(chart)

        const scroller = findByObjectName(chart, "usageChartScroll")
        verify(scroller !== null && scroller.width > 0 && scroller.height > 0)
        compare(scroller.clip, true)
        const axis = findByObjectName(chart, "usageYAxis")
        verify(axis !== null && axis.width > 0)
        const bar = findByObjectName(chart, "usageBar")
        verify(bar !== null && bar.width > 0 && bar.height > 0)
        verify(bar.width >= Metrics.minimumTouchTarget,
               "bar hit target below touch minimum: " + bar.width)

        // Y-axis evidence: the five gridline labels must carry the formatted
        // axis credits for 0%, 25%, 50%, 75% and 100% of the maximum.
        const expectedAxis = ["0", "75", "150", "225", "300"]
        const axisLabels = []
        for (let index = 0; index < axis.children.length; ++index) {
            const label = axis.children[index]
            if (label.text !== undefined)
                axisLabels.push(label.text)
        }
        compare(axisLabels.length, 5)
        for (let index = 0; index < expectedAxis.length; ++index)
            compare(axisLabels[index], expectedAxis[index],
                    "y-axis label " + index + " does not carry its formatted value")

        // Legend evidence: one swatch per series in palette order.
        const legend = findByAccessibleName(chart, "Model legend")
        verify(legend !== null)
        const legendItems = []
        for (let index = 0; index < legend.children.length; ++index) {
            const entry = legend.children[index]
            if (entry.Accessible !== undefined && entry.Accessible !== null
                    && entry.Accessible.role === Accessible.ListItem)
                legendItems.push(entry)
        }
        compare(legendItems.length, 2)
        const palette = [Colors.chart1, Colors.chart2]
        for (let index = 0; index < 2; ++index) {
            const swatch = legendItems[index].children[0]
            compare(swatch.color, palette[index], "legend swatch " + index + " color")
        }

        // Segment evidence: the first bucket (Lucy 75.5, Restyle 50) must render
        // stacked segments proportional to the 300 maximum.
        const segments = []
        for (let index = 0; index < bar.children.length; ++index) {
            const segment = bar.children[index]
            if (segment.index !== undefined && segment.color !== undefined)
                segments.push(segment)
        }
        compare(segments.length, 2)
        const plotHeight = chart.plotHeight
        verify(Math.abs(segments[0].height - 75.5 / chart.maximumValue * plotHeight) <= 0.01,
               "lucy segment height not proportional: " + segments[0].height)
        verify(Math.abs(segments[1].height - 50 / chart.maximumValue * plotHeight) <= 0.01,
               "restyle segment height not proportional: " + segments[1].height)
        compare(segments[0].color, chart.chartColors[0], "lucy segment color")
        compare(segments[1].color, chart.chartColors[1], "restyle segment color")

        compare(chart.visibleSummary, "700.5 credits across 3 periods")
        verify(chart.accessibleSummary.indexOf("Total 700.5 credits in 3 periods") === 0,
               "accessible summary missing totals: " + chart.accessibleSummary)

        const image = grabImage(chart)
        verify(image.width > 0 && image.height > 0)
        image.save("/tmp/omegamorph-usage-chart.png")
    }

    function test_chart_scrolls_when_periods_exceed_viewport() {
        const manyPeriods = []
        for (let index = 0; index < 12; ++index)
            manyPeriods.push({ label: "2026-12-" + (index + 1), spend: 10 * (index + 1) })
        const chart = createTemporaryObject(Qt.createComponent("../../qml/usage/UsageChart.qml"), root, {
            width: 320,
            chartData: manyPeriods,
            stacked: false,
            totalSpend: 780
        })
        verify(chart !== null)
        waitForRendering(chart)
        const scroller = findByObjectName(chart, "usageChartScroll")
        verify(scroller !== null)
        // 12 periods at the minimum slot width must overflow a 320px viewport
        // and horizontally scroll inside a clipped canvas.
        compare(scroller.contentWidth >= 12 * chart.minimumSlotWidth, true)
        verify(scroller.contentWidth > scroller.width + 1,
               "many-period chart does not scroll: " + scroller.contentWidth
               + " <= " + scroller.width)
        compare(scroller.clip, true)
        const bars = []
        const bar = findByObjectName(chart, "usageBar")
        verify(bar !== null && bar.width >= Metrics.minimumTouchTarget,
               "bar target below touch minimum in dense chart")
    }
}
