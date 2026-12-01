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
    Accessible.description: root.checked ? qsTr("On") : qsTr("Off")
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

        anchors.centerIn: track
        width: track.width + 2 * Metrics.spacingXs
        height: track.height + 2 * Metrics.spacingXs
        radius: Metrics.radiusFull
        color: Colors.transparent
        border.width: root.activeFocus && root.enabled ? Metrics.focusRingWidth : 0
        border.color: Colors.focusRingStrong
    }

    Rectangle {
        id: track

        anchors.centerIn: parent
        width: 32
        height: 18.4
        radius: Metrics.radiusFull
        color: root.checked ? Colors.primary
                : Qt.rgba(Colors.inputBorder.r, Colors.inputBorder.g, Colors.inputBorder.b, 0.8)
        border.width: Metrics.borderWidth
        border.color: Colors.transparent

        Rectangle {
            id: knob

            width: 16
            height: 16
            y: (track.height - height) / 2
            x: {
                var uncheckedX = 1
                var checkedX = track.width - width - 1
                if (root.mirrored)
                    return root.checked ? uncheckedX : checkedX
                return root.checked ? checkedX : uncheckedX
            }
            radius: Metrics.radiusFull
            color: root.checked ? Colors.textOnPrimary : Colors.foreground
        }
    }

    MouseArea {
        id: mouseArea

        anchors.fill: parent
        enabled: root.enabled
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        preventStealing: true
        onPressed: root.forceActiveFocus(Qt.MouseFocusReason)
        onClicked: root.requestToggle()
    }
}
