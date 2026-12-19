pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Card {
    id: root

    property var billing: Billing
    readonly property var limitations: [
        {
            "title": qsTr("AUTOMATIC TOP-UP"),
            "reason": root.billing.autoTopUpUnavailableReason,
            "visible": !root.billing.autoTopUpSupported
        },
        {
            "title": qsTr("HOSTED INVOICES"),
            "reason": qsTr("HOSTED INVOICES AND RECEIPTS ARE NOT AVAILABLE WITH THIS BILLING SERVICE."),
            "visible": !root.billing.receiptsSupported
        },
        {
            "title": qsTr("HOSTED BILLING PORTAL"),
            "reason": root.billing.billingPortalUnavailableReason,
            "visible": !root.billing.billingPortalSupported
        },
        {
            "title": qsTr("SELF-SERVICE REFUNDS"),
            "reason": root.billing.refundsUnavailableReason,
            "visible": !root.billing.refundsSupported
        }
    ]

    objectName: "billingContractLimits"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("BILLING SERVICE LIMITATIONS")
    Accessible.description: qsTr("UNSUPPORTED BILLING CAPABILITIES ARE DISABLED BY THE CURRENT SERVICE CONTRACT")

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingMd

        Text {
            Layout.fillWidth: true
            text: qsTr("BILLING SERVICE LIMITS")
            color: Colors.foreground
            font: Theme.fontTitle
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }

        Text {
            Layout.fillWidth: true
            text: qsTr("THESE CAPABILITIES ARE NOT PART OF THE CURRENT PAYMENT CONTRACT. NO SETTINGS, INVOICES, RECEIPTS, PORTAL SESSIONS, OR REFUNDS ARE CREATED LOCALLY.")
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
                Accessible.description: qsTr("CONTRACT DISABLED. %1").arg(modelData.reason)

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
                            text: qsTr("CONTRACT DISABLED")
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
