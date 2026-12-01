import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import LiveMorph

/**
 * ConfirmDialog (Electron Cr, ground truth):
 *   w-[380px] panel-premium · 40px error icon circle (error/10 + error/20 ring)
 *   title 15px semibold · body 12.5px secondary relaxed
 *   buttons mt-6 flex-1 pair · cancel OUTLINED + AUTOFOCUSED
 *   confirm DESTRUCTIVE: bg-status-error white semibold (NOT violet)
 */
Dialog {
    id: root
    property string modalId: "confirm-dialog"
    property string message: ""
    property string confirmText: qsTr("Confirm")
    property string cancelText: qsTr("Cancel")
    property bool destructive: true // Electron confirm dialogs are destructive
    modal: true
    // Center on the window overlay, not the declaring item: callers embed
    // this dialog inside narrow panels/drawers where centerIn: parent would
    // misplace it.
    anchors.centerIn: Overlay.overlay
    width: Math.min(380, (Overlay.overlay ? Overlay.overlay.width : 1024) * 0.94)
    padding: 0 // Electron px-6 pt-7 pb-6 — Dialog default padding (12) shifts everything
    title: ""

    background: Rectangle {
        color: Colors.surfaceOverlay
        border.color: Colors.surfaceBorder
        border.width: 1
        radius: Theme.radiusLg
        clip: true
        // No honeycomb here: utility dialogs stay flat black/white — the
        // texture is reserved for hero/selected surfaces.
        // top hairline + corner frame (signature Obsidian Hex panel chrome)
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 1
            color: Colors.white35
        }
        CornerTicks {
            anchors.fill: parent
            inset: 8
            tickSize: 8
            thickness: 1.5
            color: Colors.accent50
        }
    }

    header: null // Electron: no header bar — floating X over content

    // Register with the global modal stack so the window-level Escape
    // shortcut closes this dialog deterministically. Focus lands on the
    // safe (cancel) action so Enter/Space never confirms by accident.
    onOpened: {
        App.modalOpened(root.modalId)
        Qt.callLater(cancelButton.forceActiveFocus)
    }
    onClosed: App.modalClosed(root.modalId)
    Connections {
        target: App
        function onModalEscapeRequested(id) {
            if (root.visible && id === root.modalId)
                root.reject()
        }
    }


    contentItem: Item {
        Accessible.role: Accessible.Dialog
        Accessible.name: root.title.length ? root.title : qsTr("Confirm")
        implicitWidth: Math.min(380, (Overlay.overlay ? Overlay.overlay.width : 1024) * 0.94)
        // Dialog height derives from contentItem.implicitHeight. Bound it so
        // a very long message scrolls inside the body instead of pushing the
        // dialog past the window edges (footer is 92px, chrome margin 48px).
        implicitHeight: Math.min(col.implicitHeight,
                                  Math.max(120, (Overlay.overlay ? Overlay.overlay.height : 800) - 48 - 92))

        // Floating X (Electron: absolute top-3 right-3 h-7 w-7)
        IconButton {
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: Theme.spacingMd
            anchors.rightMargin: Theme.spacingMd
            name: "x"
            iconSize: 14
            emphasis: true
            accessibleName: qsTr("Cancel and close")
            onClicked: root.reject()
            z: Theme.zLocal5
        }

        // Scrollable body — long messages must never overflow the window.
        Flickable {
            anchors.fill: parent
            contentWidth: width
            contentHeight: col.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: StyledScrollBar { thin: true }

            Column {
                id: col
                x: Theme.spacingXl
                y: Theme.spacingXl
                width: parent.width - Theme.spacingXl * 2
                spacing: Theme.spacingSm

                // 48px hexagon badge (error ring for destructive,
                // solid white for informational)
                HexBadge {
                    size: 48
                    iconName: root.destructive ? "trash-2" : "info"
                    iconSize: Theme.iconLg
                    lineWidth: 1.5
                    lineColor: root.destructive ? Colors.statusError40 : Colors.white
                    fillColor: root.destructive ? Colors.errorFaintBg : Colors.accent10
                    iconColor: root.destructive ? Colors.statusError : Colors.textPrimary
                }

                Item { width: 1; height: 8 } // Electron mt-4

                // Title (leave room for the floating X on the first line)
                Text {
                    width: parent.width - 40
                    text: root.title.length ? root.title : qsTr("Confirm")
                    color: Colors.textPrimary
                    font.family: Theme.fontHeading.family
                    font.pixelSize: Theme.fontHeading.pixelSize
                    font.weight: Font.Bold
                    wrapMode: Text.WordWrap
                }

                // Body (Electron mt-1.5)
                Text {
                    width: parent.width
                    text: root.message
                    color: Colors.textSecondary
                    wrapMode: Text.WordWrap
                    font.family: Theme.fontUi.family
                    font.pixelSize: Theme.fontSmall.pixelSize
                    lineHeight: 1.5
                }

                Item { width: 1; height: 8 }
            }
        }
    }

    footer: Item {
        implicitWidth: parent.width
        implicitHeight: 92

        // Hairline separating the footer from the body
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 1
            color: Colors.surfaceBorderSubtle
        }

        // Electron: both buttons flex-1, gap-2.5, cancel OUTLINED + focused;
        // mt-6 row with pb-6 → inline footer padding 24/24.
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Theme.spacingXl
            anchors.rightMargin: Theme.spacingXl
            anchors.topMargin: Theme.spacingXl
            anchors.bottomMargin: Theme.spacingXl
            spacing: Theme.gapCard

            SecondaryButton {
                id: cancelButton
                Layout.fillWidth: true
                Layout.preferredHeight: 44
                text: root.cancelText
                focus: true
                onClicked: root.reject()
            }

            // Destructive confirm (bg-status-error) — Electron pattern
            Button {
                id: destructiveConfirm
                Layout.fillWidth: true
                Layout.preferredHeight: 44
                flat: true
                text: root.confirmText
                Accessible.role: Accessible.Button
                Accessible.name: root.confirmText
                background: Rectangle {
                    radius: Theme.radiusSm
                    color: !destructiveConfirm.enabled ? Colors.surfaceElevated
                         : !root.destructive ? (destructiveConfirm.pressed ? Colors.brandB : Colors.accent)
                         : destructiveConfirm.pressed ? Colors.dangerPressed
                         : destructiveConfirm.hovered ? Colors.statusError80
                         : Colors.statusError
                    border.width: 1
                    border.color: destructiveConfirm.enabled ? (root.destructive ? Colors.statusError : Colors.accent) : Colors.surfaceBorderSubtle
                    FocusRing { shown: destructiveConfirm.activeFocus; ringRadius: Theme.radiusSm }
                }
                contentItem: Text {
                    id: destructiveLabel
                    text: root.confirmText
                    color: !destructiveConfirm.enabled ? Colors.textMuted : root.destructive ? Colors.white : Colors.textOnAccent
                    font.family: Theme.fontUi.family
                    font.pixelSize: Theme.fontSmall.pixelSize
                    font.weight: Font.Bold
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    width: Math.min(implicitWidth, Math.max(0, destructiveConfirm.availableWidth))
                    elide: Text.ElideRight
                }
                onClicked: root.accept()
            }
        }
    }
}
