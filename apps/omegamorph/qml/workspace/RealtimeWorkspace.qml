pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    objectName: "realtimeWorkspace"

    property string modelFamily: "lucy"
    property var registry: ({})
    property string currentVersion: ""
    property var version: null
    property var selectedVersion: null
    property bool inputSelectorOpen: false
    property bool presetsVisible: true
    property alias stageItem: stage
    property alias controlItem: controlPanel
    property alias presetItem: presetPanel
    property alias promptComposer: controlPanel.promptComposer

    readonly property var effectiveVersion: root.selectedVersion !== null && root.selectedVersion !== undefined ? root.selectedVersion : root.version
    readonly property string modelId: root.currentVersion.length > 0 ? root.currentVersion : root.versionId(root.effectiveVersion)
    readonly property bool splitControls: App.windowWidth >= Metrics.desktopBreakpoint
    readonly property bool inputPanelVisible: root.inputSelectorOpen || (!Media.sourceActive && !Session.active)

    signal sessionStarted(string sessionId)
    signal presetApplied(var preset)

    function versionId(value) {
        if (value === null || value === undefined)
            return ""
        if (typeof value !== "object")
            return String(value)
        const names = ["id", "modelId", "model", "key", "value", "version"]
        for (let index = 0; index < names.length; ++index) {
            if (value[names[index]] !== undefined && value[names[index]] !== null && String(value[names[index]]).length > 0)
                return String(value[names[index]])
        }
        return ""
    }

    function registryValue(name, fallback) {
        if (root.registry === null || root.registry === undefined)
            return fallback
        const value = root.registry[name]
        return value === undefined || value === null ? fallback : value
    }

    function toggleInputSelector() {
        if (!Media.sourceActive && !Session.active) {
            root.inputSelectorOpen = true
            return
        }
        root.inputSelectorOpen = !root.inputSelectorOpen
    }

    function closeInputSelector() {
        root.inputSelectorOpen = false
    }

    function startSession() {
        if (!controlPanel.canStart) {
            if (controlPanel.startDisabledReason.length > 0)
                App.notify(controlPanel.startDisabledReason, "warning")
            return false
        }
        Session.setModel(root.modelId)
        const characterId = Session.characterId !== undefined ? String(Session.characterId) : ""
        const tier = Session.fastHd ? "hd" : "standard"
        return Session.startSession(root.modelId, characterId, tier)
    }

    function stopSession(reason) {
        Session.stopSession(reason === undefined ? "user" : reason)
    }

    function applyPreset(preset) {
        return presetPanel.applyPreset(preset)
    }

    function synchronizeModel() {
        if (Session.active || root.modelId.length === 0)
            return
        Session.setModel(root.modelId)
        if (typeof Session.setCharacterId === "function")
            Session.setCharacterId("")
    }

    onModelIdChanged: synchronizeModel()
    Component.onCompleted: synchronizeModel()
    Component.onDestruction: {
        if (Session.active)
            Session.stopSession("workspace-closed")
        if (Media.recording)
            Media.stopRecording("workspace-closed")
        if (Media.sourceActive)
            Media.clearSource()
    }

    implicitWidth: Metrics.contentWidthWide
    implicitHeight: Metrics.windowHeight
    clip: true

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Realtime model workspace")

    ScrollView {
        id: scroll

        anchors.fill: parent
        contentWidth: availableWidth
        padding: App.windowWidth < Metrics.mobileBreakpoint ? Metrics.pagePaddingMobile
                : App.windowWidth >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide : Metrics.pagePadding
        clip: true

        GridLayout {
            width: scroll.availableWidth
            columns: root.splitControls ? 2 : 1
            columnSpacing: Metrics.spacingXl
            rowSpacing: Metrics.spacingXl

            RealtimeStage {
                id: stage

                Layout.fillWidth: true
                Layout.preferredHeight: implicitHeight
                Layout.minimumWidth: 0
                modelFamily: root.modelFamily
                examples: root.registryValue("realtimeExamples", [])
                inputSelectorVisible: root.inputPanelVisible
                onChangeInputRequested: root.toggleInputSelector()
                onSourceSelected: function(kind, sourceUrl) {
                    root.closeInputSelector()
                }
                onStopRequested: root.stopSession("user")
            }

            RealtimeControlPanel {
                id: controlPanel

                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.preferredWidth: root.splitControls ? Metrics.contentWidthNarrow : -1
                Layout.alignment: Qt.AlignTop
                modelFamily: root.modelFamily
                modelId: root.modelId
                version: root.effectiveVersion
                stageControls: stage.stageControls
                onStartRequested: root.startSession()
                onChangeInputRequested: root.toggleInputSelector()
                onStopRequested: root.stopSession("user")
            }

            RealtimePresetPanel {
                id: presetPanel

                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.columnSpan: root.splitControls ? 2 : 1
                Layout.preferredHeight: implicitHeight
                visible: root.presetsVisible
                modelFamily: root.modelFamily
                promptComposer: controlPanel.promptComposer
                supportsReference: controlPanel.supportsReference
                onPresetApplied: function(preset) {
                    root.presetApplied(preset)
                }
            }

            Item {
                Layout.columnSpan: root.splitControls ? 2 : 1
                Layout.preferredHeight: Metrics.spacingLg
            }
        }
    }

    Connections {
        target: Session

        function onSessionStarted(sessionId) {
            root.sessionStarted(sessionId)
        }
    }
}
