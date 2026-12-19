import OmegaMorph
import QtQuick

Item {
    id: root

    property bool checked: false
    property string accessibleName: ""
    readonly property bool mirrored: Application.layoutDirection === Qt.RightToLeft

    signal toggled(bool checked)
    signal clicked(bool checked)

    implicitWidth: Metrics.minimumTouchTarget
    implicitHeight: Metrics.minimumTouchTarget
    activeFocusOnTab: enabled
    focusPolicy: root.activeFocusOnTab ? Qt.StrongFocus : Qt.NoFocus
    opacity: enabled ? 1 : Theme.disabledOpacity
    LayoutMirroring.enabled: mirrored
    LayoutMirroring.childrenInherit: true

    Accessible.role: Accessible.Switch
    Accessible.focusable: enabled
    Accessible.checkable: true
    Accessible.checked: root.checked
    Accessible.name: root.accessibleName
    Accessible.description: root.checked ? qsTr("ON") : qsTr("OFF")
    Accessible.onPressAction: root.requestToggle()
    Accessible.onToggleAction: root.requestToggle()

    function requestToggle() {
        if (root.enabled) {
            const nextChecked = !root.checked
            root.toggled(nextChecked)
            root.clicked(nextChecked)
        }
    }

    Keys.onSpacePressed: function(event) {
        if (!event.isAutoRepeat)
            root.requestToggle()
        event.accepted = root.enabled
    }
    Keys.onReturnPressed: function(event) {
        if (!event.isAutoRepeat)
            root.requestToggle()
        event.accepted = root.enabled
    }
    Keys.onEnterPressed: function(event) {
        if (!event.isAutoRepeat)
            root.requestToggle()
        event.accepted = root.enabled
    }

    Rectangle {
        id: focusRing

        objectName: "focusRing"
        anchors.centerIn: track
        width: track.width + 2 * (Metrics.focusRingOffset + Metrics.focusRingWidth)
        height: track.height + 2 * (Metrics.focusRingOffset + Metrics.focusRingWidth)
        radius: Metrics.radiusFull
        color: Colors.transparent
        border.width: root.activeFocus && root.enabled ? Metrics.focusRingWidth : 0
        border.color: Colors.focusRingStrong
    }

    Rectangle {
        id: track

        objectName: "track"
        anchors.centerIn: parent
        width: Metrics.switchWidth
        height: Metrics.switchHeight
        radius: Metrics.radiusFull
        color: !root.enabled ? Colors.surfaceDisabled
                : root.checked ? Colors.primary
                : Colors.mutedSurface
        border.width: Metrics.borderWidth
        border.color: !root.enabled ? Colors.disabledBorder
                    : mouseArea.containsMouse ? Colors.borderStrong
                    : Colors.border

        Rectangle {
            id: knob

            objectName: "knob"
            width: Metrics.iconSm
            height: Metrics.iconSm
            y: (track.height - height) / 2
            x: {
                const inset = Metrics.borderWidth
                const uncheckedX = inset
                const checkedX = track.width - width - inset
                if (root.mirrored)
                    return root.checked ? uncheckedX : checkedX
                return root.checked ? checkedX : uncheckedX
            }
            radius: Metrics.radiusFull
            color: !root.enabled ? Colors.disabledForeground
                    : root.checked ? Colors.textOnPrimary : Colors.foreground
            Accessible.ignored: true
        }
    }

    MouseArea {
        id: mouseArea

        anchors.fill: parent
        enabled: root.enabled
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        preventStealing: true
        Accessible.ignored: true
        onPressed: root.forceActiveFocus(Qt.MouseFocusReason)
        onClicked: root.requestToggle()
    }
}
