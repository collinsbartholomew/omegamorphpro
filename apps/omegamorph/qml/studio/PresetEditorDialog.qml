pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import OmegaMorph

Dialog {
    id: root

    property string dialogId: "preset-editor"
    property var presetModel: Presets
    property string presetId: ""
    property string mode: "create"
    property bool validationAttempted: false
    property string formError: ""
    property Item focusReturnItem: null
    property Item previousFocusItem: null

    property string nameValue: ""
    property string promptValue: ""
    property string modelValue: "lucy"
    property string folderIdValue: ""
    property string folderNameValue: ""
    property string visibilityValue: "private"
    property string noteValue: ""
    property bool enhanceValue: true
    property url imageValue: ""
    property string imageName: ""
    property string imageError: ""
    property bool imagePending: false
    property string newFolderName: ""
    property string folderError: ""
    property var preset: ({})

    readonly property int maxNameLength: 200
    readonly property int maxPromptLength: 5000
    readonly property int maxNoteLength: 1000
    readonly property int maxFolderNameLength: 100
    readonly property int maxImageDimension: 1024
    readonly property bool editing: root.mode === "edit" || root.mode === "save-as"
    readonly property bool isBuiltIn: root.editing && root.preset !== null && Boolean(root.preset.isBuiltIn)
    readonly property bool readOnly: root.isBuiltIn
    readonly property string serverId: root.editing && root.preset !== null && root.preset.serverId !== undefined && root.preset.serverId !== null ? String(root.preset.serverId) : ""
    readonly property string syncState: root.editing && root.preset !== null && root.preset.syncState !== undefined ? String(root.preset.syncState) : "local"
    readonly property bool localChanges: root.editing && root.preset !== null && Boolean(root.preset.localChanges)
    readonly property bool serverSyncPossible: !root.isBuiltIn && App.authenticated === true
    readonly property bool serverSyncNeeded: root.serverId.length === 0 || root.localChanges
    readonly property real dialogAvailableWidth: Overlay.overlay ? Overlay.overlay.width : (parent ? parent.width : Metrics.windowWidth)
    readonly property real dialogAvailableHeight: Overlay.overlay ? Overlay.overlay.height : (parent ? parent.height : Metrics.windowHeight)
    readonly property bool compact: root.dialogAvailableWidth < Metrics.breakpointSm
    readonly property real maximumDialogHeight: root.dialogAvailableHeight * 0.9
    readonly property real naturalHeight: flick.implicitHeight + root.topPadding + root.bottomPadding
    readonly property var folderList: root.presetModel !== null && root.presetModel !== undefined && root.presetModel.folders !== undefined ? root.presetModel.folders : []
    readonly property var modelFamilies: root.presetModel !== null && root.presetModel !== undefined && root.presetModel.availableModels !== undefined && root.presetModel.availableModels.length > 0 ? root.presetModel.availableModels : ["lucy", "lucy-restyle", "lucy-vton"]
    readonly property var modelChoices: {
        const result = []
        for (let index = 0; index < root.modelFamilies.length; ++index)
            result.push({ value: String(root.modelFamilies[index]), label: root.modelLabel(String(root.modelFamilies[index])) })
        return result
    }
    readonly property var visibilityChoices: [
        { value: "private", label: qsTr("Private"), enabled: true },
        { value: "shared", label: qsTr("Shared"), enabled: false }
    ]
    readonly property string titleText: root.mode === "edit" ? qsTr("Edit preset")
                                       : root.mode === "save-as" ? qsTr("Save preset as new")
                                       : qsTr("Create preset")
    readonly property string saveText: root.mode === "edit" ? qsTr("Save changes")
                                      : root.mode === "save-as" ? qsTr("Save as new preset")
                                      : qsTr("Create preset")

    signal saved(string presetId)
    signal cancelled()
    signal deleteRequested(string presetId)
    signal versionHistoryRequested(string presetId)
    signal compareRequested(string presetId)

    function modelLabel(family) {
        if (family === "lucy")
            return qsTr("Lucy")
        if (family === "lucy-restyle")
            return qsTr("Lucy Restyle")
        if (family === "lucy-vton")
            return qsTr("Lucy Try-On")
        return family
    }

    function folderNameForId(folderId) {
        if (folderId.length === 0)
            return ""
        for (let index = 0; index < root.folderList.length; ++index) {
            const folder = root.folderList[index]
            if (folder !== null && folder !== undefined && String(folder.id) === folderId)
                return String(folder.name)
        }
        return ""
    }

    function folderIdForName(name) {
        if (name.length === 0)
            return ""
        for (let index = 0; index < root.folderList.length; ++index) {
            const folder = root.folderList[index]
            if (folder !== null && folder !== undefined && String(folder.name) === name)
                return String(folder.id)
        }
        return ""
    }

    function folderNames() {
        const names = []
        for (let index = 0; index < root.folderList.length; ++index) {
            const folder = root.folderList[index]
            if (folder !== null && folder !== undefined)
                names.push(String(folder.name))
        }
        return names
    }

    function nameError() {
        const value = root.nameValue.trim()
        if (value.length === 0)
            return qsTr("Name is required")
        if (value.length > root.maxNameLength)
            return qsTr("Name must be %1 characters or fewer").arg(root.maxNameLength)
        return ""
    }

    function promptError() {
        const value = root.promptValue.trim()
        if (value.length === 0 && root.imageValue.toString().length === 0)
            return qsTr("Enter a prompt or choose an image")
        if (value.length > root.maxPromptLength)
            return qsTr("Prompt must be %1 characters or fewer").arg(root.maxPromptLength)
        return ""
    }

    function modelError() {
        for (let index = 0; index < root.modelFamilies.length; ++index) {
            if (String(root.modelFamilies[index]) === root.modelValue)
                return ""
        }
        return qsTr("Choose a model")
    }

    function folderFieldError() {
        if (root.folderNameValue.length > 0 && root.folderIdForName(root.folderNameValue).length === 0)
            return qsTr("Choose an existing folder")
        return ""
    }

    function visibilityError() {
        return root.visibilityValue === "private" || root.visibilityValue === "shared" ? "" : qsTr("Choose a visibility")
    }

    function noteError() {
        return root.noteValue.length > root.maxNoteLength ? qsTr("Note must be %1 characters or fewer").arg(root.maxNoteLength) : ""
    }

    function validForm() {
        return root.nameError().length === 0 && root.promptError().length === 0
                && root.modelError().length === 0 && root.folderFieldError().length === 0
                && root.visibilityError().length === 0 && root.noteError().length === 0
                && root.imageError.length === 0
    }

    function firstValidationError() {
        const invalidName = root.nameError()
        if (invalidName.length > 0)
            return invalidName
        const invalidPrompt = root.promptError()
        if (invalidPrompt.length > 0)
            return invalidPrompt
        const invalidModel = root.modelError()
        if (invalidModel.length > 0)
            return invalidModel
        const invalidFolder = root.folderFieldError()
        if (invalidFolder.length > 0)
            return invalidFolder
        const invalidVisibility = root.visibilityError()
        if (invalidVisibility.length > 0)
            return invalidVisibility
        const invalidNote = root.noteError()
        if (invalidNote.length > 0)
            return invalidNote
        return root.imageError
    }

    function focusFirstInvalid() {
        if (root.nameError().length > 0)
            nameField.focusInput()
        else if (root.promptError().length > 0)
            promptField.focusInput()
        else if (root.modelError().length > 0)
            modelControl.forceActiveFocus()
        else if (root.folderFieldError().length > 0)
            folderField.focusInput()
        else if (root.visibilityError().length > 0)
            visibilityControl.forceActiveFocus()
        else if (root.noteError().length > 0)
            noteField.focusInput()
        else if (root.imageError.length > 0)
            pickImageButton.forceActiveFocus()
        else
            nameField.focusInput()
    }

    function modelErrorText() {
        if (root.presetModel !== null && root.presetModel !== undefined && root.presetModel.lastError !== undefined && String(root.presetModel.lastError).length > 0)
            return String(root.presetModel.lastError)
        return qsTr("The preset could not be saved")
    }

    function fieldsMap() {
        return {
            "name": root.nameValue.trim(),
            "prompt": root.promptValue.trim(),
            "modelFamily": root.modelValue,
            "folderId": root.folderIdValue,
            "visibility": root.visibilityValue,
            "note": root.noteValue,
            "enhance": root.enhanceValue,
            "imageUrl": root.imageValue.toString()
        }
    }

    function resetForm() {
        root.nameValue = ""
        root.promptValue = ""
        root.modelValue = root.modelFamilies.length > 0 ? String(root.modelFamilies[0]) : "lucy"
        root.folderIdValue = ""
        root.folderNameValue = ""
        root.visibilityValue = "private"
        root.noteValue = ""
        root.enhanceValue = true
        root.imageValue = ""
        root.imageName = ""
        root.imageError = ""
        root.imagePending = false
        root.newFolderName = ""
        root.folderError = ""
        root.validationAttempted = false
        root.formError = ""
        root.preset = {}
    }

    function loadContext(data) {
        const context = data !== null && data !== undefined ? data : {}
        root.presetId = context.presetId !== undefined && context.presetId !== null ? String(context.presetId) : ""
        const requestedMode = context.mode !== undefined && context.mode !== null ? String(context.mode) : ""
        root.mode = requestedMode.length > 0 ? requestedMode : (root.presetId.length > 0 ? "edit" : "create")
        root.resetForm()
        if (root.mode === "create") {
            const draft = context.preset !== undefined && context.preset !== null ? context.preset : null
            if (draft !== null) {
                if (draft.name !== undefined && draft.name !== null)
                    root.nameValue = String(draft.name)
                if (draft.prompt !== undefined && draft.prompt !== null)
                    root.promptValue = String(draft.prompt)
                if (draft.modelFamily !== undefined && draft.modelFamily !== null && String(draft.modelFamily).length > 0)
                    root.modelValue = String(draft.modelFamily)
                if (draft.folderId !== undefined && draft.folderId !== null && String(draft.folderId).length > 0) {
                    const draftFolderName = root.folderNameForId(String(draft.folderId))
                    if (draftFolderName.length > 0) {
                        root.folderIdValue = String(draft.folderId)
                        root.folderNameValue = draftFolderName
                    }
                }
                if (draft.note !== undefined && draft.note !== null)
                    root.noteValue = String(draft.note)
                if (draft.enhance !== undefined && draft.enhance !== null)
                    root.enhanceValue = Boolean(draft.enhance)
                if (draft.visibility !== undefined && draft.visibility !== null && String(draft.visibility).length > 0)
                    root.visibilityValue = String(draft.visibility) === "shared" ? "shared" : "private"
            }
        }
        if (root.presetId.length > 0 && root.presetModel !== null && root.presetModel !== undefined) {
            const entry = root.presetModel.presetById(root.presetId)
            if (entry !== null && entry !== undefined && entry.id !== undefined) {
                root.preset = entry
                root.nameValue = String(entry.name !== undefined ? entry.name : "")
                root.promptValue = String(entry.prompt !== undefined ? entry.prompt : "")
                root.modelValue = String(entry.modelFamily !== undefined && String(entry.modelFamily).length > 0 ? entry.modelFamily : "lucy")
                root.folderIdValue = String(entry.folderId !== undefined ? entry.folderId : "")
                root.folderNameValue = root.folderNameForId(root.folderIdValue)
                const storedVisibility = String(entry.visibility !== undefined && entry.visibility !== null && String(entry.visibility).length > 0 ? entry.visibility : "private")
                root.visibilityValue = storedVisibility === "shared" ? "shared" : "private"
                root.noteValue = String(entry.note !== undefined ? entry.note : "")
                root.enhanceValue = entry.enhance !== undefined ? Boolean(entry.enhance) : true
                root.imageValue = entry.imageUrl !== undefined && entry.imageUrl !== null ? String(entry.imageUrl) : ""
                root.imageName = root.imageValue.toString().length > 0 ? root.imageFileName(root.imageValue.toString()) : ""
            }
        }
    }

    function imageFileName(path) {
        const pieces = path.split("/")
        const last = pieces[pieces.length - 1]
        try {
            return decodeURIComponent(last)
        } catch (error) {
            return last
        }
    }

    function chooseImage(sourceUrl) {
        const path = sourceUrl.toString()
        const lower = path.split("?")[0].toLowerCase()
        const remote = lower.startsWith("https://")
        const localOk = lower.endsWith(".png") || lower.endsWith(".jpg") || lower.endsWith(".jpeg") || lower.endsWith(".webp")
        if (!remote && !localOk) {
            root.imageError = qsTr("Choose a PNG, JPEG, or WebP image")
            return
        }
        root.imageError = ""
        root.imagePending = true
        imageProbe.source = ""
        imageProbe.source = sourceUrl
    }

    function clearImage() {
        root.imageValue = ""
        root.imageName = ""
        root.imageError = ""
        root.imagePending = false
        imageProbe.source = ""
    }

    function createNewFolder() {
        const name = root.newFolderName.trim()
        root.folderError = ""
        if (name.length === 0) {
            root.folderError = qsTr("Folder name is required")
            newFolderField.forceActiveFocus()
            return
        }
        if (name.length > root.maxFolderNameLength) {
            root.folderError = qsTr("Folder name must be %1 characters or fewer").arg(root.maxFolderNameLength)
            newFolderField.forceActiveFocus()
            newFolderField.selectAll()
            return
        }
        const id = root.presetModel.createFolder(name)
        if (id === undefined || id === null || String(id).length === 0) {
            root.folderError = root.modelErrorText().length > 0 && root.modelErrorText() !== qsTr("The preset could not be saved") ? root.modelErrorText() : qsTr("A folder with this name already exists")
            newFolderField.forceActiveFocus()
            newFolderField.selectAll()
            return
        }
        root.newFolderName = ""
        root.folderIdValue = String(id)
        root.folderNameValue = name
        Qt.callLater(folderField.focusInput)
    }

    function save() {
        if (root.readOnly || root.busySaving)
            return
        root.validationAttempted = true
        root.formError = ""
        if (!root.validForm()) {
            const validationError = root.firstValidationError()
            root.focusFirstInvalid()
            if (validationError.length > 0)
                flick.announceError(validationError)
            return
        }
        root.busySaving = true
        let id = ""
        if (root.mode === "edit") {
            const ok = root.presetModel.updatePreset(root.presetId, root.fieldsMap())
            if (!ok) {
                root.busySaving = false
                root.formError = root.modelErrorText()
                return
            }
            id = root.presetId
        } else {
            const fields = root.fieldsMap()
            fields["select"] = true
            const created = root.presetModel.createPreset(fields)
            if (created === undefined || created === null || String(created).length === 0) {
                root.busySaving = false
                root.formError = root.modelErrorText()
                return
            }
            id = String(created)
        }
        root.busySaving = false
        root.preset = root.presetModel.presetById(id)
        App.notify(qsTr("Preset saved"), "success")
        root.saved(id)
        root.close()
    }

    function syncWithServer() {
        if (!root.serverSyncPossible || root.readOnly)
            return
        const requested = root.presetModel.requestServerSync(root.presetId)
        root.preset = root.presetModel.presetById(root.presetId)
        App.notify(requested ? qsTr("Server sync requested for this preset") : qsTr("No server changes to sync"), "info")
    }

    function cancel() {
        root.cancelled()
        root.close()
    }

    function syncDialog() {
        if (App.activeDialog === root.dialogId) {
            root.loadContext(App.dialogData)
            if (!root.opened)
                root.open()
        } else if (root.opened) {
            root.close()
        }
    }

    property bool busySaving: false

    modal: true
    focus: true
    closePolicy: root.busySaving ? Popup.NoAutoClose : Popup.CloseOnEscape
    anchors.centerIn: Overlay.overlay ? Overlay.overlay : parent
    width: Math.min(Metrics.dialogWidthLarge, Math.max(280, root.dialogAvailableWidth - Metrics.spacing2xl))
    height: Math.min(root.maximumDialogHeight, root.naturalHeight)
    padding: Metrics.spacingXl
    title: root.titleText
    standardButtons: Dialog.NoButton
    header: null

    Overlay.modal: Rectangle {
        color: Colors.scrimSoft
    }

    background: Rectangle {
        color: Colors.popover
        border.color: Colors.border
        border.width: Metrics.borderWidth
        radius: Metrics.radiusBase
        clip: true
    }

    onAboutToShow: {
        root.previousFocusItem = root.focusReturnItem
        if (!root.previousFocusItem && flick.Window.window)
            root.previousFocusItem = flick.Window.window.activeFocusItem
    }

    onOpened: Qt.callLater(function() {
        if (!root.readOnly)
            nameField.focusInput()
        else if (closeButton)
            closeButton.forceActiveFocus()
    })

    onClosed: {
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId)
        const item = root.focusReturnItem ? root.focusReturnItem : root.previousFocusItem
        root.previousFocusItem = null
        if (item) {
            Qt.callLater(function() {
                if (App.activeDialog.length > 0)
                    return;
                if (item && item.visible && item.enabled)
                    item.forceActiveFocus()
            })
        }
    }

    onRejected: root.cancel()
    onFormErrorChanged: {
        if (root.opened && root.formError.length > 0)
            flick.announceError(root.formError)
    }
    onFolderErrorChanged: {
        if (root.opened && root.folderError.length > 0)
            flick.announceError(root.folderError)
    }
    onImageErrorChanged: {
        if (root.opened && root.imageError.length > 0)
            flick.announceError(root.imageError)
    }

    Component.onCompleted: root.syncDialog()

    Connections {
        target: App

        function onActiveDialogChanged() {
            root.syncDialog()
        }

        function onDialogDataChanged() {
            if (App.activeDialog === root.dialogId)
                root.loadContext(App.dialogData)
        }
    }

    Connections {
        target: root.presetModel

        function onPresetUpdated(id) {
            if (String(id) === root.presetId)
                root.preset = root.presetModel.presetById(root.presetId)
        }

        function onPresetRemoved(id) {
            if (String(id) === root.presetId && root.opened)
                root.close()
        }

        function onFoldersChanged() {
            root.folderNameValue = root.folderNameForId(root.folderIdValue)
        }
    }

    contentItem: Flickable {
        id: flick

        function announceError(message) {
            if (message.length > 0)
                Accessible.announce(message, Accessible.Assertive)
        }

        Accessible.role: Accessible.Dialog
        Accessible.name: root.titleText
        Accessible.description: root.isBuiltIn ? qsTr("Built-in presets are read-only.") : qsTr("Edit the preset name, prompt, model, folder, visibility, note, and image.")
        Accessible.focusable: true
        implicitHeight: Math.min(formColumn.implicitHeight, Math.max(1, root.maximumDialogHeight - root.topPadding - root.bottomPadding))
        contentWidth: width
        contentHeight: formColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("Preset editor vertical scroll bar")
        }

        ColumnLayout {
            id: formColumn

            width: flick.width
            spacing: Metrics.spacingLg

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                Text {
                    Layout.fillWidth: true
                    text: root.titleText
                    color: Colors.foreground
                    font: Theme.fontTitle
                    wrapMode: Text.WordWrap
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                IconButton {
                    id: closeButton

                    iconText: "×"
                    enabled: !root.busySaving
                    accessibleName: qsTr("Close")
                    onClicked: root.cancel()
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.readOnly
                text: qsTr("Built-in presets are read-only. Use \"Save as new preset\" to create your own copy.")
                color: Colors.warning
                font: Theme.fontBody
                wrapMode: Text.WordWrap
            }

            FormField {
                id: nameField

                Layout.fillWidth: true
                label: qsTr("Name")
                placeholder: qsTr("Preset name")
                value: root.nameValue
                errorText: root.validationAttempted ? root.nameError() : ""
                enabled: !root.readOnly
                onEdited: function(value) { root.nameValue = value }
                onAccepted: root.save()
            }

            FormField {
                id: promptField

                Layout.fillWidth: true
                label: qsTr("Prompt")
                placeholder: qsTr("Describe the style or character")
                value: root.promptValue
                multiline: true
                controlHeight: 120
                errorText: root.validationAttempted ? root.promptError() : ""
                enabled: !root.readOnly
                onEdited: function(value) { root.promptValue = value }
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignRight
                text: root.promptValue.length + "/" + root.maxPromptLength
                color: root.promptValue.length >= root.maxPromptLength ? Colors.destructive : Colors.mutedForeground
                font: Theme.fontMonoSmall
                Accessible.ignored: true
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Text {
                    text: qsTr("Model")
                    color: Colors.foreground
                    font: Theme.fontBody
                }

                SegmentedControl {
                    id: modelControl

                    model: root.modelChoices
                    currentValue: root.modelValue
                    variant: "pills"
                    enabled: !root.readOnly
                    accessibleName: qsTr("Model")
                    Accessible.description: root.validationAttempted ? root.modelError() : ""
                    onActivated: function(value) { root.modelValue = String(value) }
                }

                Text {
                    visible: root.validationAttempted && root.modelError().length > 0
                    text: root.modelError()
                    color: Colors.destructive
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                    Accessible.role: Accessible.AlertMessage
                    Accessible.name: text
                }
            }

            FormField {
                id: folderField

                Layout.fillWidth: true
                label: qsTr("Folder")
                placeholder: qsTr("No folder")
                selection: true
                options: root.folderNames()
                value: root.folderNameValue
                errorText: root.validationAttempted ? root.folderFieldError() : ""
                enabled: !root.readOnly
                onEdited: function(value) {
                    root.folderNameValue = value
                    root.folderIdValue = root.folderIdForName(value)
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm
                visible: !root.readOnly

                TextField {
                    id: newFolderField

                    Layout.fillWidth: true
                    text: root.newFolderName
                    placeholderText: qsTr("New folder name")
                    accessibleName: qsTr("New folder name")
                    accessibleDescription: root.folderError.length > 0 ? root.folderError : qsTr("Enter a folder name, then press Enter or activate Create folder")
                    enabled: !root.readOnly
                    onTextEdited: {
                        root.newFolderName = text
                        root.folderError = ""
                    }
                    onAccepted: root.createNewFolder()
                }

                SecondaryButton {
                    text: qsTr("Add folder")
                    compact: true
                    enabled: !root.readOnly && root.newFolderName.trim().length > 0
                    accessibleName: qsTr("Create folder")
                    accessibleDescription: root.folderError
                    onClicked: root.createNewFolder()
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.folderError.length > 0
                text: root.folderError
                color: Colors.destructive
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                Accessible.role: Accessible.AlertMessage
                Accessible.name: text
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("Folders are stored locally on this device; the character API has no folder support.")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Text {
                    text: qsTr("Visibility")
                    color: Colors.foreground
                    font: Theme.fontBody
                }

                SegmentedControl {
                    id: visibilityControl

                    model: root.visibilityChoices
                    currentValue: root.visibilityValue
                    variant: "pills"
                    enabled: !root.readOnly
                    accessibleName: qsTr("Visibility")
                    Accessible.description: root.validationAttempted ? root.visibilityError() : qsTr("Shared presets are stored locally only and cannot be published")
                    onActivated: function(value) { root.visibilityValue = String(value) }
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Shared presets are not supported by the current backend; they are stored locally only and cannot be published.")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                }
            }

            FormField {
                id: noteField

                Layout.fillWidth: true
                label: qsTr("Note (optional, local only)")
                placeholder: qsTr("Private note for this preset")
                value: root.noteValue
                errorText: root.validationAttempted ? root.noteError() : ""
                enabled: !root.readOnly
                onEdited: function(value) { root.noteValue = value }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                Switch {
                    id: enhanceSwitch

                    checked: root.enhanceValue
                    enabled: !root.readOnly
                    accessibleName: qsTr("Enhance prompt")
                    onToggled: function(checked) { root.enhanceValue = checked }
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Let the model expand the prompt when the preset is used")
                    color: Colors.mutedForeground
                    font: Theme.fontBody
                    wrapMode: Text.WordWrap
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Text {
                    text: qsTr("Image")
                    color: Colors.foreground
                    font: Theme.fontBody
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    Rectangle {
                        Layout.preferredWidth: root.compact ? 128 : 168
                        Layout.preferredHeight: root.compact ? 72 : 96
                        radius: Metrics.radiusSm
                        color: Colors.mutedSurface
                        border.width: Metrics.borderWidth
                        border.color: Colors.hairline
                        clip: true

                        Image {
                            anchors.fill: parent
                            visible: root.imageValue.toString().length > 0
                            source: root.imageValue
                            asynchronous: true
                            sourceSize: Qt.size(root.maxImageDimension, root.maxImageDimension)
                            fillMode: Image.PreserveAspectCrop
                            Accessible.ignored: true
                        }

                        Column {
                            anchors.centerIn: parent
                            visible: root.imageValue.toString().length === 0
                            spacing: Metrics.spacingXs

                            Icon {
                                anchors.horizontalCenter: parent.horizontalCenter
                                name: "image"
                                size: Metrics.iconMd
                                color: Colors.mutedForeground
                                Accessible.ignored: true
                            }

                            Text {
                                text: qsTr("No image")
                                color: Colors.mutedForeground
                                font: Theme.fontSmall
                                Accessible.ignored: true
                            }
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacingSm

                        Text {
                            Layout.fillWidth: true
                            visible: root.imageName.length > 0
                            text: root.imageName
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            elide: Text.ElideMiddle
                        }

                        RowLayout {
                            spacing: Metrics.spacingSm

                            SecondaryButton {
                                id: pickImageButton

                                text: root.imageValue.toString().length > 0 ? qsTr("Replace image") : qsTr("Choose image")
                                compact: true
                                enabled: !root.readOnly
                                accessibleName: root.imageValue.toString().length > 0 ? qsTr("Replace preset image") : qsTr("Choose preset image")
                                accessibleDescription: root.imageError.length > 0 ? root.imageError : qsTr("Choose a local PNG, JPEG, or WebP image; the preview is bounded to %1 px").arg(root.maxImageDimension)
                                onClicked: imageDialog.open()
                            }

                            GhostButton {
                                text: qsTr("Remove")
                                compact: true
                                visible: root.imageValue.toString().length > 0
                                enabled: !root.readOnly
                                accessibleName: qsTr("Remove preset image")
                                onClicked: root.clearImage()
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: root.imageError.length > 0
                            text: root.imageError
                            color: Colors.destructive
                            font: Theme.fontSmall
                            wrapMode: Text.WordWrap
                            Accessible.role: Accessible.AlertMessage
                            Accessible.name: text
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Local images stay on this device and are sent to realtime sessions directly; only remote image URLs can be attached to a server character.")
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            wrapMode: Text.WordWrap
                        }
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm
                visible: root.editing

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    StatusPill {
                        status: root.syncState === "synced" || root.syncState === "cached" ? "connected" : root.syncState === "local_changes" ? "warning" : "idle"
                        text: root.syncStateLabel()
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.serverId.length > 0 ? qsTr("Linked to a server character.") : qsTr("Local only; not uploaded as a server character.")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    SecondaryButton {
                        text: qsTr("Sync with server")
                        compact: true
                        enabled: root.serverSyncPossible && root.serverSyncNeeded && !root.readOnly
                        accessibleName: qsTr("Sync preset with server character")
                        accessibleDescription: root.serverSyncPossible ? qsTr("Create or update the matching server character through the characters API") : qsTr("Sign in to sync presets with server characters")
                        onClicked: root.syncWithServer()
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.serverSyncPossible
                              ? qsTr("Server sync uses the character endpoints and covers name, prompt, favorite, and remote image URL only; folders, versions, notes, and visibility stay local.")
                              : qsTr("Sign in to sync this preset as a server character.")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    Switch {
                        checked: false
                        enabled: false
                        accessibleName: qsTr("Publish preset (unavailable: the current backend has no publish endpoint)")
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Publishing to a shared gallery is not supported by the current backend and stays disabled.")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.formError.length > 0
                text: root.formError
                color: Colors.destructive
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                Accessible.role: Accessible.AlertMessage
                Accessible.name: text
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                GhostButton {
                    text: qsTr("Delete")
                    compact: true
                    visible: root.mode === "edit" && !root.isBuiltIn
                    foregroundColor: Colors.destructive
                    hoveredForegroundColor: Colors.destructive
                    accessibleName: qsTr("Delete this preset")
                    onClicked: root.deleteRequested(root.presetId)
                }

                SecondaryButton {
                    text: qsTr("Version history")
                    compact: true
                    visible: root.mode === "edit"
                    accessibleName: qsTr("Open version history")
                    onClicked: root.versionHistoryRequested(root.presetId)
                }

                SecondaryButton {
                    text: qsTr("Compare")
                    compact: true
                    visible: root.mode === "edit"
                    accessibleName: qsTr("Compare stored and selected image")
                    onClicked: root.compareRequested(root.presetId)
                }

                Item {
                    Layout.fillWidth: true
                }

                SecondaryButton {
                    text: qsTr("Cancel")
                    enabled: !root.busySaving
                    accessibleName: qsTr("Cancel")
                    onClicked: root.cancel()
                }

                PrimaryButton {
                    text: root.saveText
                    busy: root.busySaving
                    enabled: !root.readOnly && !root.busySaving
                    accessibleName: root.saveText
                    onClicked: root.save()
                }
            }
        }
    }

    FileDialog {
        id: imageDialog

        title: qsTr("Choose a preset image")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Images (*.png *.jpg *.jpeg *.webp)")]
        onAccepted: root.chooseImage(selectedFile)
    }

    Image {
        id: imageProbe

        visible: false
        asynchronous: true
        cache: false
        sourceSize: Qt.size(root.maxImageDimension, root.maxImageDimension)
        onStatusChanged: {
            if (status === Image.Ready) {
                root.imagePending = false
                root.imageError = ""
                root.imageValue = source
                root.imageName = root.imageFileName(source.toString())
            } else if (status === Image.Error && root.imagePending) {
                root.imagePending = false
                root.imageError = qsTr("The image could not be read")
            }
        }
    }

    function syncStateLabel() {
        if (root.syncState === "synced" || root.syncState === "cached")
            return qsTr("Synced")
        if (root.syncState === "local_changes")
            return qsTr("Local changes")
        return qsTr("Local only")
    }
}
