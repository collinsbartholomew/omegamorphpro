pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import OmegaMorph

Controls.Button {
    id: control

    property bool busy: false
    property bool compact: false
    property string iconText: ""
    property int iconSize: Metrics.spacingLg
    property string accessibleName: ""
    property string accessibleDescription: ""
    property alias selected: control.checked
    property color normalBackground: Colors.accent
    property color hoveredBackground: Qt.alpha(Colors.accent, 0.9)
    property color pressedBackground: control.hoveredBackground
    property color selectedBackground: control.normalBackground
    property color foregroundColor: Colors.textOnAccent
    property color hoveredForegroundColor: control.foregroundColor
    property color selectedForegroundColor: control.foregroundColor
    property color selectedBorderColor: Colors.textOnAccent
    property bool selectionBorder: true
    readonly property bool hasIcon: String(control.icon.source).length > 0 || control.iconText.length > 0
    readonly property color contentColor: control.selected ? control.selectedForegroundColor
                                                         : (control.hovered || control.pressed) && control.enabled ? control.hoveredForegroundColor
                                                                                                                   : control.foregroundColor

    enabled: !control.busy
    implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : control.compact ? Metrics.desktopTargetMin : 36
    implicitWidth: Math.max(Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin,
                            contentRow.implicitWidth + control.leftPadding + control.rightPadding)
    leftPadding: control.compact || control.hasIcon || control.busy ? Metrics.spacingMd : Metrics.spacingLg
    rightPadding: control.compact || control.hasIcon || control.busy ? Metrics.spacingMd : Metrics.spacingLg
    topPadding: Metrics.spacingSm
    bottomPadding: Metrics.spacingSm
    font: Qt.font({ family: Theme.fontFamilyBody, pixelSize: Theme.fontBody.pixelSize, weight: Theme.fontWeightMedium })
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    opacity: control.enabled ? 1.0 : 0.5

    Accessible.role: Accessible.Button
    Accessible.name: control.accessibleName.length > 0 ? control.accessibleName
                                                      : control.text.length > 0 ? control.text
                                                                                : control.icon.name
    Accessible.description: control.accessibleDescription.length > 0 ? control.accessibleDescription
                                                                    : control.busy ? qsTr("Busy") : ""
    Accessible.focusable: control.enabled
    Accessible.checkable: control.checkable || control.selected
    Accessible.checked: control.selected
    Accessible.pressed: control.checkable || control.selected ? control.selected : control.down

    // Space activation is handled by Controls.Button itself (press sets down,
    // release clicks). Return and the keypad Enter are activated here so every
    // activation key produces exactly one click, ignoring auto-repeat holds.
    function activateFromKeyboard() {
        if (!control.enabled)
            return false
        if (control.checkable)
            control.toggle()
        control.clicked()
        return true
    }

    Keys.onReturnPressed: function(event) {
        if (!event.isAutoRepeat)
            event.accepted = control.activateFromKeyboard()
        else
            event.accepted = control.enabled
    }

    Keys.onEnterPressed: function(event) {
        if (!event.isAutoRepeat)
            event.accepted = control.activateFromKeyboard()
        else
            event.accepted = control.enabled
    }

    background: Item {
        Rectangle {
            id: surface

            anchors.fill: parent
            radius: Metrics.radiusFull
            color: !control.enabled ? control.normalBackground
                                    : control.selected ? control.selectedBackground
                                                       : control.pressed ? control.pressedBackground
                                                                         : control.hovered ? control.hoveredBackground
                                                                                           : control.normalBackground
            border.width: control.selected && control.selectionBorder ? 1 : 0
            border.color: control.visualFocus ? Colors.textOnAccent : control.selectedBorderColor
        }

        Rectangle {
            anchors.centerIn: parent
            width: parent.width + 6
            height: parent.height + 6
            radius: Metrics.radiusFull
            color: Colors.transparent
            border.width: 3
            border.color: Colors.focusRingStrong
            visible: control.visualFocus
        }
    }

    contentItem: RowLayout {
        id: contentRow

        spacing: control.compact ? Metrics.spacingXs + Metrics.radiusXs : Metrics.spacingSm
        Accessible.ignored: true

        Image {
            visible: !control.busy && String(control.icon.source).length > 0 && control.display !== Controls.AbstractButton.TextOnly
            source: control.icon.source
            sourceSize.width: control.icon.width > 0 ? control.icon.width : control.iconSize
            sourceSize.height: control.icon.height > 0 ? control.icon.height : control.iconSize
            fillMode: Image.PreserveAspectFit
            Layout.preferredWidth: control.icon.width > 0 ? control.icon.width : control.iconSize
            Layout.preferredHeight: control.icon.height > 0 ? control.icon.height : control.iconSize
            Layout.alignment: Qt.AlignVCenter
        }

        Text {
            visible: !control.busy && String(control.icon.source).length === 0 && control.iconText.length > 0 && control.display !== Controls.AbstractButton.TextOnly
            text: control.iconText
            color: control.contentColor
            font.family: control.font.family
            font.pixelSize: control.iconSize
            font.weight: Theme.fontWeightMedium
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            Layout.preferredWidth: control.iconSize
            Layout.preferredHeight: control.iconSize
            Layout.alignment: Qt.AlignVCenter
        }

        Item {
            visible: control.busy
            Layout.preferredWidth: Metrics.spacingLg
            Layout.preferredHeight: Metrics.spacingLg
            Layout.alignment: Qt.AlignVCenter

            Row {
                anchors.centerIn: parent
                spacing: Metrics.radiusXs

                Repeater {
                    model: 3

                    Rectangle {
                        width: Metrics.radiusXs
                        height: Metrics.radiusXs
                        radius: Metrics.radiusFull
                        color: control.contentColor
                    }
                }
            }
        }

        Text {
            visible: control.text.length > 0 && control.display !== Controls.AbstractButton.IconOnly
            text: control.text
            color: control.contentColor
            font: control.font
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            maximumLineCount: 1
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
        }
    }
}
