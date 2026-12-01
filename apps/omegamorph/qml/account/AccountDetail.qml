import OmegaMorph
import QtQuick
import QtQuick.Layouts

Item {
    id: root

    property string label: ""
    property string value: ""
    property string emptyValue: qsTr("Not provided")
    readonly property string displayValue: root.value.trim().length > 0 ? root.value : root.emptyValue

    implicitWidth: Metrics.contentWidthNarrow / 2
    implicitHeight: layout.implicitHeight

    Accessible.role: Accessible.StaticText
    Accessible.name: qsTr("%1: %2").arg(root.label).arg(root.displayValue)

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Metrics.spacing2xs

        Text {
            Layout.fillWidth: true
            text: root.label
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            text: root.displayValue
            color: Colors.foreground
            font: Theme.fontBody
            wrapMode: Text.WrapAnywhere
            textFormat: Text.PlainText
            Accessible.ignored: true
        }
    }
}
