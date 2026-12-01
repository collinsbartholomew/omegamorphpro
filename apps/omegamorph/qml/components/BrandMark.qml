import QtQuick
import OmegaMorph

Item {
    id: root

    property int size: 32
    property string letter: "OM"
    property color tileColor: Colors.accent
    property color lineColor: Colors.textOnAccent
    property color letterColor: Colors.textOnAccent
    property real lineWidth: 1.5

    width: size
    height: size
    implicitWidth: width
    implicitHeight: height

    Accessible.ignored: true

    Rectangle {
        anchors.fill: parent
        radius: root.size * 0.22
        color: root.tileColor
    }
    Rectangle {
        anchors.fill: parent
        anchors.margins: root.lineWidth
        radius: Math.max(0, root.size * 0.22 - root.lineWidth)
        color: Colors.transparent
        border.color: root.lineColor
        border.width: root.lineWidth
    }
    Text {
        anchors.centerIn: parent
        text: root.letter
        color: root.letterColor
        font.family: Theme.fontFamilyBody
        font.pixelSize: Math.max(8, root.size * 0.32)
        font.weight: Theme.fontWeightMedium
        font.letterSpacing: root.size * 0.02
        Accessible.ignored: true
    }
}
