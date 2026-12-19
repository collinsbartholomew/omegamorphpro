pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts

// One selectable payment rail. Mirrors PackageCard's surface language so the
// package grid and the payment grid read as the same system: same radius, same
// border widths, same selected/hover/pressed token ramp.
Controls.Button {
    id: root

    /// Machine id, e.g. "paystack" — drives the stable objectName the tests use.
    property string providerValue: ""
    /// Headline, e.g. "Paystack".
    property string providerName: ""
    /// What the rail accepts, e.g. "Cards, bank transfer and USSD".
    property string providerTagline: ""
    /// Short method chips, e.g. ["Cards", "Bank transfer", "USSD"].
    property var providerChips: []
    /// Small settlement note, e.g. the charge currency.
    property string providerNote: ""
    // Controls.Button has no "selected" AbstractButton property; the other
    // button components in this system declare it the same way.
    property bool selected: false

    implicitWidth: Metrics.minimumTouchTarget * 3
    implicitHeight: layout.implicitHeight + topPadding + bottomPadding
    // Controls.Button has no contentPadding; Card does. Use the Button's own
    // padding properties so the card's insets come from the theme too.
    topPadding: Metrics.spacingMd
    bottomPadding: Metrics.spacingMd
    leftPadding: Metrics.spacingMd
    rightPadding: Metrics.spacingMd
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus

    // A plain Controls.Button only answers Space, so Return and Enter are wired
    // explicitly: every keyboard activation key must pick this rail.
    function activateFromKeyboard() {
        if (!root.enabled)
            return false
        root.clicked()
        return true
    }

    Keys.onReturnPressed: function(event) {
        if (!event.isAutoRepeat)
            event.accepted = root.activateFromKeyboard()
        else
            event.accepted = root.enabled
    }

    Keys.onEnterPressed: function(event) {
        if (!event.isAutoRepeat)
            event.accepted = root.activateFromKeyboard()
        else
            event.accepted = root.enabled
    }

    Accessible.name: qsTr("PAY WITH %1").arg(root.providerName)
    Accessible.role: Accessible.RadioButton
    Accessible.checked: root.selected
    Accessible.description: {
        const parts = [root.providerTagline]
        if (root.providerChips.length > 0)
            parts.push(root.providerChips.join(", "))
        if (root.providerNote.length > 0)
            parts.push(root.providerNote)
        return parts.join(". ")
    }

    background: Rectangle {
        color: !root.enabled ? Colors.surfaceDisabled
                : root.selected ? Colors.surfaceSelected
                : root.down ? Colors.surfaceActive
                : root.hovered ? Colors.surfaceHover
                : Colors.background
        border.width: root.activeFocus || root.selected ? Metrics.borderWidthStrong : Metrics.borderWidth
        border.color: root.activeFocus ? Colors.focusRingStrong : root.selected ? Colors.accent : Colors.border
        radius: Metrics.radiusBase
    }

    contentItem: ColumnLayout {
        id: layout

        spacing: Metrics.spacing2xs

        // Selected marker: a filled square that reads as "checked" without any
        // animation, so the change is instant like the rest of the system.
        Rectangle {
            Layout.alignment: Qt.AlignRight
            implicitWidth: Metrics.iconSm
            implicitHeight: Metrics.iconSm
            radius: Metrics.radiusBase
            color: root.selected ? Colors.accent : Colors.background
            border.width: root.selected ? 0 : Metrics.borderWidth
            border.color: Colors.border
            visible: true
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            text: root.providerName
            color: root.enabled ? Colors.foreground : Colors.mutedForeground
            font: Theme.fontLabel
            elide: Text.ElideRight
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: root.providerTagline.length > 0
            text: root.providerTagline
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Flow {
            Layout.fillWidth: true
            visible: root.providerChips.length > 0
            spacing: Metrics.spacing2xs

            Repeater {
                model: root.providerChips

                delegate: Rectangle {
                    required property string modelData

                    implicitWidth: chipLabel.implicitWidth + 2 * Metrics.spacingXs
                    implicitHeight: chipLabel.implicitHeight + Metrics.spacing2xs
                    radius: Metrics.radiusFull
                    color: Colors.background
                    border.width: Metrics.borderWidth
                    border.color: Colors.border

                    Text {
                        id: chipLabel

                        anchors.centerIn: parent
                        text: parent.modelData
                        color: Colors.mutedForeground
                        font: Theme.fontMicro
                        textFormat: Text.PlainText
                    }
                }
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.providerNote.length > 0
            text: root.providerNote
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            textFormat: Text.PlainText
            opacity: 0.85
            Accessible.ignored: true
        }
    }
}