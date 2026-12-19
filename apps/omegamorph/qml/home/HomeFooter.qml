pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Item {
    id: root

    property bool compact: root.width < Metrics.breakpointSm
    readonly property int buttonTargetHeight: root.compact ? Metrics.minimumTouchTarget : -1
    readonly property bool stackActions: root.width < contactButton.implicitWidth
                                                       + accessKeysButton.implicitWidth
                                                       + Metrics.spacingSm

    signal contactRequested()
    signal accessKeysRequested()

    implicitWidth: Metrics.contentWidth
    implicitHeight: footerLayout.implicitHeight + 2 * Metrics.spacingXl

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("FOOTER")

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: Metrics.dividerHeight
        color: Colors.borderSubtle
        Accessible.ignored: true
    }

    GridLayout {
        id: footerLayout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        columns: root.compact ? 1 : 2
        columnSpacing: Metrics.spacingLg
        rowSpacing: Metrics.spacingMd

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingSm

            BrandMark {
                Layout.preferredWidth: Metrics.iconSm
                Layout.preferredHeight: Metrics.iconSm
                Layout.alignment: Qt.AlignVCenter
                size: Metrics.iconSm
                letter: "OM"
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("© 2026 DECART AI PLATFORM. POWERED BY CUTTING-EDGE AI TECHNOLOGY.")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                horizontalAlignment: root.compact ? Text.AlignHCenter : Text.AlignLeft
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.name: text
            }
        }

        GridLayout {
            Layout.fillWidth: root.compact
            Layout.alignment: root.compact ? Qt.AlignHCenter : Qt.AlignRight
            columns: root.stackActions ? 1 : 2
            columnSpacing: Metrics.spacingSm
            rowSpacing: Metrics.spacingSm

            GhostButton {
                id: contactButton

                Layout.alignment: Qt.AlignHCenter
                Layout.preferredHeight: root.buttonTargetHeight >= 0 ? root.buttonTargetHeight : implicitHeight
                objectName: "footerContactButton"
                compact: true
                text: qsTr("CONTACT US")
                accessibleName: qsTr("CONTACT US")
                onClicked: root.contactRequested()
            }

            GhostButton {
                id: accessKeysButton

                Layout.alignment: Qt.AlignHCenter
                Layout.preferredHeight: root.buttonTargetHeight >= 0 ? root.buttonTargetHeight : implicitHeight
                objectName: "footerAccessKeysButton"
                compact: true
                text: qsTr("API KEYS")
                accessibleName: qsTr("OPEN API KEYS")
                onClicked: root.accessKeysRequested()
            }
        }
    }
}
