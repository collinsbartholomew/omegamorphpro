import LiveMorph
import QtMultimedia
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window

ApplicationWindow {
    id: root

    font: Theme.fontUi

    property bool cleanMode: false
    // Single source for the chrome bar height — the VideoOutput bottom margin
    // and the bar itself must never drift apart.
    readonly property int chromeBarHeight: 32

    // Qt 6.12: VideoOutput.videoSink is read-only and each VideoOutput owns
    // its internal sink — feed the output's OWN sink from the peer.
    function bindSink() {
        Session.bindPreviewVideoOutput(videoOut)
    }
    function unbindSink() {
        Session.unbindPreviewVideoOutput()
    }
    // Lifecycle: bind only while the window is shown; unbind on hide (and on
    // destruction/close) so a hidden preview never holds an aux sink.
    onVisibleChanged: {
        if (visible)
            root.bindSink()
        else
            root.unbindSink()
    }
    Component.onDestruction: root.unbindSink()
    Connections {
        target: Session
        function onPeerVideoSinkChanged() { if (root.visible) root.bindSink() }
        function onPreviewVideoSinkChanged() { if (root.visible) root.bindSink() }
    }

    title: qsTr("PREVIEW WINDOW")
    width: 1280
    height: 720
    minimumWidth: 640
    minimumHeight: 360
    color: Colors.black
    flags: Qt.Window
    visible: false
    onClosing: {
        // Hide the reusable window instead of destroying it: the existing
        // onVisibleChanged handler already unbinds the video sink, and keeping
        // the window alive avoids recreating the whole window tree on reopen.
        root.unbindSink()
        root.close();
    }

    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_C && event.modifiers === (Qt.ControlModifier | Qt.ShiftModifier)) {
            root.cleanMode = !root.cleanMode
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_F11) {
            root.visibility = root.visibility === Window.FullScreen ? Window.Windowed : Window.FullScreen
            event.accepted = true
        } else if (event.key === Qt.Key_Escape && root.visibility === Window.FullScreen) {
            root.visibility = Window.Windowed
            event.accepted = true
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Colors.black
        clip: true

        Honeycomb {
            anchors.fill: parent
            cellSize: Theme.honeycombCellLg
            lineColor: Colors.honeycombOnBlack
            highlightCells: ["4,2", "5,2", "4,3", "6,3", "5,4"]
            opacity: 0.6
        }

        // Hex-tech corner frame on the preview surface
        CornerTicks {
            anchors.fill: parent
            inset: 8
            tickSize: 12
            thickness: 1.5
            color: Colors.white15
        }

        VideoOutput {
            id: videoOut

            anchors.fill: parent
            anchors.bottomMargin: !root.cleanMode ? root.chromeBarHeight : 0
            fillMode: VideoOutput.PreserveAspectFit
            visible: Session.isActive && Session.previewVideoSink !== null

        }

        // Feed this output's own sink from the peer's aux-sink fan-out.
        // (Bound on first show via onVisibleChanged; unbound on hide.)

        // Empty state
        Column {
            anchors.centerIn: parent
            spacing: Theme.spacingSm
            visible: !(Session.isActive && Session.previewVideoSink !== null)

            Item {
                width: 72; height: 72
                anchors.horizontalCenter: parent.horizontalCenter
                Hexagon {
                    anchors.centerIn: parent
                    size: 72
                    lineWidth: 2
                    lineColor: Colors.white35
                }
                Image {
                    anchors.centerIn: parent
                    asynchronous: true
                    source: "qrc:/assets/livemorph-icon.png"
                    width: 40
                    sourceSize: Qt.size(80, 80)
                    height: 40
                    opacity: 0.5
                    fillMode: Image.PreserveAspectFit
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("LIVEMORPH LIVE PREVIEW")
                color: Colors.textPrimary
                font.pixelSize: Theme.fontXl.pixelSize
                font.weight: Font.Bold
                opacity: 0.6
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("WAITING FOR FIRST FRAME…")
                color: Colors.textSecondary
                font.pixelSize: Theme.fontSmall.pixelSize
                opacity: 0.5
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("START OBS STREAM IN THE MAIN WINDOW")
                color: Colors.textSecondary
                font.pixelSize: Theme.fontMonoTiny.pixelSize
                opacity: 0.3
            }

            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                width: obsInfoCol.implicitWidth + 40
                height: obsInfoCol.implicitHeight + 20
                radius: Theme.radiusMd
                color: Colors.surfaceRaised
                border.color: Colors.surfaceBorder
                border.width: 1

                ColumnLayout {
                    id: obsInfoCol
                    anchors.centerIn: parent
                    spacing: Theme.spacingXs

                    Text {
                        text: qsTr("CAPTURE THIS WINDOW IN OBS USING WINDOW CAPTURE")
                        color: Colors.textSecondary
                        font.pixelSize: Theme.fontLabel.pixelSize
                        font.family: Theme.fontMono.family
                        opacity: 0.6
                        Layout.alignment: Qt.AlignHCenter
                    }

                    Text {
                        text: qsTr("WINDOW TITLE: %1").arg(root.title)
                        color: Colors.textMuted
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                        font.family: Theme.fontMono.family
                        Layout.alignment: Qt.AlignHCenter
                    }
                }
            }
        }

        // Hover toolbar (top-right, auto-hide)
        Rectangle {
            id: hoverToolbar
            visible: !root.cleanMode && hoverArea.containsMouse
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: Theme.spacingMd
            width: hoverRow.implicitWidth + 16
            height: 32
            radius: Theme.radiusSm
            color: Colors.surfaceGlassStrong
            border.color: Colors.surfaceBorder
            border.width: 1


            Row {
                id: hoverRow
                anchors.centerIn: parent
                spacing: Theme.spacingXs

                Rectangle {
                    id: cleanModeBtnRect
                    width: cleanModeBtn.implicitWidth + 16
                    height: 24
                    radius: Theme.radiusSm
                    color: root.cleanMode ? Colors.accentMuted : Colors.transparent
                    border.color: root.cleanMode ? Colors.accent : Colors.transparent
                    border.width: 1

                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: cleanModeBtn.text
                    Accessible.focusable: true
                    Keys.onReturnPressed: function(event) { root.cleanMode = !root.cleanMode; event.accepted = true }
                    Keys.onSpacePressed: function(event) { root.cleanMode = !root.cleanMode; event.accepted = true }
                    Keys.onEnterPressed: function(event) { root.cleanMode = !root.cleanMode; event.accepted = true }
                    FocusRing { shown: cleanModeBtnRect.activeFocus; ringRadius: Theme.radiusSm }

                    Text {
                        id: cleanModeBtn
                        anchors.centerIn: parent
                        text: root.cleanMode ? qsTr("SHOW FOOTER") : qsTr("CLEAN MODE")
                        color: root.cleanMode ? Colors.accent : Colors.textSecondary
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                        font.family: Theme.fontMono.family
                    }

                    MouseArea {
                        anchors.fill: parent
                        anchors.margins: -Theme.spacingSm // ≥36px hit on the 24px button
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.cleanMode = !root.cleanMode
                    }
                }

                Rectangle {
                    id: fsBtnRect
                    width: fsBtn.implicitWidth + 16
                    height: 24
                    radius: Theme.radiusSm
                    color: Colors.transparent

                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: fsBtn.text
                    Accessible.focusable: true
                    function toggleFs() {
                        root.visibility = root.visibility === Window.FullScreen ? Window.Windowed : Window.FullScreen
                    }
                    Keys.onReturnPressed: function(event) { fsBtnRect.toggleFs(); event.accepted = true }
                    Keys.onSpacePressed: function(event) { fsBtnRect.toggleFs(); event.accepted = true }
                    Keys.onEnterPressed: function(event) { fsBtnRect.toggleFs(); event.accepted = true }
                    FocusRing { shown: fsBtnRect.activeFocus; ringRadius: Theme.radiusSm }

                    Text {
                        id: fsBtn
                        anchors.centerIn: parent
                        text: root.visibility === Window.FullScreen ? qsTr("EXIT FULLSCREEN") : qsTr("FULLSCREEN")
                        color: Colors.textSecondary
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                        font.family: Theme.fontMono.family
                    }

                    MouseArea {
                        anchors.fill: parent
                        anchors.margins: -Theme.spacingSm // ≥36px hit on the 24px button
                        cursorShape: Qt.PointingHandCursor
                        onClicked: fsBtnRect.toggleFs()
                    }
                }
            }
        }

        // Invisible hover area for the toolbar. Declared AFTER the toolbar in
        // the file, so it must accept no buttons itself — otherwise it would
        // eat the clicks meant for the toolbar buttons stacked underneath it.
        // (Hover tracking is unaffected by acceptedButtons.)
        MouseArea {
            id: hoverArea
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: Theme.spacingXs
            width: 200
            height: 50
            hoverEnabled: true
            acceptedButtons: Qt.NoButton
            visible: !root.cleanMode
        }

        // Hamburger restore button (clean mode)
        Rectangle {
            id: restoreBtn
            visible: root.cleanMode
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: Theme.spacingSm
            width: 28
            height: 28
            radius: Theme.radiusSm
            color: Colors.overlayScrim

            activeFocusOnTab: true
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("SHOW FOOTER")
            Accessible.focusable: true
            Keys.onReturnPressed: function(event) { root.cleanMode = false; event.accepted = true }
            Keys.onSpacePressed: function(event) { root.cleanMode = false; event.accepted = true }
            Keys.onEnterPressed: function(event) { root.cleanMode = false; event.accepted = true }
            FocusRing { shown: restoreBtn.activeFocus; ringRadius: Theme.radiusSm }

            Icon {
                anchors.centerIn: parent
                name: "menu"
                size: 14
                color: Colors.textSecondary
            }

            MouseArea {
                anchors.fill: parent
                anchors.margins: -Theme.spacingXs // ≥36px hit on the 28px button
                cursorShape: Qt.PointingHandCursor
                onClicked: root.cleanMode = false
            }
        }

        // Chrome bar at bottom
        Rectangle {
            visible: !root.cleanMode
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: root.chromeBarHeight
            color: Colors.surfaceRaised
            border.color: Colors.surfaceBorder
            border.width: 1

            Row {
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.leftMargin: Theme.spacingLg
                spacing: Theme.spacingMd

                Text {
                    text: qsTr("LIVEMORPH PREVIEW / %1×%2").arg(root.width).arg(root.height)
                    color: Colors.textMuted
                    font: Theme.fontMicro
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Row {
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                anchors.rightMargin: Theme.spacingLg
                spacing: Theme.spacingMd

                Text {
                    text: Constants.organization
                    color: Colors.textMuted
                    font: Theme.fontMicro
                    anchors.verticalCenter: parent.verticalCenter
                }

                Rectangle {
                    width: 1
                    height: 12
                    color: Colors.divider
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    id: supportLink
                    text: qsTr("SUPPORT")
                    color: Colors.accentHover
                    font: Theme.fontMicro
                    anchors.verticalCenter: parent.verticalCenter

                    activeFocusOnTab: true
                    Accessible.role: Accessible.Link
                    Accessible.name: qsTr("SUPPORT")
                    Accessible.focusable: true
                    Keys.onReturnPressed: function(event) { Qt.openUrlExternally(Constants.urlSupport); event.accepted = true }
                    Keys.onSpacePressed: function(event) { Qt.openUrlExternally(Constants.urlSupport); event.accepted = true }
                    Keys.onEnterPressed: function(event) { Qt.openUrlExternally(Constants.urlSupport); event.accepted = true }
                    FocusRing { shown: supportLink.activeFocus; ringRadius: Theme.radiusXs }

                    MouseArea {
                        anchors.fill: parent
                        anchors.margins: -Theme.spacingXs
                        cursorShape: Qt.PointingHandCursor
                        onClicked: Qt.openUrlExternally(Constants.urlSupport)
                    }
                }
            }
        }

    }

}
