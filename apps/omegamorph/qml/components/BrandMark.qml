import QtQuick
import OmegaMorph

Item {
    id: root

    property int size: Metrics.iconXl
    property string letter: "OM"
    property color tileColor: Colors.accent
    property color lineColor: Colors.textOnAccent
    property color letterColor: Colors.textOnAccent
    property real lineWidth: Metrics.iconStroke
    readonly property int letterPixelSize: root.size <= Metrics.iconSm ? Theme.fontSizeMicro
        : root.size <= Metrics.iconMd ? Theme.fontSizeSmall
        : root.size <= Metrics.iconXl ? Theme.fontSizeBody
        : Theme.fontSizeBodyLarge

    width: size
    height: size
    implicitWidth: width
    implicitHeight: height

    Accessible.ignored: true

    Rectangle {
        anchors.fill: parent
        radius: Metrics.radiusLg
        color: root.tileColor
        Accessible.ignored: true
    }
    Rectangle {
        anchors.fill: parent
        anchors.margins: root.lineWidth
        radius: Math.max(Metrics.radiusNone, Metrics.radiusLg - root.lineWidth)
        color: Colors.transparent
        border.color: root.lineColor
        border.width: root.lineWidth
        Accessible.ignored: true
    }
    Text {
        anchors.centerIn: parent
        text: root.letter
        color: root.letterColor
        font.family: Theme.fontFamilyBody
        font.pixelSize: root.letterPixelSize
        font.weight: Theme.fontWeightMedium
        font.letterSpacing: Theme.trackingWide
        Accessible.ignored: true
        textFormat: Text.PlainText
    }
}