pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Card {
    id: root

    property var licenseController: License
    readonly property string adminUnavailableReason: root.licenseController !== null
            && root.licenseController.genericKeyAdminUnavailableReason !== undefined
            ? String(root.licenseController.genericKeyAdminUnavailableReason) : ""
    readonly property string reason: adminUnavailableReason.length > 0
            ? adminUnavailableReason
            : qsTr("The Rust service supports product-license activation, lookup, and status only. It has no production contract for generic API-key lists, creation, editing, deletion or revocation, credit quotas, reset periods, per-key usage, or management keys. Those operations are unavailable and are never attempted.")

    objectName: "accessKeysContractNotice"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("Generic API-key administration unavailable")
    Accessible.description: root.reason

    RowLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingMd

        Icon {
            name: "warning"
            size: Metrics.iconMd
            color: Colors.warning
            Layout.alignment: Qt.AlignTop
            Accessible.ignored: true
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingSm

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Generic API-key administration unavailable")
                    color: Colors.foreground
                    font: Theme.fontStrong
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Badge {
                    text: qsTr("CONTRACT")
                    variant: "outline"
                    maxWidth: Metrics.contentWidthNarrow
                    Accessible.name: qsTr("Backend contract limitation")
                }
            }

            Text {
                Layout.fillWidth: true
                text: root.reason
                color: Colors.mutedForeground
                font: Theme.fontBody
                lineHeight: Theme.leadingNormal
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("Development or administrative key issuance is also excluded; no administrator credential is collected or sent.")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                lineHeight: Theme.leadingNormal
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }
        }
    }
}
