import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import LiveMorph

Rectangle {
    id: root
    objectName: "shortcutsSheet"
    property bool open: false
    property var previousFocus: null

    anchors.fill: parent
    visible: open
    z: Theme.zSheet
    color: Colors.overlayScrim
    Accessible.role: Accessible.Dialog
    Accessible.name: qsTr("Keyboard shortcuts")
    Accessible.description: qsTr("List of keyboard shortcuts. Press Escape to close.")

    function toggle() {
        open = !open
    }

    onOpenChanged: {
        if (open) {
            App.modalOpened("shortcuts")
            previousFocus = Window.window ? Window.window.activeFocusItem : null
            Qt.callLater(closeButton.forceActiveFocus)
        } else {
            App.modalClosed("shortcuts")
            if (previousFocus) {
                var target = previousFocus
                previousFocus = null
                if (target)
                    Qt.callLater(target.forceActiveFocus)
            }
        }
    }
    Component.onDestruction: App.modalClosed("shortcuts")

    // The sheet registers on the global modal stack, so the window-level
    // Escape shortcut routes here via modalEscapeRequested — close on it.
    Connections {
        target: App
        function onModalEscapeRequested(id) {
            if (root.open && id === "shortcuts")
                root.open = false
        }
    }

    Keys.onTabPressed: closeButton.forceActiveFocus()
    Keys.onBacktabPressed: closeButton.forceActiveFocus()
    // Belt-and-braces: the App modal stack also routes Escape here, this
    // covers the case where focus is inside the sheet already.
    Keys.onEscapePressed: root.open = false

    MouseArea {
        anchors.fill: parent
        onClicked: root.open = false
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(parent.width - 48, 600)
        height: Math.min(parent.height - 48, contentColumn.implicitHeight)
        radius: Theme.radiusLg
        color: Colors.surfaceOverlay
        border.color: Colors.surfaceBorderStrong
        border.width: 1
        clip: true

        MouseArea { anchors.fill: parent }

        CornerTicks {
            anchors.fill: parent
            inset: 10
            tickSize: 10
            thickness: 1
            color: Colors.accent40
            z: Theme.zLocal2
        }

        ColumnLayout {
            id: contentColumn
            anchors.fill: parent
            spacing: 0

            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 112
                clip: true

                Honeycomb {
                    anchors.fill: parent
                    cellSize: Theme.honeycombCellLg
                    lineColor: Colors.honeycombLineFaint
                    focusX: width * 0.85
                    focusY: height * 0.5
                    fadeRadius: width * 0.55
                    depthEvery: 7
                    circuitEvery: 11
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 28
                    anchors.rightMargin: 20
                    spacing: Theme.spacingLg

                    HexBadge {
                        size: 46
                        iconName: "grid"
                        iconSize: 20
                        lineWidth: 1.5
                        lineColor: Colors.accent40
                        fillColor: Colors.accent10
                        iconColor: Colors.accent
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Column {
                        Layout.fillWidth: true
                        spacing: 4
                        Text {
                            text: qsTr("KEYBOARD CONTROL")
                            color: Colors.textMuted
                            font.family: Theme.fontLabel.family
                            font.pixelSize: Theme.fontLabel.pixelSize
                            font.weight: Font.Bold
                            font.letterSpacing: 1.2
                        }
                        Text {
                            width: parent.width
                            text: qsTr("Shortcuts")
                            color: Colors.textPrimary
                            font.family: Theme.fontHeadline.family
                            font.pixelSize: Theme.fontHeadline.pixelSize
                            font.weight: Font.Bold
                            wrapMode: Text.WordWrap
                        }
                        Text {
                            width: parent.width
                            text: qsTr("Move through the studio without breaking focus.")
                            color: Colors.textSecondary
                            font.family: Theme.fontUi.family
                            font.pixelSize: Theme.fontUi.pixelSize
                            wrapMode: Text.WordWrap
                        }
                    }

                    IconButton {
                        id: closeButton
                        name: "x"
                        iconSize: 16
                        emphasis: true
                        accessibleName: qsTr("Close shortcuts")
                        Layout.alignment: Qt.AlignTop
                        Layout.topMargin: 16
                        onClicked: root.open = false
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: Colors.surfaceBorder
            }

            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredHeight: Math.min(330, shortcutGrid.implicitHeight + 40)
                Layout.leftMargin: 24
                Layout.rightMargin: 24
                Layout.topMargin: 20
                Layout.bottomMargin: 20
                contentWidth: width
                contentHeight: shortcutGrid.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: StyledScrollBar { thin: true }

                GridLayout {
                    id: shortcutGrid
                    width: parent.width
                    columns: 2
                    columnSpacing: Theme.spacingMd
                    rowSpacing: Theme.spacingMd

                    Repeater {
                        model: [
                            { keys: "Space", desc: qsTr("Start or stop the current swap") },
                            { keys: "F12", desc: qsTr("Start or stop recording") },
                            { keys: "Esc", desc: qsTr("Close the topmost panel or dialog") },
                            { keys: "Ctrl+E", desc: qsTr("Show or hide prompt controls") },
                            { keys: "Ctrl+P", desc: qsTr("Open the clean preview window") },
                            { keys: "Ctrl+Shift+P", desc: qsTr("Pop out the live stage") },
                            { keys: "?", desc: qsTr("Open this shortcut reference") },
                            { keys: "Ctrl+Shift+C", desc: qsTr("Toggle preview clean mode") }
                        ]

                        delegate: Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.max(60, shortcutText.implicitHeight + 24)
                            color: Colors.surfaceRaised
                            border.color: Colors.surfaceBorderSubtle
                            border.width: 1
                            radius: Theme.radiusMd

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 12
                                anchors.rightMargin: 12
                                spacing: Theme.spacingMd

                                Rectangle {
                                    Layout.preferredWidth: 96
                                    Layout.preferredHeight: 36
                                    color: Colors.surfaceElevated
                                    border.color: Colors.surfaceBorderStrong
                                    border.width: 1
                                    radius: Theme.radiusSm
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.keys
                                        color: Colors.textPrimary
                                        font.family: Theme.fontMono.family
                                        font.pixelSize: Theme.fontMono.pixelSize
                                        font.weight: Font.Bold
                                        font.letterSpacing: 0.5
                                    }
                                }

                                Text {
                                    id: shortcutText
                                    Layout.fillWidth: true
                                    text: modelData.desc
                                    color: Colors.textSecondary
                                    font.family: Theme.fontUi.family
                                    font.pixelSize: Theme.fontUi.pixelSize
                                    wrapMode: Text.WordWrap
                                    lineHeight: 1.35
                                }
                            }
                        }
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 48
                color: Colors.surfaceRaised

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 28
                    anchors.rightMargin: 28
                    spacing: Theme.spacingSm
                    Hexagon {
                        size: 8
                        lineWidth: 0
                        fillColor: Colors.textMuted
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("F11 toggles fullscreen in the preview window.")
                        color: Colors.textMuted
                        font.family: Theme.fontUi.family
                        font.pixelSize: Theme.fontSmall.pixelSize
                        wrapMode: Text.WordWrap
                    }
                }
            }
        }
    }
}
