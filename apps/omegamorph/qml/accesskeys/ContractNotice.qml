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
            : qsTr("THE RUST SERVICE SUPPORTS PRODUCT-LICENSE ACTIVATION, LOOKUP, AND STATUS ONLY. IT HAS NO PRODUCTION CONTRACT FOR GENERIC API-KEY LISTS, CREATION, EDITING, DELETION OR REVOCATION, CREDIT QUOTAS, RESET PERIODS, PER-KEY USAGE, OR MANAGEMENT KEYS. THOSE OPERATIONS ARE UNAVAILABLE AND ARE NEVER ATTEMPTED.")

    objectName: "accessKeysContractNotice"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("GENERIC API-KEY ADMINISTRATION UNAVAILABLE")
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
                    text: qsTr("GENERIC API-KEY ADMINISTRATION UNAVAILABLE")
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
                    Accessible.name: qsTr("BACKEND CONTRACT LIMITATION")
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
                text: qsTr("DEVELOPMENT OR ADMINISTRATIVE KEY ISSUANCE IS ALSO EXCLUDED; NO ADMINISTRATOR CREDENTIAL IS COLLECTED OR SENT.")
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
