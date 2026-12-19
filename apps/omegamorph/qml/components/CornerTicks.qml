import QtQuick
import OmegaMorph

/**
 * CornerTicks - the Obsidian Hex "target frame" motif: four L-shaped corner
 * brackets inset into a parent's corners (stage box, CTA, selected cards,
 * modal/dialog panels, toasts on hover). Pure geometry, static (motion is
 * banned project-wide).
 *
 * Ported from apps/livemorph/qml/components/CornerTicks.qml. The reference's
 * Colors.accent40 token does not exist in the target design system, so the
 * default derives the same 25%-alpha white from Colors.accent.
 */
Item {
    id: root

    property int tickSize: 7
    property real thickness: 1.5
    property color color: Qt.rgba(Colors.accent.r, Colors.accent.g, Colors.accent.b, 0.25)
    property real inset: 8

    Repeater {
        model: 4
        Rectangle {
            readonly property int pos: index
            width: root.tickSize
            height: root.thickness
            color: root.color
            x: (pos % 2 === 0) ? root.inset : root.width - root.inset - root.tickSize
            y: (pos < 2) ? root.inset : root.height - root.inset - root.thickness
        }
    }
    Repeater {
        model: 4
        Rectangle {
            readonly property int pos: index
            width: root.thickness
            height: root.tickSize
            color: root.color
            x: (pos % 2 === 0) ? root.inset : root.width - root.inset - root.thickness
            y: (pos < 2) ? root.inset : root.height - root.inset - root.tickSize
        }
    }
}