import QtQuick
import QtQuick.Controls
import QtQuick.Window
import QtMultimedia
import LiveMorph

ApplicationWindow {
    id: root
    font: Theme.fontUi
    title: qsTr("%1 OUTPUT").arg(Constants.appName)
    width: 480
    height: 300
    minimumWidth: 480
    minimumHeight: 300
    color: Colors.black
    flags: Qt.Window | Qt.WindowStaysOnTopHint | Qt.FramelessWindowHint
    visible: false

    property point dragOffset

    // Qt 6.12: VideoOutput.videoSink is read-only and each VideoOutput owns
    // its internal sink — feed the output's OWN sink from the peer.
    function bindSink() {
        Session.bindPopoutVideoOutput(videoOut)
    }
    function unbindSink() {
        Session.unbindPopoutVideoOutput()
    }
    // Lifecycle: bind only while the window is shown; unbind on hide (and on
    // destruction/close) so a hidden popout never holds an aux sink.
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
        function onPopoutVideoSinkChanged() { if (root.visible) root.bindSink() }
    }

    onClosing: {
        // Hide the reusable window instead of destroying it: the existing
        // onVisibleChanged handler already unbinds the video sink, and keeping
        // the window alive avoids recreating the whole window tree on reopen.
        root.unbindSink()
        root.close();
    }

    // Frameless window: keyboard path to close.
    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
            root.close()
            event.accepted = true
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Colors.black
        border.color: Colors.white10
        border.width: 1
        radius: Theme.radiusLg
        clip: true

        Honeycomb {
            anchors.fill: parent
            cellSize: Theme.honeycombCell
            lineColor: Colors.honeycombOnBlack
            opacity: 0.5
        }

        // Hex-tech corner frame on the popout surface
        CornerTicks {
            anchors.fill: parent
            inset: 6
            tickSize: 10
            thickness: 1.5
            color: Colors.white15
        }

        VideoOutput {
            id: videoOut
            anchors.fill: parent
            fillMode: VideoOutput.PreserveAspectFit
            visible: Session.isActive && Session.popoutVideoSink !== null
        }
        // (popout sink bound on first show via onVisibleChanged; unbound on
        // hide — see above)

        // Empty state
        Column {
            anchors.centerIn: parent
            spacing: 6
            visible: !(Session.isActive && Session.popoutVideoSink !== null)

            Item {
                width: 44; height: 44
                anchors.horizontalCenter: parent.horizontalCenter
                Hexagon {
                    anchors.centerIn: parent
                    size: 44
                    lineWidth: 1.5
                    lineColor: Colors.white35
                }
                Image {
                    anchors.centerIn: parent
                    asynchronous: true
                    source: "qrc:/assets/livemorph-icon.png"
                    width: 22
                    sourceSize: Qt.size(44, 44)
                    height: 22
                    opacity: 0.4
                    fillMode: Image.PreserveAspectFit
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("WAITING FOR OUTPUT")
                color: Colors.textMuted
                font.pixelSize: Theme.fontLabel.pixelSize
                opacity: 0.45
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("START A MORPH TO BEGIN")
                color: Colors.textMuted
                font.family: Theme.fontMono.family
                font.pixelSize: Theme.fontMicro.pixelSize
                font.letterSpacing: 1.5
            }
        }

        // Title drag bar
        Rectangle {
            id: dragBar
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: 28
            color: Colors.raised95
            border.color: Colors.divider
            border.width: 1

            Accessible.role: Accessible.TitleBar
            Accessible.name: root.title
            // Top hairline (the outer clip already rounds the corners; no
            // square overlay needed)
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 1
                color: Colors.insetHighlightSoft
            }

            Row {
                anchors.left: parent.left
                anchors.leftMargin: Theme.spacingMd
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6

                Hexagon {
                    size: 9
                    lineWidth: 0
                    fillColor: Session.isActive ? Colors.accent80 : Colors.textMuted
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: qsTr("LIVE MORPH OUTPUT")
                    color: Colors.textMuted
                    font.family: Theme.fontMono.family
                    font.pixelSize: Theme.fontMicro.pixelSize
                    font.weight: Font.Bold
                    font.letterSpacing: 1.5
                }
            }

            // Drag region declared BEFORE the close button so the close
            // button (and its expanded hit area) stays on top and clickable.
            MouseArea {
                anchors.fill: parent
                anchors.rightMargin: Theme.spacing2xl
                onPressed: function(m) {
                    root.dragOffset = Qt.point(m.x, m.y)
                }
                onPositionChanged: function(m) {
                    if (pressed) {
                        root.x += m.x - root.dragOffset.x
                        root.y += m.y - root.dragOffset.y
                    }
                }
            }

            Rectangle {
                id: closeBtn
                width: 24
                height: 24
                radius: Theme.radiusSm
                anchors.right: parent.right
                anchors.rightMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                color: closeOverlayMa.containsMouse ? Colors.overlay50 : Colors.transparent

                activeFocusOnTab: true
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("CLOSE")
                Accessible.focusable: true
                Keys.onReturnPressed: function(event) { root.close(); event.accepted = true }
                Keys.onSpacePressed: function(event) { root.close(); event.accepted = true }
                Keys.onEnterPressed: function(event) { root.close(); event.accepted = true }
                FocusRing { shown: closeBtn.activeFocus; ringRadius: Theme.radiusSm }

                Icon {
                    anchors.centerIn: parent
                    name: "x"
                    size: 12
                    color: closeOverlayMa.containsMouse ? Colors.textPrimary : Colors.textMuted
                    opacity: closeOverlayMa.containsMouse ? 1.0 : 0.5
                }

                MouseArea {
                    id: closeOverlayMa
                    anchors.fill: parent
                    anchors.margins: -Theme.spacingSm // ≥36px hit on the 24px button
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.close()
                }
            }
        }
    }
}
