import QtQuick
import LiveMorph

/**
 * BrandMark — the application emblem shared by the title bar, auth screen,
 * maintenance overlay and empty states. This is THE brand mark; never inline
 * a copy of the asset. The historical letter/color properties remain API for
 * existing callers, while the approved emblem is the visual source of truth.
 * Static geometry, no animation (motion banned project-wide).
 */
Item {
    id: root

    property int size: 32
    property string letter: "LM"
    property color lineColor: Colors.accent
    property color fillColor: Colors.accent
    property color letterColor: Colors.textOnAccent
    property real lineWidth: 1.5

    width: size
    height: size
    implicitWidth: width
    implicitHeight: height

    Image {
        anchors.centerIn: parent
        asynchronous: true
        source: "qrc:/assets/livemorph-icon.png"
        sourceSize.width: Math.max(16, root.size * 2)
        sourceSize.height: Math.max(16, root.size * 2)
        width: root.size
        height: root.size
        fillMode: Image.PreserveAspectFit
        smooth: true
        mipmap: true
    }
}
