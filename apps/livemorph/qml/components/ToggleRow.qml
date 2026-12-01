import QtQuick
import QtQuick.Layouts
import LiveMorph

/**
 * Obsidian Hex settings row: whole row toggles the switch (not just the knob),
 * title in primary text, BETA as a full-radius accent chip.
 * The row itself is focusable and keyboard-activatable (Space/Return/Enter)
 * with a FocusRing and a checkable Accessible role; the inner Switch stays
 * focusable on its own. `enabled: false` propagates to hover/click/keys.
 * API: title, desc, beta, checked, toggled(bool).
 */
ColumnLayout {
    id: root

    property string title: ""
    property string desc: ""
    property bool beta: false
    property bool checked: false
    signal toggled(bool checked)

    spacing: 6

    // Item wrapper (not a bare RowLayout child) so the overlay MouseArea can
    // use anchors without the "anchors on layout-managed item" UB.
    Item {
        id: toggleRow
        Layout.fillWidth: true
        Layout.preferredHeight: rowContent.implicitHeight + 2 * Theme.spacingXs

        activeFocusOnTab: true
        Accessible.role: Accessible.CheckBox
        Accessible.name: root.title
        Accessible.description: root.desc
        Accessible.checkable: true
        Accessible.checked: root.checked
        Accessible.focusable: true

        function toggle() {
            if (root.enabled)
                root.toggled(!root.checked)
        }
        Keys.onSpacePressed: function(event) { toggleRow.toggle(); event.accepted = true }
        Keys.onReturnPressed: function(event) { toggleRow.toggle(); event.accepted = true }
        Keys.onEnterPressed: function(event) { toggleRow.toggle(); event.accepted = true }

        // Hover wash behind the whole row
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Theme.spacingSm
            radius: Theme.radiusMd
            color: rowMa.containsMouse && root.enabled ? Colors.overlay30 : Colors.transparent
            z: Theme.zUnder2
        }

        FocusRing {
            shown: toggleRow.activeFocus && root.enabled
            ringRadius: Theme.radiusMd
        }

        RowLayout {
            id: rowContent
            anchors.fill: parent
            spacing: Theme.spacingSm

            RowLayout {
                spacing: Theme.spacingSm
                Layout.fillWidth: true
                opacity: root.enabled ? 1.0 : 0.5
                Text {
                    text: root.title
                    color: Colors.textPrimary
                    font.family: Theme.fontUi.family
                    font.pixelSize: Theme.fontSmall.pixelSize
                    font.weight: Font.Normal
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Rectangle {
                    visible: root.beta
                    width: betaLbl.implicitWidth + 12
                    height: 16
                    radius: Theme.radiusXs
                    color: Colors.accent10
                    border.color: Colors.accent30
                    border.width: 1
                    Text {
                        id: betaLbl
                        anchors.centerIn: parent
                        text: qsTr("BETA")
                        color: Colors.accentHover
                        font.pixelSize: Theme.fontMicro.pixelSize
                        font.family: Theme.fontMono.family
                        font.letterSpacing: 1.2
                    }
                }
            }

            Switch {
                checked: root.checked
                accessibleName: root.title
                onToggled: root.toggled(checked)
            }
        }

        // Whole-row click target (the doc promised this; only the Switch was
        // clickable before). Sits under the content so the Switch still wins.
        // Negative margins widen the hit area past the row bounds (≥ 44px tall
        // on a single-line row) without changing the painted row.
        MouseArea {
            id: rowMa
            anchors.fill: parent
            anchors.margins: -Theme.spacingSm
            z: Theme.zUnder
            enabled: root.enabled
            hoverEnabled: root.enabled
            cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: root.toggled(!root.checked)
        }
    }

    Text {
        visible: root.desc.length > 0
        text: root.desc
        color: Colors.textMuted
        font.pixelSize: Theme.fontLabel.pixelSize
        wrapMode: Text.WordWrap
        Layout.fillWidth: true
    }

}
