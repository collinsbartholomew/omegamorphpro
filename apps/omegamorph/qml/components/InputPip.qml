import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import OmegaMorph

Rectangle {
    id: root

    property string layoutMode: "pip"
    property alias layout: root.layoutMode
    property int pipWidth: 200
    property bool showChangeInput: true
    property int targetHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
    property alias videoSurface: inputSurface

    readonly property bool overlay: root.layoutMode.toLowerCase() === "pip"
    readonly property string inputLabel: {
        if (Media.sourceType === "camera")
            return Media.currentDeviceName.length > 0 ? Media.currentDeviceName : qsTr("Camera")
        if (Media.sourceType === "upload")
            return qsTr("Uploaded video")
        if (Media.sourceType === "example")
            return qsTr("Example video")
        return qsTr("No input")
    }

    signal changeInputRequested()

    implicitWidth: root.overlay ? root.pipWidth : 320
    implicitHeight: root.width * 9 / 16 + (root.overlay ? 0 : header.height)
    width: implicitWidth
    height: implicitHeight
    anchors.right: root.overlay && parent ? parent.right : undefined
    anchors.bottom: root.overlay && parent ? parent.bottom : undefined
    anchors.rightMargin: Metrics.spacingMd
    anchors.bottomMargin: Metrics.spacingMd
    radius: Metrics.radiusBase
    color: Colors.background
    border.color: Colors.border
    border.width: Metrics.borderWidth
    clip: true

    activeFocusOnTab: true
    Accessible.focusable: true
    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Input preview: %1").arg(root.inputLabel)

    RowLayout {
        id: header
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: root.overlay ? 0 : root.targetHeight
        visible: !root.overlay
        spacing: Metrics.spacingSm

        Text {
            id: headerText

            Layout.fillWidth: true
            Layout.leftMargin: Metrics.spacingMd
            text: qsTr("Input")
            color: Colors.foreground
            font: Theme.fontBody
            elide: Text.ElideRight
            textFormat: Text.PlainText
        }

        Button {
            id: changeInputHeaderButton

            visible: root.showChangeInput
            Layout.minimumHeight: root.targetHeight
            Layout.maximumWidth: Math.max(0, root.width - headerText.implicitWidth - header.spacing - Metrics.spacingMd)
            text: qsTr("Change input")
            font: Theme.fontButton
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Change video input")
            Accessible.description: qsTr("Choose a camera, uploaded video, or example")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && changeInputHeaderButton.enabled)
                    changeInputHeaderButton.clicked();
                event.accepted = changeInputHeaderButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && changeInputHeaderButton.enabled)
                    changeInputHeaderButton.clicked();
                event.accepted = changeInputHeaderButton.enabled;
            }
            onClicked: root.changeInputRequested()
        }
    }

    VideoSurface {
        id: inputSurface
        kind: root.overlay ? "pip" : "input"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.top: root.overlay ? parent.top : header.bottom
        showPlaceholder: true
        Accessible.name: qsTr("Live input: %1").arg(root.inputLabel)
    }

    Button {
        id: changeInputOverlayButton

        width: Math.min(parent.width - 2 * Metrics.spacingSm, Math.max(96, implicitWidth))
        height: root.targetHeight
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: Metrics.spacingSm
        visible: root.overlay && root.showChangeInput
        text: qsTr("Change input")
        font: Theme.fontButton
        Accessible.role: Accessible.Button
        Accessible.name: qsTr("Change video input")
        Accessible.description: qsTr("Choose a camera, uploaded video, or example")
        Keys.onReturnPressed: function(event) {
            if (!event.isAutoRepeat && changeInputOverlayButton.enabled)
                changeInputOverlayButton.clicked();
            event.accepted = changeInputOverlayButton.enabled;
        }
        Keys.onEnterPressed: function(event) {
            if (!event.isAutoRepeat && changeInputOverlayButton.enabled)
                changeInputOverlayButton.clicked();
            event.accepted = changeInputOverlayButton.enabled;
        }
        onClicked: root.changeInputRequested()
    }
}
