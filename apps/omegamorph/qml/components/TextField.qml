import QtQuick
import QtQuick.Controls as Controls
import OmegaMorph

Controls.TextField {
    id: control

    property string accessibleName: ""
    property string accessibleDescription: ""

    implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : 36
    leftPadding: Metrics.spacingMd
    rightPadding: Metrics.spacingMd
    topPadding: Metrics.spacingXs
    bottomPadding: Metrics.spacingXs
    color: Colors.foreground
    placeholderTextColor: Colors.mutedForeground
    font: Theme.fontBody
    verticalAlignment: TextInput.AlignVCenter
    selectByMouse: true
    selectedTextColor: Colors.textOnPrimary
    selectionColor: Colors.primary
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    opacity: control.enabled ? 1.0 : 0.5

    Accessible.role: Accessible.EditableText
    Accessible.name: control.accessibleName.length > 0 ? control.accessibleName : control.placeholderText
    Accessible.description: control.accessibleDescription
    Accessible.focusable: control.enabled
    Accessible.editable: control.enabled && !control.readOnly
    Accessible.readOnly: control.readOnly
    Accessible.passwordEdit: control.echoMode === TextInput.Password || control.echoMode === TextInput.PasswordEchoOnEdit

    background: Item {
        Rectangle {
            anchors.fill: parent
            radius: Metrics.radiusBase - Metrics.radiusXs
            color: Qt.alpha(Colors.inputBorder, 0.3)
            border.width: 1
            border.color: control.activeFocus ? Colors.focusRing : Colors.inputBorder
        }

        Rectangle {
            anchors.centerIn: parent
            width: parent.width + 6
            height: parent.height + 6
            radius: Metrics.radiusBase - Metrics.radiusXs + 3
            color: Colors.transparent
            border.width: 3
            border.color: Colors.focusRingStrong
            visible: control.activeFocus
        }
    }
}
