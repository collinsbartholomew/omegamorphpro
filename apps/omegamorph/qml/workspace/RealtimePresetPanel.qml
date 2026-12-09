pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

ColumnLayout {
    id: root

    objectName: "realtimePresetPanel"

    readonly property bool compact: width < Metrics.mobileBreakpoint

    property string modelFamily: "lucy"
    property var promptComposer: null
    property bool supportsReference: true
    property var presetModel: Presets

    readonly property bool canSave: root.promptComposer !== null && root.promptComposer !== undefined
            && (String(root.promptComposer.draft).trim().length > 0 || String(root.promptComposer.referencePreviewUrl).length > 0)
    readonly property bool presetsBusy: root.presetModel !== null && root.presetModel !== undefined
            && root.presetModel.loaded !== undefined && !root.presetModel.loaded
    readonly property bool familyEmpty: !root.presetsBusy && root.presetModel !== null && root.presetModel !== undefined
            && root.presetModel.count === 0 && root.presetModel.totalCount > 0
            && String(root.presetModel.searchText !== undefined ? root.presetModel.searchText : "").trim().length === 0

    signal presetApplied(var preset)

    function synchronizeFamily() {
        if (root.presetModel === null || root.presetModel === undefined)
            return
        if (typeof root.presetModel.setModelFilter === "function")
            root.presetModel.setModelFilter(root.modelFamily)
        else if (root.presetModel.modelFilter !== undefined)
            root.presetModel.modelFilter = root.modelFamily
    }

    function applyPreset(preset) {
        if (preset === null || preset === undefined || root.promptComposer === null || root.promptComposer === undefined)
            return false
        const imageValue = preset.imageUrl !== undefined && preset.imageUrl !== null ? preset.imageUrl : preset.referenceImage !== undefined && preset.referenceImage !== null ? preset.referenceImage : preset.image
        const image = String(imageValue === undefined || imageValue === null ? "" : imageValue)
        if (image.length > 0 && !root.supportsReference) {
            App.notify(qsTr("The selected model version does not support this preset's reference image"), "warning")
            return false
        }
        const promptValue = preset.prompt !== undefined && preset.prompt !== null ? preset.prompt : preset.shortPrompt !== undefined && preset.shortPrompt !== null ? preset.shortPrompt : preset.description
        root.promptComposer.setPrompt(String(promptValue === undefined || promptValue === null ? "" : promptValue))
        Session.setEnhancePrompt(preset.enhance !== undefined ? Boolean(preset.enhance) : true)
        if (image.length > 0)
            root.promptComposer.chooseReference(image)
        else if (String(Session.referenceImage).length > 0)
            root.promptComposer.clearReference()
        if (typeof Session.setCharacterId === "function")
            Session.setCharacterId(preset.serverId !== undefined && preset.serverId !== null ? String(preset.serverId) : "")
        root.presetApplied(preset)
        return true
    }

    function requestSavePreset() {
        if (!root.canSave) {
            App.notify(qsTr("Enter a prompt or select a reference image first"), "warning")
            return
        }
        const reference = String(root.promptComposer.referencePreviewUrl)
        const data = {
            mode: "save-as",
            presetId: "",
            name: "",
            prompt: String(root.promptComposer.draft !== undefined ? root.promptComposer.draft : "").trim(),
            model: root.modelFamily !== undefined ? String(root.modelFamily) : "lucy",
            storageScope: "local",
            canSyncCharacter: false
        }
        if (reference.length > 0)
            data.imageUrl = reference
        App.openDialog("save-preset", data)
    }

    function openPresetStudio() {
        if (typeof App.openStudio === "function")
            App.openStudio()
        else if (typeof App.navigateTo === "function")
            App.navigateTo("/studio")
    }

    spacing: Metrics.spacingLg

    onModelFamilyChanged: synchronizeFamily()
    onPresetModelChanged: synchronizeFamily()
    Component.onCompleted: synchronizeFamily()

    SectionHeader {
        Layout.fillWidth: true
        Layout.preferredHeight: implicitHeight
        title: qsTr("Presets")
        description: qsTr("Apply a built-in or saved preset to the prompt composer. Reference images are used only by versions that support them.")
    }

    GridLayout {
        Layout.fillWidth: root.compact
        Layout.alignment: root.compact ? Qt.AlignLeft : Qt.AlignRight
        columns: root.compact ? 1 : 2
        columnSpacing: Metrics.spacingSm
        rowSpacing: Metrics.spacingSm

        SecondaryButton {
            Layout.fillWidth: root.compact
            Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("Save as preset")
            enabled: root.canSave
            accessibleDescription: root.canSave ? qsTr("Save the current prompt and local reference as a personal preset") : qsTr("Enter a prompt or select a reference image first")
            onClicked: root.requestSavePreset()
        }

        SecondaryButton {
            Layout.fillWidth: root.compact
            Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("Manage")
            accessibleName: qsTr("Manage presets")
            accessibleDescription: qsTr("Open the preset studio")
            onClicked: root.openPresetStudio()
        }
    }

    PresetGrid {
        id: presetGrid

        Layout.fillWidth: true
        Layout.preferredHeight: implicitHeight
        visible: !root.familyEmpty
        model: root.presetModel
        compact: true
        readOnly: true
        showActions: false
        showCreateAction: false
        showModelFilter: false
        showSearch: true
        showTabs: true
        maximumColumns: width < Metrics.mobileBreakpoint ? 2 : 4
        busy: root.presetsBusy
        onPresetActivated: function(presetValue) {
            root.applyPreset(presetValue)
        }
        onTestRequested: function(presetId) {
            const preset = root.presetModel.presetById(presetId)
            root.applyPreset(preset)
        }
    }

    EmptyState {
        Layout.fillWidth: true
        visible: root.familyEmpty
        framed: false
        title: qsTr("No presets for this model family yet")
        body: qsTr("Save a preset from the prompt composer or manage presets in the studio to see it here.")
        Accessible.role: Accessible.StaticText
    }
}


