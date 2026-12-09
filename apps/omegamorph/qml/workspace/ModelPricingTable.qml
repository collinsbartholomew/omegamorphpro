pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Item {
    id: root

    property var modelVersion: null
    property var pricing: []
    property string title: qsTr("Pricing")
    property string description: qsTr("Video models are charged per second of generated video. Final cost depends on video duration and selected resolution.")
    property string fastModeDescription: qsTr("Fast mode gives realtime sessions lower latency and higher throughput; output quality is unchanged.")
    property string fastModeBillingNote: qsTr("Fast mode is billed as the HD tier at the fast rate; the server binds the entitlement and rate.")

    readonly property var versionRates: root.modelVersion !== null && root.modelVersion !== undefined
                                 && root.modelVersion.creditRates !== undefined && root.modelVersion.creditRates !== null
                                 && typeof root.modelVersion.creditRates.length === "number"
                                 ? root.modelVersion.creditRates : []
    // The backend bootstrap is the only source of truth for billing rates.
    // Until a snapshot arrives the registry values remain the fallback.
    readonly property double serverCreditsPerSecond: {
        const value = Number(App.billingCreditsPerSecond)
        return isFinite(value) && value > 0 ? value : 0
    }
    readonly property double serverHdMultiplier: {
        const value = Number(App.billingHdMultiplier)
        return isFinite(value) && value > 0 ? value : 0
    }
    function serverRate(fast) {
        if (root.serverCreditsPerSecond <= 0)
            return null
        if (!fast)
            return root.serverCreditsPerSecond
        if (root.serverHdMultiplier <= 0)
            return null
        return root.serverCreditsPerSecond * root.serverHdMultiplier
    }
    readonly property var sourceRows: root.list(root.versionRates).length > 0 ? root.versionRows() : root.rawRows()
    readonly property var rows: root.sourceRows
    readonly property string surfaceKey: root.modelVersion !== null && root.modelVersion !== undefined
                                         && root.modelVersion.surface !== undefined && root.modelVersion.surface !== null
                                         ? String(root.modelVersion.surface).toLowerCase() : ""
    readonly property string surfaceLabel: root.surfaceKey === "batch" ? qsTr("Batch") : qsTr("Realtime")
    readonly property string modelLabel: root.modelVersion !== null && root.modelVersion !== undefined
                                         ? text(root.modelVersion.dropdownLabel,
                                                text(root.modelVersion.title, text(root.modelVersion.id, ""))) : ""
    readonly property bool compact: width < Metrics.mobileBreakpoint
    readonly property bool showMode: root.rows.length > 1 || root.surfaceKey === "batch"
    readonly property bool hasFastRate: {
        for (let i = 0; i < root.rows.length; ++i) {
            if (root.rows[i].fast === true || root.text(root.rows[i].mode, "").toLowerCase().indexOf(qsTr("Fast mode").toLowerCase()) >= 0)
                return true
        }
        return false
    }

    implicitWidth: Metrics.contentWidthNarrow
    implicitHeight: layout.implicitHeight

    Accessible.role: Accessible.Grouping
    Accessible.name: root.title

    function text(value, fallback) {
        return value === undefined || value === null || value === "" ? fallback : String(value)
    }

    function list(value) {
        return value !== null && value !== undefined && typeof value === "object"
                && typeof value.length === "number" ? value : []
    }

    function numberOrNull(value) {
        if (value === null || value === undefined || value === "")
            return null
        const number = Number(value)
        return isFinite(number) && number > 0 ? number : null
    }

    function resolutionLabel(value) {
        const key = text(value, "").toLowerCase()
        if (key === "hd720" || key === "720p")
            return "720p"
        return text(value, "")
    }

    function creditsLabel(value) {
        const number = numberOrNull(value)
        if (number === null)
            return ""
        return number === 1 ? qsTr("1 Credit") : qsTr("%1 Credits").arg(number)
    }

    function versionRows() {
        const rows = []
        for (let i = 0; i < root.versionRates.length; ++i) {
            const rate = root.versionRates[i]
            const resolution = root.resolutionLabel(rate.resolution)
            const standard = root.numberOrNull(rate.standardCreditsPerSecond)
            if (standard !== null) {
                const serverStandard = root.serverRate(false)
                rows.push({
                    mode: root.surfaceLabel,
                    resolution: resolution,
                    credits: serverStandard !== null ? serverStandard : standard,
                    unit: qsTr("credits/sec"),
                    fast: false
                })
            }
            const fast = root.numberOrNull(rate.fastCreditsPerSecond)
            if (fast !== null) {
                const serverFast = root.serverRate(true)
                rows.push({
                    mode: qsTr("%1 · %2").arg(root.surfaceLabel.length > 0 ? root.surfaceLabel : qsTr("Realtime"), qsTr("Fast mode")),
                    resolution: resolution,
                    credits: serverFast !== null ? serverFast : fast,
                    unit: qsTr("credits/sec"),
                    fast: true
                })
            }
        }
        return rows
    }

    function rawRows() {
        const rows = []
        for (let i = 0; i < root.list(root.pricing).length; ++i) {
            const item = root.list(root.pricing)[i]
            if (item === null || typeof item !== "object")
                continue
            const rawMode = root.text(item.mode, root.surfaceLabel)
            const fast = rawMode.toLowerCase().indexOf(qsTr("Fast mode").toLowerCase()) >= 0
            const credits = root.numberOrNull(item.credits !== undefined ? item.credits : item.standardCreditsPerSecond)
            if (credits === null)
                continue
            const serverCredits = root.serverRate(fast)
            rows.push({
                mode: fast ? qsTr("%1 · %2").arg(root.surfaceLabel.length > 0 ? root.surfaceLabel : qsTr("Realtime"), qsTr("Fast mode")) : rawMode,
                resolution: root.resolutionLabel(item.resolution),
                credits: serverCredits !== null ? serverCredits : credits,
                unit: root.text(item.unit, qsTr("per 1s")),
                fast: fast
            })
        }
        return rows
    }

    function rowAccessibleName(row) {
        const parts = []
        if (root.showMode)
            parts.push(qsTr("Mode %1").arg(row.mode))
        else
            parts.push(qsTr("Resolution %1").arg(row.resolution))
        parts.push(qsTr("%1 %2 %3").arg(root.creditsLabel(row.credits), qsTr("per second"), row.unit))
        return parts.join(", ")
    }

    ColumnLayout {
        id: layout

        anchors.fill: parent
        spacing: Metrics.spacingMd

        SectionHeader {
            Layout.fillWidth: true
            title: root.title
        }

        EmptyState {
            Layout.fillWidth: true
            visible: root.rows.length === 0
            framed: false
            title: qsTr("Pricing unavailable")
            body: qsTr("No credit rates are published for this model version.")
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            visible: root.rows.length > 0
            spacing: Metrics.spacingNone

            Repeater {
                model: root.rows

                Rectangle {
                    id: priceRow

                    required property var modelData
                    required property int index
                    readonly property var row: modelData

                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    implicitHeight: rowContent.implicitHeight + 2 * Metrics.spacingMd
                    color: Colors.background
                    border.width: Metrics.borderWidth
                    border.color: Colors.border
                    radius: index === 0 ? Metrics.radiusBase : 0

                    Accessible.role: Accessible.Grouping
                    Accessible.name: root.rowAccessibleName(row)

                    RowLayout {
                        id: rowContent

                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: Metrics.spacingLg
                        anchors.rightMargin: Metrics.spacingLg
                        spacing: Metrics.spacingLg

                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            spacing: Metrics.spacingXs

                            Text {
                                Layout.fillWidth: true
                                text: root.showMode ? qsTr("Mode") : qsTr("Resolution")
                                color: Colors.mutedForeground
                                font: Theme.fontSmall
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                                Accessible.ignored: true
                            }
                            Text {
                                Layout.fillWidth: true
                                text: root.showMode ? priceRow.row.mode : priceRow.row.resolution
                                color: Colors.foreground
                                font: Theme.fontBody
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                                Accessible.ignored: true
                            }
                        }

                        Rectangle {
                            Layout.preferredWidth: Metrics.dividerHeight
                            Layout.preferredHeight: Metrics.spacing4xl
                            Layout.fillHeight: true
                            color: Colors.border
                            Accessible.ignored: true
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            spacing: Metrics.spacingXs

                            Text {
                                Layout.fillWidth: true
                                text: root.showMode ? priceRow.row.resolution : qsTr("Price")
                                color: Colors.mutedForeground
                                font: Theme.fontSmall
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                                Accessible.ignored: true
                            }
                            Text {
                                Layout.fillWidth: true
                                text: root.creditsLabel(priceRow.row.credits)
                                color: Colors.foreground
                                font: Theme.fontStrong
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                                Accessible.ignored: true
                            }
                            Text {
                                Layout.fillWidth: true
                                visible: priceRow.row.unit.length > 0
                                text: priceRow.row.unit
                                color: Colors.mutedForeground
                                font: Theme.fontSmall
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                                Accessible.ignored: true
                            }
                        }
                    }
                }
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.rows.length > 0 && root.description.length > 0
            text: root.description
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasFastRate && root.fastModeDescription.length > 0
            text: root.fastModeDescription
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasFastRate && root.fastModeBillingNote.length > 0
            text: root.fastModeBillingNote
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
        }
    }
}
