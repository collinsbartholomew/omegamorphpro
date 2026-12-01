import QtQuick
import QtQuick.Controls
import OmegaMorph

Rectangle {
    id: root

    property var videoSurface: null
    property string layoutMode: "pip"
    property bool showLayoutControls: true
    property bool showConnection: true
    property bool openRecordingOnDownload: true

    readonly property bool hasRecording: Media.recordingPath.length > 0
    readonly property bool fullscreenActive: root.videoSurface !== null && root.videoSurface !== undefined && root.videoSurface.fullscreen !== undefined ? root.videoSurface.fullscreen : false
    readonly property int targetHeight: Platform.mobile || root.width < Metrics.mobileBreakpoint ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin

    signal stopRequested()
    signal fullscreenRequested()
    signal downloadRequested(string path)
    signal layoutRequested(string mode)

    implicitHeight: Math.max(Metrics.toolbarHeight, controlFlow.implicitHeight + 2 * Metrics.spacingSm)
    height: implicitHeight
    color: Colors.card
    border.color: Colors.border
    border.width: 1
    clip: true

    Accessible.role: Accessible.ToolBar
    Accessible.name: qsTr("Stage controls")

    function stopSession() {
        if (Session.active)
            Session.stopSession("user")
        root.stopRequested()
    }

    function requestFullscreen() {
        if (root.videoSurface !== null && root.videoSurface !== undefined && root.videoSurface.toggleFullscreen !== undefined)
            root.videoSurface.toggleFullscreen()
        root.fullscreenRequested()
    }

    function localFileUrl(path) {
        if (path.indexOf("file:") === 0)
            return path
        let normalized = path.replace(/\\/g, "/")
        if (normalized.indexOf("//") === 0)
            return "file:" + encodeURI(normalized).replace(/#/g, "%23").replace(/\?/g, "%3F")
        if (normalized.charAt(0) !== "/")
            normalized = "/" + normalized
        return "file://" + encodeURI(normalized).replace(/#/g, "%23").replace(/\?/g, "%3F")
    }

    function downloadRecording() {
        const path = Media.recordingPath
        if (path.length === 0 || Media.recording)
            return
        if (root.openRecordingOnDownload)
            Qt.openUrlExternally(root.localFileUrl(path))
        root.downloadRequested(path)
    }

    function selectLayout(mode) {
        if (mode !== "pip" && mode !== "side-by-side")
            return
        root.layoutMode = mode
        root.layoutRequested(mode)
    }

    ButtonGroup {
        id: layoutGroup
        exclusive: true
    }

    Flow {
        id: controlFlow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Metrics.spacingSm
        spacing: Metrics.spacingSm

        Button {
            width: Math.max(implicitWidth, root.targetHeight)
            height: Math.max(implicitHeight, root.targetHeight)
            id: stopButton
            visible: Session.active
            enabled: Session.active
            text: qsTr("Stop session")
            font: Theme.fontSmall
            Accessible.name: qsTr("Stop session")
            Accessible.description: qsTr("Stop the realtime session and its recording")
            onClicked: root.stopSession()
            background: Rectangle {
                color: stopButton.down ? Colors.mutedSurface : Colors.secondary
                radius: Metrics.radiusFull
                border.color: Colors.destructive
                border.width: 1
            }
            contentItem: Text {
                text: stopButton.text
                font: stopButton.font
                color: Colors.destructive
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }
        }

        Button {
            width: Math.max(implicitWidth, root.targetHeight)
            height: Math.max(implicitHeight, root.targetHeight)
            visible: Session.active || root.hasRecording
            text: root.fullscreenActive ? qsTr("Exit fullscreen") : qsTr("Expand video")
            font: Theme.fontSmall
            Accessible.name: root.fullscreenActive ? qsTr("Exit fullscreen") : qsTr("Expand video")
            Accessible.pressed: root.fullscreenActive
            onClicked: root.requestFullscreen()
        }

        Button {
            width: Math.max(implicitWidth, root.targetHeight)
            height: Math.max(implicitHeight, root.targetHeight)
            visible: root.hasRecording && !Session.active && !Media.recording
            text: qsTr("Download recording")
            font: Theme.fontSmall
            Accessible.name: qsTr("Download recording")
            Accessible.description: qsTr("Open the saved recording from the previous session")
            onClicked: root.downloadRecording()
        }

        ConnectionPill {
            visible: root.showConnection && Session.active
        }

        Button {
            width: Math.max(implicitWidth, root.targetHeight)
            height: Math.max(implicitHeight, root.targetHeight)
            visible: root.showLayoutControls
            text: root.width < Metrics.mobileBreakpoint ? qsTr("Split") : qsTr("Side by side")
            font: Theme.fontSmall
            checkable: true
            checked: root.layoutMode === "side-by-side"
            ButtonGroup.group: layoutGroup
            Accessible.name: qsTr("Use side-by-side input and output layout")
            onClicked: root.selectLayout("side-by-side")
        }

        Button {
            width: Math.max(implicitWidth, root.targetHeight)
            height: Math.max(implicitHeight, root.targetHeight)
            visible: root.showLayoutControls
            text: qsTr("PiP")
            font: Theme.fontSmall
            checkable: true
            checked: root.layoutMode === "pip"
            ButtonGroup.group: layoutGroup
            Accessible.name: qsTr("Use picture-in-picture input layout")
            onClicked: root.selectLayout("pip")
        }
    }
}
