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
    property int iconSize: Metrics.iconSm
    property string accessibleName: ""
    property string accessibleDescription: ""
    property alias selected: control.checked
    property color normalBackground: Colors.accent
    property color hoveredBackground: Colors.accentHover
    property color pressedBackground: Colors.accentPressed
    property color disabledBackground: Colors.surfaceDisabled
    property color selectedBackground: control.normalBackground
    property color foregroundColor: Colors.textOnAccent
    property color hoveredForegroundColor: control.foregroundColor
    property color selectedForegroundColor: control.foregroundColor
    property color disabledForegroundColor: Colors.disabledForeground
    property color selectedBorderColor: Colors.textOnAccent
    property bool selectionBorder: true
    property bool quiet: false
    readonly property bool hasIcon: String(control.icon.source).length > 0 || control.iconText.length > 0
    // Ghost surfaces carry no resting fill, so hover adds the hairline instead.
    readonly property bool transparentFill: control.normalBackground.a === 0
    readonly property bool hairlineVisible: control.quiet
        || (control.hovered && control.enabled && control.transparentFill)
        || (control.selected && control.selectionBorder)
    readonly property color contentColor: !control.enabled ? control.disabledForegroundColor
                                                         : control.selected ? control.selectedForegroundColor
                                                                           : (control.hovered || control.pressed) ? control.hoveredForegroundColor
                                                                                                                 : control.foregroundColor

    enabled: !control.busy
    implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : control.compact ? Metrics.desktopTargetMin : Metrics.buttonHeight
    implicitWidth: Math.max(Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin,
                            contentRow.implicitWidth + control.leftPadding + control.rightPadding)
    leftPadding: control.compact || control.hasIcon || control.busy ? Metrics.spacingMd : Metrics.spacingLg
    rightPadding: control.compact || control.hasIcon || control.busy ? Metrics.spacingMd : Metrics.spacingLg
    topPadding: Metrics.spacingSm
    bottomPadding: Metrics.spacingSm
    font: Theme.fontButton
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    opacity: control.enabled ? 1.0 : Theme.disabledOpacity

    Accessible.role: Accessible.Button
    Accessible.name: control.accessibleName.length > 0 ? control.accessibleName
                                                      : control.text.length > 0 ? control.text
                                                                                : control.icon.name
    Accessible.description: control.accessibleDescription.length > 0 ? control.accessibleDescription
                                                                    : control.busy ? qsTr("BUSY") : ""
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
            radius: Metrics.radiusMd
            color: !control.enabled ? control.disabledBackground
                                    : control.selected ? control.selectedBackground
                                                       : control.pressed ? control.pressedBackground
                                                                         : control.hovered ? control.hoveredBackground
                                                                                           : control.normalBackground
            border.width: control.hairlineVisible ? Metrics.borderWidth : 0
            border.color: !control.enabled ? Colors.borderSubtle
                          : control.selected && control.selectionBorder && !control.hovered ? control.selectedBorderColor
                          : (control.visualFocus || (control.hovered && control.enabled)) ? Colors.borderStrong
                          : Colors.border
        }

        Rectangle {
            anchors.centerIn: parent
            width: parent.width + 2 * (Metrics.focusRingOffset + Metrics.focusRingWidth)
            height: parent.height + 2 * (Metrics.focusRingOffset + Metrics.focusRingWidth)
            radius: Metrics.radiusMd + Metrics.focusRingOffset
            color: Colors.transparent
            border.width: Metrics.focusRingWidth
            border.color: Colors.focusRingStrong
            visible: control.visualFocus
        }

        // Hex-tech corner frame (signature motif from the original panels).
        CornerTicks {
            anchors.fill: parent
            visible: control.enabled && !control.quiet
            inset: 5
            tickSize: control.compact ? 6 : 8
            thickness: 1
            color: control.contentColor
            opacity: control.hovered || control.pressed || control.visualFocus ? 0.8 : 0.3
            Accessible.ignored: true
        }
    }

    contentItem: RowLayout {
        id: contentRow

        spacing: control.compact ? Metrics.spacingXs : Metrics.spacingSm
        Accessible.ignored: true

        Hexagon {
            visible: !control.busy && !control.hasIcon && control.text.length > 0
                    && control.display !== Controls.AbstractButton.IconOnly
            size: control.compact ? 9 : 11
            lineWidth: 1.5
            lineColor: control.contentColor
            Layout.alignment: Qt.AlignVCenter
            Accessible.ignored: true
        }

        Image {
            visible: !control.busy && String(control.icon.source).length > 0 && control.display !== Controls.AbstractButton.TextOnly
            asynchronous: true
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
            textFormat: Text.PlainText
        }

        Item {
            visible: control.busy
            Layout.preferredWidth: Metrics.spacingLg
            Layout.preferredHeight: Metrics.spacingLg
            Layout.alignment: Qt.AlignVCenter

            Row {
                anchors.centerIn: parent
                spacing: Metrics.spacing2xs

                Repeater {
                    model: 3

                    Rectangle {
                        width: Metrics.spacingXs
                        height: Metrics.spacingXs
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
            textFormat: Text.PlainText
        }
    }
}