pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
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

    signal presetApplied(var preset)
    signal presetSaved(string presetId)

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
        else if (Session.referenceImage.length > 0)
            root.promptComposer.clearReference()
        if (typeof Session.setCharacterId === "function")
            Session.setCharacterId(preset.serverId !== undefined && preset.serverId !== null ? String(preset.serverId) : "")
        root.presetApplied(preset)
        return true
    }

    function saveCurrentPreset() {
        return root.savePresetWithName(presetNameField.text)
    }

    function savePresetWithName(presetName) {
        const name = String(presetName).trim()
        if (name.length === 0 || !root.canSave)
            return false
        const fields = {
            name: name,
            prompt: String(root.promptComposer.draft).trim(),
            modelFamily: root.modelFamily,
            enhance: Session.enhancePrompt,
            select: true
        }
        const preview = String(root.promptComposer.referencePreviewUrl)
        if (preview.length > 0)
            fields.imageUrl = preview
        const id = String(root.presetModel.createPreset(fields))
        if (id.length === 0) {
            App.notify(root.presetModel.lastError !== undefined && String(root.presetModel.lastError).length > 0 ? String(root.presetModel.lastError) : qsTr("The preset could not be saved"), "error")
            return false
        }
        saveDialog.close()
        root.presetSaved(id)
        App.notify(qsTr("Preset saved locally"), "success")
        return true
    }

    function openPresetStudio() {
        if (typeof App.openStudio === "function")
            App.openStudio()
        else if (typeof App.navigateTo === "function")
            App.navigateTo("/studio")
    }

    spacing: Metrics.spacingLg

    onModelFamilyChanged: synchronizeFamily()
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
            onClicked: saveDialog.open()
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
        model: root.presetModel
        compact: true
        readOnly: true
        showActions: false
        showCreateAction: false
        showModelFilter: false
        showSearch: true
        showTabs: true
        maximumColumns: width < Metrics.mobileBreakpoint ? 2 : 4
        busy: root.presetModel.loaded !== undefined && !root.presetModel.loaded
        onPresetActivated: function(presetValue) {
            root.applyPreset(presetValue)
        }
        onTestRequested: function(presetId) {
            const preset = root.presetModel.presetById(presetId)
            root.applyPreset(preset)
        }
    }

    Item {
        Layout.preferredWidth: 0
        Layout.preferredHeight: 0

        Dialog {
            id: saveDialog

            parent: root
            title: qsTr("Save as preset")
            modal: true
            focus: true
            closePolicy: Popup.CloseOnEscape
            standardButtons: Dialog.NoButton
            width: Math.min(Metrics.dialogWidthSmall, Math.max(0, root.width - 2 * Metrics.spacingLg))
            x: Math.max(0, (root.width - width) / 2)
            y: Math.max(0, (root.height - implicitHeight) / 2)
            padding: root.compact ? Metrics.spacingMd : Metrics.spacingXl

            property Item focusReturnItem: null
            property Item previousFocusItem: null

            Overlay.modal: Rectangle {
                color: Colors.scrimSoft
            }

            onAboutToShow: {
                saveDialog.previousFocusItem = saveDialog.focusReturnItem
                if (!saveDialog.previousFocusItem && saveDialogContent.Window.window)
                    saveDialog.previousFocusItem = saveDialogContent.Window.window.activeFocusItem
            }

            onOpened: Qt.callLater(function() {
                if (saveDialog.opened && presetNameField.enabled && presetNameField.visible)
                    presetNameField.forceActiveFocus()
            })

            onClosed: {
                const item = saveDialog.focusReturnItem ? saveDialog.focusReturnItem : saveDialog.previousFocusItem
                saveDialog.previousFocusItem = null
                if (item) {
                    Qt.callLater(function() {
                        if (item && item.visible && item.enabled)
                            item.forceActiveFocus()
                    })
                }
            }

            background: Rectangle {
                color: Colors.popover
                radius: Metrics.radiusBase
                border.color: Colors.borderStrong
                border.width: Metrics.borderWidth
            }

            contentItem: ColumnLayout {
                id: saveDialogContent

                function announceError(message) {
                    if (message.length > 0)
                        Accessible.announce(message, Accessible.Assertive)
                }

                spacing: Metrics.spacingLg

                Accessible.role: Accessible.Dialog
                Accessible.name: saveDialog.title
                Accessible.description: qsTr("Name this personal preset. It is stored in the native preset library; no server publishing is implied.")
                Accessible.focusable: true

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Name this personal preset. It is stored in the native preset library; no server publishing is implied.")
                    color: Colors.mutedForeground
                    font: Theme.fontBody
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                TextField {
                    id: presetNameField

                    Layout.fillWidth: true
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    placeholderText: qsTr("Preset name")
                    accessibleName: qsTr("Preset name")
                    accessibleDescription: qsTr("Enter a name for the new personal preset")
                    maximumLength: 200
                    onAccepted: root.saveCurrentPreset()
                }

                GridLayout {
                    Layout.fillWidth: true
                    columns: root.compact ? 1 : 3
                    columnSpacing: Metrics.spacingSm
                    rowSpacing: Metrics.spacingSm

                    Item {
                        Layout.fillWidth: true
                        visible: !root.compact
                    }

                    SecondaryButton {
                        Layout.fillWidth: root.compact
                        Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                        text: qsTr("Cancel")
                        onClicked: saveDialog.close()
                    }

                    PrimaryButton {
                        Layout.fillWidth: root.compact
                        Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                        text: qsTr("Save preset")
                        enabled: root.canSave && presetNameField.text.trim().length > 0
                        onClicked: root.saveCurrentPreset()
                    }
                }
            }
        }
    }
}
