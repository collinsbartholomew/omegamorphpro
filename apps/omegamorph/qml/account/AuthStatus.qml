import OmegaMorph
import QtQuick

Rectangle {
    id: root

    property string message: ""
    property string kind: "info"
    readonly property color stateColor: root.kind === "error" ? Colors.destructive
                                       : root.kind === "success" ? Colors.success
                                       : root.kind === "warning" ? Colors.warning : Colors.info
    readonly property color stateBackground: root.kind === "error" ? Colors.errorMuted
                                            : root.kind === "success" ? Colors.successMuted
                                            : root.kind === "warning" ? Colors.warningMuted : Colors.infoMuted

    implicitWidth: Metrics.contentWidthNarrow
    implicitHeight: messageText.implicitHeight + Metrics.spacingMd * 2
    visible: root.message.length > 0
    color: root.stateBackground
    border.color: root.stateColor
    border.width: Metrics.borderWidth
    radius: Metrics.radiusMd

    Accessible.role: Accessible.StatusBar
    Accessible.name: root.message

    Text {
        id: messageText

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: Metrics.spacingMd
        anchors.rightMargin: Metrics.spacingMd
        text: root.message
        color: root.stateColor
        font: Theme.fontSmall
        lineHeight: Theme.leadingNormal
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        Accessible.ignored: true
    }
}
