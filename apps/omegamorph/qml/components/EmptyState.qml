import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    property string title: ""
    property string body: ""
    property string actionText: ""
    property bool framed: true
    property bool actionBusy: false
    property int padding: Metrics.spacing2xl
    property real maximumContentWidth: 480
    property color titleColor: Colors.foreground
    property color bodyColor: Colors.mutedForeground

    signal action()

    implicitWidth: 320
    implicitHeight: stateColumn.implicitHeight + padding * 2

    Accessible.role: Accessible.Grouping
    Accessible.name: title.length > 0 ? title : body
    Accessible.description: body
    Accessible.focusable: false

    Rectangle {
        anchors.fill: parent
        visible: root.framed
        color: Colors.transparent
        border.color: Colors.border
        border.width: 1
        radius: Metrics.radiusBase
        Accessible.ignored: true
    }

    ColumnLayout {
        id: stateColumn

        anchors.centerIn: parent
        width: Math.min(root.maximumContentWidth, Math.max(0, parent.width - root.padding * 2))
        spacing: Metrics.spacingSm

        Text {
            Layout.fillWidth: true
            visible: root.title.length > 0
            text: root.title
            color: root.titleColor
            font: Theme.fontTitle
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            Layout.bottomMargin: root.actionText.length > 0 ? Metrics.spacingSm : 0
            visible: root.body.length > 0
            text: root.body
            color: root.bodyColor
            font: Theme.fontBody
            lineHeight: 1.4
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Button {
            id: actionButton

            Layout.alignment: Qt.AlignHCenter
            Layout.minimumHeight: 44
            visible: root.actionText.length > 0
            enabled: !root.actionBusy
            implicitWidth: Math.min(280, Math.max(88, actionLabel.implicitWidth + Metrics.spacing2xl))
            implicitHeight: 44
            padding: 0
            focusPolicy: Qt.StrongFocus
            Accessible.role: Accessible.Button
            Accessible.name: root.actionText
            Accessible.description: root.actionBusy ? qsTr("Busy") : ""

            background: Rectangle {
                color: !actionButton.enabled ? Colors.mutedSurface : actionButton.down || actionButton.hovered ? Colors.accentHover : Colors.accent
                border.color: actionButton.activeFocus ? Colors.foreground : Colors.accent
                border.width: actionButton.activeFocus ? 2 : 1
                radius: Metrics.radiusFull
            }

            contentItem: Text {
                id: actionLabel

                text: root.actionText
                color: actionButton.enabled ? Colors.textOnAccent : Colors.mutedForeground
                font: Theme.fontButton
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }

            onClicked: root.action()
        }
    }
}
