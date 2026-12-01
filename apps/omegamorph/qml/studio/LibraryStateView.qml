pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Rectangle {
    id: root

    property string kind: "empty"
    property string title: ""
    property string body: ""
    property string actionText: ""
    property string secondaryActionText: ""
    property bool framed: true
    property int padding: Metrics.spacing2xl

    signal action()
    signal secondaryAction()

    implicitWidth: Metrics.dialogWidthSmall
    implicitHeight: Math.max(Metrics.spacing6xl + Metrics.spacing3xl, content.implicitHeight + root.padding * 2)
    color: Colors.transparent
    border.width: root.framed ? Metrics.borderWidth : 0
    border.color: root.kind === "error" ? Colors.destructiveMuted : Colors.border
    radius: Metrics.radiusBase

    Accessible.role: root.kind === "error" ? Accessible.AlertMessage : Accessible.Grouping
    Accessible.name: root.title
    Accessible.description: root.body
    Accessible.focusable: false

    ColumnLayout {
        id: content

        anchors.centerIn: parent
        width: Math.min(Metrics.contentWidthNarrow, Math.max(0, parent.width - root.padding * 2))
        spacing: Metrics.spacingMd

        BusyIndicator {
            Layout.alignment: Qt.AlignHCenter
            visible: root.kind === "loading"
            running: visible
            size: Metrics.iconXl
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: text.length > 0
            text: root.title
            color: root.kind === "error" ? Colors.destructive : Colors.foreground
            font: Theme.fontTitle
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: text.length > 0
            text: root.body
            color: Colors.mutedForeground
            font: Theme.fontBody
            lineHeight: Theme.leadingNormal
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        RowLayout {
            Layout.alignment: Qt.AlignHCenter
            Layout.topMargin: root.actionText.length > 0 || root.secondaryActionText.length > 0 ? Metrics.spacingSm : 0
            visible: root.actionText.length > 0 || root.secondaryActionText.length > 0
            spacing: Metrics.spacingSm

            SecondaryButton {
                visible: root.secondaryActionText.length > 0
                text: root.secondaryActionText
                implicitHeight: Metrics.minimumTouchTarget
                Accessible.name: text
                onClicked: root.secondaryAction()
            }

            PrimaryButton {
                visible: root.actionText.length > 0
                text: root.actionText
                implicitHeight: Metrics.minimumTouchTarget
                Accessible.name: text
                onClicked: root.action()
            }
        }
    }
}
