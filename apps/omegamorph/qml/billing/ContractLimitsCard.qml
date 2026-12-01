pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Card {
    id: root

    property var billing: Billing
    readonly property var limitations: [
        {
            "title": qsTr("Automatic top-up"),
            "reason": root.billing.autoTopUpUnavailableReason,
            "visible": !root.billing.autoTopUpSupported
        },
        {
            "title": qsTr("Hosted invoices"),
            "reason": qsTr("Hosted invoices are not available with this billing service."),
            "visible": true
        },
        {
            "title": qsTr("Stripe billing portal and receipts"),
            "reason": root.billing.billingPortalUnavailableReason,
            "visible": !root.billing.billingPortalSupported || !root.billing.receiptsSupported
        },
        {
            "title": qsTr("Self-service refunds"),
            "reason": root.billing.refundsUnavailableReason,
            "visible": !root.billing.refundsSupported
        }
    ]

    objectName: "billingContractLimits"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("Billing service limitations")
    Accessible.description: qsTr("Unsupported billing capabilities are disabled by the current service contract")

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingMd

        Text {
            Layout.fillWidth: true
            text: qsTr("Billing service limits")
            color: Colors.foreground
            font: Theme.fontTitle
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }

        Text {
            Layout.fillWidth: true
            text: qsTr("These capabilities are not part of the current payment contract. No settings, invoices, receipts, portal sessions, or refunds are created locally.")
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Repeater {
            model: root.limitations

            delegate: Rectangle {
                id: limitation

                required property var modelData
                required property int index

                Layout.fillWidth: true
                visible: modelData.visible === true
                implicitHeight: visible ? limitationLayout.implicitHeight + 2 * Metrics.spacingMd : 0
                color: Colors.secondary
                border.color: Colors.border
                border.width: Metrics.borderWidth
                radius: Metrics.radiusMd
                opacity: Theme.disabledOpacity
                Accessible.role: Accessible.Grouping
                Accessible.name: modelData.title
                Accessible.description: qsTr("Contract disabled. %1").arg(modelData.reason)

                ColumnLayout {
                    id: limitationLayout

                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Metrics.spacingMd
                    spacing: Metrics.spacingXs

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacingSm

                        Text {
                            Layout.fillWidth: true
                            text: limitation.modelData.title
                            color: Colors.foreground
                            font: Theme.fontStrong
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                            Accessible.ignored: true
                        }

                        Badge {
                            text: qsTr("Contract disabled")
                            variant: "outline"
                            maxWidth: Metrics.contentWidthNarrow / 2
                            Accessible.ignored: true
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: limitation.modelData.reason
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }
            }
        }
    }
}
