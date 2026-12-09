import OmegaMorph
import QtQuick

Rectangle {
    id: root

    property string text: ""
    property string variant: "default"
    property real maxWidth: 260
    readonly property bool secondary: variant === "secondary"
    readonly property bool destructive: variant === "destructive"
    readonly property bool outlined: variant === "outline"

    implicitWidth: Math.min(maxWidth, label.implicitWidth + 2 * Metrics.spacingSm + 2 * border.width)
    implicitHeight: Math.max(Metrics.badgeHeight, label.implicitHeight + Metrics.spacingXs + 2 * border.width)
    width: implicitWidth
    height: implicitHeight
    color: secondary ? Colors.secondary
            : destructive ? Colors.errorMuted
            : outlined ? Colors.transparent : Colors.primary
    border.width: Metrics.borderWidth
    border.color: outlined ? Colors.border : Colors.transparent
    radius: Metrics.radiusFull
    clip: true

    Accessible.role: Accessible.StaticText
    Accessible.name: root.text

    Text {
        id: label

        anchors.centerIn: parent
        width: Math.min(implicitWidth, Math.max(0, Math.min(root.maxWidth, root.width) - 2 * Metrics.spacingSm - 2 * root.border.width))
        text: root.text
        textFormat: Text.PlainText
        color: root.destructive ? Colors.error
                : root.secondary || root.outlined ? Colors.foreground : Colors.textOnPrimary
        font.family: Theme.fontSmall.family
        font.pixelSize: Theme.fontSmall.pixelSize
        font.weight: Theme.fontWeightMedium
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        Accessible.ignored: true
    }
}
