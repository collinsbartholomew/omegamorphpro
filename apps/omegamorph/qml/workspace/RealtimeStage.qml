pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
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
    readonly property bool stageError: Session.stateName === "error"
            || Session.stateName === "insufficient_credits"
            || Session.stateName === "maintenance"
    readonly property bool insufficientCredits: Session.stateName === "insufficient_credits"
    readonly property string stageErrorText: Session.lastError.length > 0 ? Session.lastError : Session.statusText
    property bool errorDismissed: false

    signal changeInputRequested()
    signal sourceSelected(string kind, url sourceUrl)
    signal layoutChangeRequested(string mode)
    signal stopRequested()

    onStageErrorChanged: root.errorDismissed = false

    function dismissStageError() {
        root.errorDismissed = true
    }

    function topUpCredits() {
        if (typeof App.openBilling === "function")
            App.openBilling()
    }

    implicitWidth: Metrics.contentWidth
    readonly property real stageAspectWidth: root.sideBySide ? width / 2 : width
    implicitHeight: Math.max(Metrics.contentWidthNarrow * 9 / 16 + controls.implicitHeight, root.stageAspectWidth * 9 / 16 + controls.implicitHeight)
    clip: true

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Realtime video stage")

    ColumnLayout {
        anchors.fill: parent
        spacing: Metrics.spacingNone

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

            Button {
                id: mirrorToggle

                objectName: "stageMirrorToggle"
                visible: Media.sourceType === "camera" && Media.sourceActive
                x: (root.sideBySide ? sideInput.x + sideInput.width : overlayInput.x + overlayInput.width) - width - Metrics.spacingSm
                y: (root.sideBySide ? sideInput.y : overlayInput.y) + Metrics.spacingSm
                z: Theme.zRaised
                checkable: true
                checked: Media.mirrored !== undefined ? Media.mirrored : true
                text: qsTr("Mirror")
                font: Theme.fontButton
                Accessible.role: Accessible.Button
                Accessible.checkable: true
                Accessible.checked: Media.mirrored !== undefined ? Media.mirrored : true
                Accessible.name: qsTr("Toggle preview mirror")
                Accessible.description: mirrorToggle.checked
                        ? qsTr("Preview mirror: on. The streamed output is never mirrored.")
                        : qsTr("Preview mirror: off. The streamed output is never mirrored.")
                Keys.onReturnPressed: function(event) {
                    if (!event.isAutoRepeat && mirrorToggle.enabled)
                        mirrorToggle.clicked();
                    event.accepted = mirrorToggle.enabled;
                }
                Keys.onEnterPressed: function(event) {
                    if (!event.isAutoRepeat && mirrorToggle.enabled)
                        mirrorToggle.clicked();
                    event.accepted = mirrorToggle.enabled;
                }
                onClicked: Media.mirrored = mirrorToggle.checked
            }

            Rectangle {
                objectName: "stageErrorOverlay"
                anchors.fill: parent
                visible: root.stageError && !root.errorDismissed
                color: Colors.scrimSoft
                z: Theme.zRaised

                Rectangle {
                    anchors.centerIn: parent
                    width: Math.min(Metrics.contentWidthNarrow, Math.max(0, parent.width - 2 * root.overlayMargin))
                    height: Math.min(errorColumn.implicitHeight + 2 * Metrics.spacingLg, Math.max(0, parent.height - 2 * root.overlayMargin))
                    color: Colors.popover
                    border.color: root.insufficientCredits ? Colors.warning : Colors.destructive
                    border.width: Metrics.borderWidth
                    radius: Metrics.radiusBase
                    clip: true

                    ColumnLayout {
                        id: errorColumn

                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.margins: Metrics.spacingLg
                        spacing: Metrics.spacingMd

                        Text {
                            Layout.fillWidth: true
                            text: root.insufficientCredits ? qsTr("Not enough credits") : root.stageErrorText
                            color: root.insufficientCredits ? Colors.warning : Colors.destructive
                            font: Theme.fontTitle
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                            Accessible.role: Accessible.AlertMessage
                            Accessible.name: text
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: text.length > 0 && root.insufficientCredits
                            text: root.stageErrorText
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: Metrics.spacingSm

                            PrimaryButton {
                                visible: root.insufficientCredits
                                text: qsTr("Add credits")
                                compact: true
                                accessibleName: qsTr("Add credits")
                                accessibleDescription: qsTr("Open billing to resolve the insufficient credit state")
                                onClicked: root.topUpCredits()
                            }

                            SecondaryButton {
                                text: qsTr("Dismiss")
                                compact: true
                                accessibleName: qsTr("Dismiss stage message")
                                onClicked: root.dismissStageError()
                            }
                        }
                    }
                }
            }

            Rectangle {
                anchors.fill: parent
                visible: root.inputSelectorVisible
                color: Colors.scrimSoft
                z: Theme.zRaised

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    Accessible.ignored: true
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
