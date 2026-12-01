pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Item {
    id: root

    objectName: "realtimeStage"

    property string modelFamily: "lucy"
    property var examples: []
    property string layoutMode: "pip"
    property bool inputSelectorVisible: false
    property alias outputSurface: outputSurface
    property alias stageControls: controls
    property alias inputPanel: inputPanel

    readonly property bool sideBySide: root.layoutMode === "side-by-side"
    readonly property bool compact: width < Metrics.mobileBreakpoint
    readonly property int overlayMargin: root.compact ? Metrics.spacingSm : Metrics.spacingLg

    signal changeInputRequested()
    signal sourceSelected(string kind, url sourceUrl)
    signal layoutChangeRequested(string mode)
    signal stopRequested()

    implicitWidth: Metrics.contentWidth
    implicitHeight: Math.max(Metrics.contentWidthNarrow * 9 / 16 + controls.implicitHeight, width * 9 / 16 + controls.implicitHeight)
    clip: true

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Realtime video stage")

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        Item {
            id: stageArea

            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: Metrics.contentWidthNarrow * 9 / 16
            clip: true

            VideoSurface {
                id: outputSurface

                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: root.sideBySide ? parent.width / 2 : parent.width
                kind: "stage"
                placeholderText: Session.active ? Session.statusText : qsTr("Start a realtime session to see transformed video")
            }

            InputPip {
                id: sideInput

                anchors.left: outputSurface.right
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                visible: root.sideBySide
                layoutMode: "side-by-side"
                targetHeight: root.compact || Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                showChangeInput: true
                onChangeInputRequested: root.changeInputRequested()
            }

            InputPip {
                id: overlayInput

                visible: !root.sideBySide
                layoutMode: "pip"
                targetHeight: root.compact || Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                pipWidth: Math.min(Metrics.sidebarWidth, Math.max(Metrics.contentWidthNarrow / 3, parent.width / 3))
                showChangeInput: true
                onChangeInputRequested: root.changeInputRequested()
            }

            Rectangle {
                anchors.fill: parent
                visible: root.inputSelectorVisible
                color: Colors.scrimSoft
                z: Theme.zRaised

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: root.changeInputRequested()
                }
            }

            RealtimeInputPanel {
                id: inputPanel

                anchors.centerIn: parent
                width: Math.min(Metrics.contentWidthNarrow, Math.max(0, parent.width - 2 * root.overlayMargin))
                height: Math.min(implicitHeight, Math.max(0, parent.height - 2 * root.overlayMargin))
                visible: root.inputSelectorVisible
                padding: root.compact ? Metrics.spacingMd : Metrics.spacingLg
                modelFamily: root.modelFamily
                examples: root.examples
                canClose: Media.sourceActive
                z: Theme.zSticky
                onCloseRequested: root.changeInputRequested()
                onSourceSelected: function(kind, sourceUrl) {
                    root.sourceSelected(kind, sourceUrl)
                }
            }
        }

        StageControls {
            id: controls

            Layout.fillWidth: true
            videoSurface: outputSurface
            layoutMode: root.layoutMode
            showLayoutControls: true
            showConnection: true
            onLayoutRequested: function(mode) {
                root.layoutMode = mode
                root.layoutChangeRequested(mode)
            }
            onStopRequested: root.stopRequested()
        }
    }

    onLayoutModeChanged: controls.layoutMode = root.layoutMode
}
