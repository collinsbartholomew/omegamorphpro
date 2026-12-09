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
    signal layoutRequested(string mode)

    implicitHeight: Math.max(Metrics.toolbarHeight, controlFlow.implicitHeight + 2 * Metrics.spacingSm)
    height: implicitHeight
    color: Colors.card
    border.color: Colors.border
    border.width: Metrics.borderWidth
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
            font: Theme.fontButton
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Stop session")
            Accessible.description: qsTr("Stop the realtime session and its recording")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && stopButton.enabled)
                    stopButton.clicked();
                event.accepted = stopButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && stopButton.enabled)
                    stopButton.clicked();
                event.accepted = stopButton.enabled;
            }
            onClicked: root.stopSession()
            background: Rectangle {
                color: stopButton.down ? Colors.mutedSurface : Colors.secondary
                radius: Metrics.radiusFull
                border.color: Colors.destructive
                border.width: Metrics.borderWidth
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
            id: fullscreenButton

            width: Math.max(implicitWidth, root.targetHeight)
            height: Math.max(implicitHeight, root.targetHeight)
            visible: Session.active || root.hasRecording
            enabled: root.videoSurface !== null && root.videoSurface.toggleFullscreen !== undefined
            text: root.fullscreenActive ? qsTr("Exit fullscreen") : qsTr("Expand video")
            font: Theme.fontButton
            Accessible.role: Accessible.Button
            Accessible.name: root.fullscreenActive ? qsTr("Exit fullscreen") : qsTr("Expand video")
            Accessible.pressed: root.fullscreenActive
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && fullscreenButton.enabled)
                    fullscreenButton.clicked();
                event.accepted = fullscreenButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && fullscreenButton.enabled)
                    fullscreenButton.clicked();
                event.accepted = fullscreenButton.enabled;
            }
            onClicked: root.requestFullscreen()
        }

        Button {
            id: downloadRecordingButton

            width: Math.max(implicitWidth, root.targetHeight)
            height: Math.max(implicitHeight, root.targetHeight)
            visible: root.hasRecording && !Session.active && !Media.recording
            enabled: Media.recordingPath.length > 0 && !Media.recording
            text: qsTr("Download recording")
            font: Theme.fontButton
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Download recording")
            Accessible.description: qsTr("Open the saved recording from the previous session")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && downloadRecordingButton.enabled)
                    downloadRecordingButton.clicked();
                event.accepted = downloadRecordingButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && downloadRecordingButton.enabled)
                    downloadRecordingButton.clicked();
                event.accepted = downloadRecordingButton.enabled;
            }
            onClicked: root.downloadRecording()
        }

        ConnectionPill {
            visible: root.showConnection && Session.active
        }

        Button {
            id: sideBySideButton

            width: Math.max(implicitWidth, root.targetHeight)
            height: Math.max(implicitHeight, root.targetHeight)
            visible: root.showLayoutControls
            text: root.width < Metrics.mobileBreakpoint ? qsTr("Split") : qsTr("Side by side")
            font: Theme.fontButton
            checkable: true
            checked: root.layoutMode === "side-by-side"
            ButtonGroup.group: layoutGroup
            Accessible.role: Accessible.Button
            Accessible.checkable: true
            Accessible.checked: root.layoutMode === "side-by-side"
            Accessible.name: qsTr("Use side-by-side input and output layout")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && sideBySideButton.enabled)
                    sideBySideButton.clicked();
                event.accepted = sideBySideButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && sideBySideButton.enabled)
                    sideBySideButton.clicked();
                event.accepted = sideBySideButton.enabled;
            }
            onClicked: root.selectLayout("side-by-side")
        }

        Button {
            id: pipButton

            width: Math.max(implicitWidth, root.targetHeight)
            height: Math.max(implicitHeight, root.targetHeight)
            visible: root.showLayoutControls
            text: qsTr("PiP")
            font: Theme.fontButton
            checkable: true
            checked: root.layoutMode === "pip"
            ButtonGroup.group: layoutGroup
            Accessible.role: Accessible.Button
            Accessible.checkable: true
            Accessible.checked: root.layoutMode === "pip"
            Accessible.name: qsTr("Use picture-in-picture input layout")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && pipButton.enabled)
                    pipButton.clicked();
                event.accepted = pipButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && pipButton.enabled)
                    pipButton.clicked();
                event.accepted = pipButton.enabled;
            }
            onClicked: root.selectLayout("pip")
        }
    }
}
