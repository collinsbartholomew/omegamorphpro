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
    // Theme.zPip contract: over stage content, but below the stage error
    // card while the session is in an error state (ported from the
    // apps/livemorph/qml/dashboard/InputPiP.qml z ladder).
    readonly property bool belowStage: Session.connectionStatus === "error"
            || Session.connectionStatus === "insufficient_credits"
    readonly property string inputLabel: {
        if (Media.sourceType === "camera")
            return Media.currentDeviceName.length > 0 ? Media.currentDeviceName : qsTr("CAMERA")
        if (Media.sourceType === "upload")
            return qsTr("UPLOADED VIDEO")
        if (Media.sourceType === "example")
            return qsTr("EXAMPLE VIDEO")
        return qsTr("NO INPUT")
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
    z: root.belowStage ? Theme.zUnder : Theme.zPip
    radius: Metrics.radiusBase
    color: Colors.background
    border.color: Colors.border
    border.width: Metrics.borderWidth
    clip: true

    // Hex-tech frame on the PiP (signature motif, state-colored).
    CornerTicks {
        anchors.fill: parent
        inset: 4
        tickSize: 10
        thickness: 2
        color: Qt.rgba(Colors.accent.r, Colors.accent.g, Colors.accent.b, 0.35)
        Accessible.ignored: true
    }

    activeFocusOnTab: true
    Accessible.focusable: true
    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("INPUT PREVIEW: %1").arg(root.inputLabel)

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
            text: qsTr("INPUT")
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
            text: qsTr("CHANGE INPUT")
            font: Theme.fontButton
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("CHANGE VIDEO INPUT")
            Accessible.description: qsTr("CHOOSE A CAMERA, UPLOADED VIDEO, OR EXAMPLE")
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
        Accessible.name: qsTr("LIVE INPUT: %1").arg(root.inputLabel)
    }

    Button {
        id: changeInputOverlayButton

        width: Math.min(parent.width - 2 * Metrics.spacingSm, Math.max(96, implicitWidth))
        height: root.targetHeight
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: Metrics.spacingSm
        visible: root.overlay && root.showChangeInput
        text: qsTr("CHANGE INPUT")
        font: Theme.fontButton
        Accessible.role: Accessible.Button
        Accessible.name: qsTr("CHANGE VIDEO INPUT")
        Accessible.description: qsTr("CHOOSE A CAMERA, UPLOADED VIDEO, OR EXAMPLE")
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
