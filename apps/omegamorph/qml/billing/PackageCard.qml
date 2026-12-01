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
    signal packageChosen(string packageKey)

    function formatNumber(value, maximumDecimals) {
        const numeric = Number(value)
        if (!isFinite(numeric))
            return "0"
        const decimals = Math.max(0, maximumDecimals)
        const factor = Math.pow(10, decimals)
        const rounded = Math.round(numeric * factor) / factor
        return rounded.toLocaleString(Qt.locale(), "f", Math.abs(rounded % 1) > 0 ? decimals : 0)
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

    objectName: root.customPack ? "billingCustomPackageCard" : "billingPackageCard_" + root.packageKey
    implicitHeight: contentColumn.implicitHeight + topPadding + bottomPadding
    leftPadding: Metrics.cardPaddingCompact
    rightPadding: Metrics.cardPaddingCompact
    topPadding: Metrics.cardPaddingCompact
    bottomPadding: Metrics.cardPaddingCompact
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    Accessible.role: Accessible.RadioButton
    Accessible.name: qsTr("%1, %2, %3").arg(root.packageName, root.creditsText, root.priceText)
    Accessible.description: root.customPack ? qsTr("Custom checkout is unavailable with the current billing service") : ""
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
            color: root.enabled ? Colors.textSecondary : Colors.disabledForeground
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
