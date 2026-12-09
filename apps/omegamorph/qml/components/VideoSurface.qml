import QtMultimedia
import QtQuick
import QtQuick.Window
import OmegaMorph

Rectangle {
    id: root

    property string kind: "stage"
    property alias surface: root.kind
    property alias output: videoOutput
    property bool autoBind: true
    property bool sinkBound: false
    property string boundKind: ""
    property int fillMode: VideoOutput.PreserveAspectFit
    property bool showPlaceholder: true
    property string placeholderText: ""
    property bool fullscreen: false
    property int previousWindowVisibility: Window.Windowed

    readonly property string normalizedKind: {
        const value = root.kind.toLowerCase()
        if (value === "input" || value === "local")
            return "input"
        if (value === "pip")
            return "pip"
        return "stage"
    }
    readonly property bool hasContent: root.normalizedKind === "stage" ? Session.hasFirstFrame : Media.sourceActive
    readonly property string stateText: {
        if (root.placeholderText.length > 0)
            return root.placeholderText
        if (root.normalizedKind === "stage") {
            if (!Session.active)
                return qsTr("No output yet")
            return Session.statusText
        }
        if (Media.sourceType === "none")
            return qsTr("Select video input")
        if (Media.sourceType === "camera" && Media.permissionStatus === "denied")
            return qsTr("Camera permission was denied")
        if (Media.sourceType === "camera")
            return qsTr("Camera is off")
        return qsTr("Preparing video")
    }

    implicitWidth: Metrics.videoPreviewWidth
    implicitHeight: Metrics.videoPreviewHeight
    color: Colors.background
    clip: true

    Accessible.role: Accessible.StaticText
    Accessible.name: (root.normalizedKind === "stage" ? qsTr("Output video") : qsTr("Input video")) + ". " + (root.hasContent ? qsTr("Video available") : root.stateText)

    function bindSink() {
        if (!root.autoBind || !root.visible)
            return false
        if (root.sinkBound && root.boundKind === root.normalizedKind)
            return true
        if (root.sinkBound)
            root.unbindSink()
        let bound = false
        if (root.normalizedKind === "input")
            bound = Media.bindInputVideoOutput(videoOutput)
        else if (root.normalizedKind === "pip")
            bound = Media.bindPipVideoOutput(videoOutput)
        else
            bound = Media.bindStageVideoOutput(videoOutput)
        root.sinkBound = bound
        root.boundKind = bound ? root.normalizedKind : ""
        return bound
    }

    function unbindSink() {
        if (!root.sinkBound)
            return
        if (root.boundKind === "input")
            Media.unbindInputVideoOutput()
        else if (root.boundKind === "pip")
            Media.unbindPipVideoOutput()
        else if (root.boundKind === "stage")
            Media.unbindStageVideoOutput()
        root.sinkBound = false
        root.boundKind = ""
    }

    function setFullscreen(active) {
        const window = root.Window.window
        if (window === null)
            return
        if (active) {
            if (!root.fullscreen)
                root.previousWindowVisibility = window.visibility
            window.visibility = Window.FullScreen
        } else if (root.fullscreen) {
            window.visibility = root.previousWindowVisibility === Window.FullScreen ? Window.Windowed : root.previousWindowVisibility
        }
        root.fullscreen = window.visibility === Window.FullScreen
    }

    function toggleFullscreen() {
        root.setFullscreen(!root.fullscreen)
    }

    onNormalizedKindChanged: root.bindSink()
    onAutoBindChanged: {
        if (root.autoBind) {
            root.bindSink()
        } else {
            initialBindTimer.stop()
            root.unbindSink()
        }
    }
    onVisibleChanged: {
        if (root.visible) {
            root.bindSink()
        } else {
            initialBindTimer.stop()
            root.unbindSink()
        }
    }

    Component.onCompleted: initialBindTimer.restart()
    Component.onDestruction: {
        initialBindTimer.stop()
        root.unbindSink()
    }

    Connections {
        target: App
        function onEscapeRequested() {
            if (root.fullscreen)
                root.setFullscreen(false)
        }
    }

    Timer {
        id: initialBindTimer

        interval: 0
        repeat: false
        onTriggered: root.bindSink()
    }

    VideoOutput {
        id: videoOutput
        anchors.fill: parent
        fillMode: root.fillMode
        Accessible.ignored: true
    }

    Rectangle {
        anchors.fill: parent
        visible: root.showPlaceholder && !root.hasContent
        color: Colors.card

        Text {
            anchors.centerIn: parent
            width: Math.max(0, Math.min(parent.width - 2 * Metrics.spacingXl, 420))
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: root.stateText
            color: Colors.mutedForeground
            font: Theme.fontBody
            textFormat: Text.PlainText
            Accessible.ignored: true
        }
    }

    Connections {
        target: root.Window.window
        function onVisibilityChanged() {
            const window = root.Window.window
            if (window !== null)
                root.fullscreen = window.visibility === Window.FullScreen
        }
    }
}
