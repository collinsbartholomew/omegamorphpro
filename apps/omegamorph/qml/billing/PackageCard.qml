pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts

Controls.Button {
    id: root

    property var packageData: ({})
    property bool customPack: false
    property bool selected: false
    property real customAmountUsd: 0
    property real savingsPercent: 0
    property string customUnavailableReason: ""
    signal packageChosen(string packageKey)

    // Bootstrap billing rates are the only source for generation-time
    // estimates. Without a server rate the estimate is omitted rather than
    // guessed, so the card never promises time the server did not price.
    readonly property double serverCreditsPerSecond: {
        const value = Number(App.billingCreditsPerSecond)
        return isFinite(value) && value > 0 ? value : 0
    }
    readonly property double serverHdMultiplier: {
        const value = Number(App.billingHdMultiplier)
        return isFinite(value) && value > 0 ? value : 0
    }
    readonly property double packageCredits: {
        const value = Number(root.packageData.credits)
        return isFinite(value) && value > 0 ? value : 0
    }
    readonly property bool estimateAvailable: !root.customPack && root.packageCredits > 0
            && root.serverCreditsPerSecond > 0
    readonly property double estimateMinutes: root.estimateAvailable
            ? root.packageCredits / root.serverCreditsPerSecond / 60 : -1
    readonly property double hdEstimateMinutes: root.estimateAvailable && root.serverHdMultiplier > 1
            ? root.estimateMinutes / root.serverHdMultiplier : -1

    function formatNumber(value, maximumDecimals) {
        const numeric = Number(value)
        if (!isFinite(numeric))
            return "0"
        const decimals = Math.max(0, maximumDecimals)
        const factor = Math.pow(10, decimals)
        const rounded = Math.round(numeric * factor) / factor
        return rounded.toLocaleString(Qt.locale(), "f", Math.abs(rounded % 1) > 0 ? decimals : 0)
    }

    // Reference duration format: floor minutes, then compact "1h 23m" past an
    // hour, with no approximation prefix.
    function formatDuration(totalMinutes) {
        const total = Math.floor(Number(totalMinutes))
        if (!isFinite(total) || total < 0)
            return ""
        if (total < 60)
            return qsTr("%1 min").arg(total)
        const hours = Math.floor(total / 60)
        const minutes = total % 60
        return minutes > 0 ? qsTr("%1h %2m").arg(hours).arg(minutes) : qsTr("%1h").arg(hours)
    }

    readonly property string packageKey: root.customPack ? "custom" : String(root.packageData.key || "")
    readonly property string packageName: root.customPack ? qsTr("Custom amount") : String(root.packageData.name || root.packageKey)
    readonly property string creditsText: root.customPack
            ? qsTr("Whole-dollar purchase")
            : qsTr("%1 credits").arg(formatNumber(root.packageData.credits, 2))
    readonly property string priceText: root.customPack
            ? root.customAmountUsd > 0 ? qsTr("%1 USD").arg(formatNumber(root.customAmountUsd, 2)) : qsTr("Set an amount below")
            : qsTr("%1 USD").arg(formatNumber(root.packageData.price_usd, 2))
    readonly property string localPriceText: !root.customPack && Number(root.packageData.price_ngn_kobo) > 0
            ? qsTr("%1 NGN").arg(formatNumber(Number(root.packageData.price_ngn_kobo) / 100, 2)) : ""
    readonly property string estimateText: root.estimateMinutes >= 0
            ? qsTr("About %1 of generation").arg(root.formatDuration(root.estimateMinutes)) : ""
    readonly property string hdEstimateText: root.hdEstimateMinutes >= 0
            ? qsTr("About %1 at the HD rate").arg(root.formatDuration(root.hdEstimateMinutes)) : ""
    readonly property string savingsText: !root.customPack && root.savingsPercent > 0
            ? qsTr("Save %1%").arg(Math.round(root.savingsPercent)) : ""
    readonly property string accessibleLabel: {
        const parts = [root.packageName, root.creditsText, root.priceText]
        if (root.estimateText.length > 0)
            parts.push(root.estimateText)
        if (root.hdEstimateText.length > 0)
            parts.push(root.hdEstimateText)
        if (root.savingsText.length > 0)
            parts.push(root.savingsText)
        return parts.join(", ")
    }
    readonly property string customUnavailableText: root.customUnavailableReason.length > 0
            ? root.customUnavailableReason
            : qsTr("Custom checkout is unavailable with the current billing service")

    objectName: root.customPack ? "billingCustomPackageCard" : "billingPackageCard_" + root.packageKey
    implicitHeight: contentColumn.implicitHeight + topPadding + bottomPadding
    leftPadding: Metrics.cardPaddingCompact
    rightPadding: Metrics.cardPaddingCompact
    topPadding: Metrics.cardPaddingCompact
    bottomPadding: Metrics.cardPaddingCompact
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    // A plain Controls.Button only answers Space, so Return and Enter are wired
    // explicitly: every keyboard activation key must select the package.
    function activateFromKeyboard() {
        if (!root.enabled)
            return false
        root.packageChosen(root.packageKey)
        return true
    }

    Keys.onReturnPressed: function(event) {
        if (!event.isAutoRepeat)
            event.accepted = root.activateFromKeyboard()
        else
            event.accepted = root.enabled
    }

    Keys.onEnterPressed: function(event) {
        if (!event.isAutoRepeat)
            event.accepted = root.activateFromKeyboard()
        else
            event.accepted = root.enabled
    }

    Accessible.role: Accessible.RadioButton
    Accessible.name: root.accessibleLabel
    Accessible.description: root.customPack ? root.customUnavailableText : ""
    Accessible.focusable: root.enabled
    Accessible.checkable: true
    Accessible.checked: root.selected

    onClicked: root.packageChosen(root.packageKey)

    background: Rectangle {
        color: !root.enabled ? Colors.surfaceDisabled
                : root.selected ? Colors.surfaceSelected
                : root.down ? Colors.surfaceActive
                : root.hovered ? Colors.surfaceHover : Colors.background
        border.width: root.activeFocus || root.selected ? Metrics.borderWidthStrong : Metrics.borderWidth
        border.color: root.activeFocus ? Colors.focusRingStrong : root.selected ? Colors.accent : Colors.border
        radius: Metrics.radiusBase
    }

    contentItem: ColumnLayout {
        id: contentColumn

        spacing: Metrics.spacingSm

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingSm

            Text {
                Layout.fillWidth: true
                text: root.packageName
                color: root.enabled ? Colors.foreground : Colors.disabledForeground
                font: Theme.fontStrong
                wrapMode: Text.WordWrap
                maximumLineCount: 2
                elide: Text.ElideRight
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Badge {
                visible: !root.customPack && root.packageData.popular === true
                text: qsTr("Popular")
                variant: "secondary"
                Accessible.ignored: true
            }

            Badge {
                visible: root.savingsText.length > 0
                text: root.savingsText
                variant: "outline"
                maxWidth: Metrics.contentWidthNarrow / 4
                Accessible.name: qsTr("%1 compared with the smallest package").arg(root.savingsText)
            }
        }

        Text {
            Layout.fillWidth: true
            text: root.creditsText
            color: root.enabled ? Colors.foreground : Colors.disabledForeground
            font: Theme.fontTitle
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            text: root.priceText
            color: root.enabled ? Colors.mutedForeground : Colors.disabledForeground
            font: Theme.fontBody
            elide: Text.ElideRight
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: root.localPriceText.length > 0
            text: root.localPriceText
            color: Colors.mutedForeground
            font: Theme.fontSmall
            elide: Text.ElideRight
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: root.estimateText.length > 0
            text: root.estimateText
            color: Colors.textSecondary
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: root.hdEstimateText.length > 0
            text: root.hdEstimateText
            color: Colors.textSecondary
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: root.customPack
            text: qsTr("Selection only; checkout is contract-disabled")
            color: Colors.warning
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }
    }
}