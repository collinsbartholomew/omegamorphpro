import QtQuick
import QtQuick.Controls
import LiveMorph

/**
 * Obsidian Hex scrollbar: the WHOLE control width is the pointer hit area
 * (press/drag anywhere), while the painted thumb stays a thin centered bar.
 * The thumb length keeps a minimum so very long content can never collapse
 * it to an invisible sliver. API: thin (bool).
 */
ScrollBar {
    id: control
    property bool thin: false

    // Pointer hit area vs painted thumb width.
    readonly property int hitWidth: thin ? 16 : 20
    readonly property int thumbWidth: thin ? 4 : 6
    // Shortest painted thumb (px along the scroll axis) — keeps the thumb
    // visible and grabbable when size is tiny on very long content.
    readonly property real minThumb: 28

    implicitWidth: hitWidth
    implicitHeight: hitWidth
    // Inset the track so the thumb is centered inside the wider hit area.
    leftPadding: (hitWidth - thumbWidth) / 2
    rightPadding: (hitWidth - thumbWidth) / 2
    topPadding: 2
    bottomPadding: 2

    Accessible.role: Accessible.ScrollBar

    contentItem: Item {
        // ScrollBar stretches this item across the track and sets its length
        // along the scroll axis to size * trackLength; the painted thumb below
        // clamps that to minThumb and stays centered.
        implicitWidth: control.thumbWidth
        implicitHeight: control.thumbWidth

        Rectangle {
            readonly property bool vertical: control.orientation === Qt.Vertical
            x: vertical ? (parent.width - width) / 2
                        : Math.max(0, Math.min(parent.width - width, (parent.width - width) / 2))
            y: vertical ? Math.max(0, Math.min(parent.height - height, (parent.height - height) / 2))
                        : (parent.height - height) / 2
            width: vertical ? control.thumbWidth : Math.max(control.minThumb, parent.width)
            height: vertical ? Math.max(control.minThumb, parent.height) : control.thumbWidth
            radius: Theme.radiusFull
            color: control.pressed ? Colors.accent80
                 : control.interactive && control.hovered ? Colors.textMuted
                 : Colors.surfaceBorderStrong
            opacity: control.size < 1.0 || control.pressed || control.hovered ? 0.9 : 0.0
        }
    }
}
