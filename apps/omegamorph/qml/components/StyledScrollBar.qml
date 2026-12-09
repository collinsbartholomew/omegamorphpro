import OmegaMorph
import QtQuick
import QtQuick.Controls

ScrollBar {
    id: control

    property bool thin: false
    property string accessibleName: ""
    readonly property int hitWidth: Metrics.minimumTouchTarget
    readonly property int thumbWidth: thin ? Metrics.scrollBarThumbWidthThin : Metrics.scrollBarThumbWidth
    readonly property real minimumThumbLength: Metrics.minimumTouchTarget

    implicitWidth: hitWidth
    implicitHeight: hitWidth
    leftPadding: control.vertical ? (hitWidth - thumbWidth) / 2 : Metrics.radiusXs
    rightPadding: leftPadding
    topPadding: control.vertical ? Metrics.radiusXs : (hitWidth - thumbWidth) / 2
    bottomPadding: topPadding
    activeFocusOnTab: enabled && interactive && size > 0 && size < 1
    focusPolicy: control.activeFocusOnTab ? Qt.StrongFocus : Qt.NoFocus
    LayoutMirroring.enabled: Application.layoutDirection === Qt.RightToLeft
    LayoutMirroring.childrenInherit: true

    Accessible.role: Accessible.ScrollBar
    Accessible.focusable: activeFocusOnTab
    Accessible.name: accessibleName.length > 0 ? accessibleName
            : control.vertical ? qsTr("Vertical scroll bar") : qsTr("Horizontal scroll bar")
    Accessible.description: qsTr("%1 percent").arg(size > 0 && size < 1 ? Math.round(100 * position / (1 - size)) : 0)
    Accessible.onIncreaseAction: if (control.activeFocusOnTab) control.increase()
    Accessible.onDecreaseAction: if (control.activeFocusOnTab) control.decrease()

    function moveTo(newPosition) {
        position = Math.max(0, Math.min(1 - size, newPosition))
    }

    function page(direction) {
        moveTo(position + direction * Math.max(stepSize, size))
    }

    Keys.onPressed: function(event) {
        if (!enabled || !interactive || size <= 0 || size >= 1) {
            event.accepted = false
            return
        }
        switch (event.key) {
        case Qt.Key_Up:
            if (control.vertical) {
                decrease()
                event.accepted = true
            } else {
                event.accepted = false
            }
            break
        case Qt.Key_Down:
            if (control.vertical) {
                increase()
                event.accepted = true
            } else {
                event.accepted = false
            }
            break
        case Qt.Key_Left:
            if (!control.vertical) {
                mirrored ? increase() : decrease()
                event.accepted = true
            } else {
                event.accepted = false
            }
            break
        case Qt.Key_Right:
            if (!control.vertical) {
                mirrored ? decrease() : increase()
                event.accepted = true
            } else {
                event.accepted = false
            }
            break
        case Qt.Key_Home:
            moveTo(0)
            event.accepted = true
            break
        case Qt.Key_End:
            moveTo(1 - size)
            event.accepted = true
            break
        case Qt.Key_PageUp:
            page(-1)
            event.accepted = true
            break
        case Qt.Key_PageDown:
            page(1)
            event.accepted = true
            break
        default:
            event.accepted = false
            break
        }
    }

    background: Item {
    }

    contentItem: Item {
        implicitWidth: control.thumbWidth
        implicitHeight: control.thumbWidth

        Rectangle {
            x: control.vertical ? (parent.width - width) / 2
                    : Math.max(control.leftPadding - parent.x,
                            Math.min(control.width - control.rightPadding - width - parent.x,
                                    (parent.width - width) / 2))
            y: control.vertical ? Math.max(control.topPadding - parent.y,
                            Math.min(control.height - control.bottomPadding - height - parent.y,
                                    (parent.height - height) / 2))
                    : (parent.height - height) / 2
            width: control.vertical ? Math.min(control.thumbWidth, Math.max(0, control.availableWidth))
                    : Math.max(control.minimumThumbLength, Math.min(parent.width, Math.max(0, control.availableWidth)))
            height: control.vertical ? Math.max(control.minimumThumbLength, Math.min(parent.height, Math.max(0, control.availableHeight)))
                    : Math.min(control.thumbWidth, Math.max(0, control.availableHeight))
            radius: Metrics.radiusFull
            color: control.pressed || control.activeFocus ? Colors.mutedForeground
                    : control.hovered ? Colors.inputBorder : Colors.border
            border.width: control.activeFocus ? Metrics.focusRingWidth : 0
            border.color: Colors.focusRingStrong
            opacity: control.size > 0 && control.size < 1 ? 1 : 0
        }
    }
}
