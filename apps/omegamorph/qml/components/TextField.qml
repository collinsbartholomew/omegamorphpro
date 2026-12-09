import QtQuick
import QtQuick.Controls as Controls
import OmegaMorph

Controls.TextField {
    id: control

    property string accessibleName: ""
    property string accessibleDescription: ""
    property bool error: false

    implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
    leftPadding: Metrics.spacingMd
    rightPadding: Metrics.spacingMd
    topPadding: Metrics.spacingXs
    bottomPadding: Metrics.spacingXs
    color: Colors.foreground
    placeholderTextColor: Colors.mutedForeground
    font: Theme.fontBody
    verticalAlignment: TextInput.AlignVCenter
    selectByMouse: true
    selectedTextColor: Colors.selectionForeground
    selectionColor: Colors.selectionBackground
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    opacity: control.enabled ? 1.0 : Theme.disabledOpacity

    Accessible.role: Accessible.EditableText
    Accessible.name: control.accessibleName.length > 0 ? control.accessibleName : control.placeholderText
    Accessible.description: control.accessibleDescription
    Accessible.focusable: control.enabled
    Accessible.editable: control.enabled && !control.readOnly
    Accessible.readOnly: control.readOnly

    background: Item {
        Rectangle {
            id: fieldSurface

            objectName: "fieldSurface"
            anchors.fill: parent
            radius: Metrics.inputRadius
            color: !control.enabled ? Colors.surfaceDisabled
                    : control.activeFocus ? Colors.surfaceFocus
                    : control.hovered ? Colors.surfaceHover
                    : Colors.inputBackground
            border.width: Metrics.borderWidth
            border.color: !control.enabled ? Colors.disabledBorder
                        : control.error ? Colors.destructive
                        : control.activeFocus ? Colors.focusRingStrong
                        : control.hovered ? Colors.borderStrong
                        : Colors.inputBorder
        }

        Rectangle {
            id: fieldFocusRing

            objectName: "fieldFocusRing"
            anchors.centerIn: parent
            width: parent.width + 2 * Metrics.focusRingOffset + Metrics.focusRingWidth
            height: parent.height + 2 * Metrics.focusRingOffset + Metrics.focusRingWidth
            radius: Metrics.inputRadius + Metrics.focusRingOffset + Metrics.focusRingWidth
            color: Colors.transparent
            border.width: Metrics.focusRingWidth
            border.color: Colors.focusRingStrong
            visible: control.activeFocus && control.enabled
        }
    }
}
