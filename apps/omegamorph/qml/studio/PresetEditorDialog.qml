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
        { value: "private", label: qsTr("PRIVATE"), enabled: true },
        { value: "shared", label: qsTr("SHARED"), enabled: false }
    ]
    readonly property string titleText: root.mode === "edit" ? qsTr("EDIT PRESET")
                                       : root.mode === "save-as" ? qsTr("SAVE PRESET AS NEW")
                                       : qsTr("CREATE PRESET")
    readonly property string saveText: root.mode === "edit" ? qsTr("SAVE CHANGES")
                                      : root.mode === "save-as" ? qsTr("SAVE AS NEW PRESET")
                                      : qsTr("CREATE PRESET")

    signal saved(string presetId)
    signal cancelled()
    signal deleteRequested(string presetId)
    signal versionHistoryRequested(string presetId)
    signal compareRequested(string presetId)

    function modelLabel(family) {
        if (family === "lucy")
            return qsTr("LUCY")
        if (family === "lucy-restyle")
            return qsTr("LUCY RESTYLE")
        if (family === "lucy-vton")
            return qsTr("LUCY TRY-ON")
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
            return qsTr("NAME IS REQUIRED")
        if (value.length > root.maxNameLength)
            return qsTr("NAME MUST BE %1 CHARACTERS OR FEWER").arg(root.maxNameLength)
        return ""
    }

    function promptError() {
        const value = root.promptValue.trim()
        if (value.length === 0 && root.imageValue.toString().length === 0)
            return qsTr("ENTER A PROMPT OR CHOOSE AN IMAGE")
        if (value.length > root.maxPromptLength)
            return qsTr("PROMPT MUST BE %1 CHARACTERS OR FEWER").arg(root.maxPromptLength)
        return ""
    }

    function modelError() {
        for (let index = 0; index < root.modelFamilies.length; ++index) {
            if (String(root.modelFamilies[index]) === root.modelValue)
                return ""
        }
        return qsTr("CHOOSE A MODEL")
    }

    function folderFieldError() {
        if (root.folderNameValue.length > 0 && root.folderIdForName(root.folderNameValue).length === 0)
            return qsTr("CHOOSE AN EXISTING FOLDER")
        return ""
    }

    function visibilityError() {
        return root.visibilityValue === "private" || root.visibilityValue === "shared" ? "" : qsTr("CHOOSE A VISIBILITY")
    }

    function noteError() {
        return root.noteValue.length > root.maxNoteLength ? qsTr("NOTE MUST BE %1 CHARACTERS OR FEWER").arg(root.maxNoteLength) : ""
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
        return qsTr("THE PRESET COULD NOT BE SAVED")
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
            root.imageError = qsTr("CHOOSE A PNG, JPEG, OR WEBP IMAGE")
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
            root.folderError = qsTr("FOLDER NAME IS REQUIRED")
            newFolderField.forceActiveFocus()
            return
        }
        if (name.length > root.maxFolderNameLength) {
            root.folderError = qsTr("FOLDER NAME MUST BE %1 CHARACTERS OR FEWER").arg(root.maxFolderNameLength)
            newFolderField.forceActiveFocus()
            newFolderField.selectAll()
            return
        }
        const id = root.presetModel.createFolder(name)
        if (id === undefined || id === null || String(id).length === 0) {
            root.folderError = root.modelErrorText().length > 0 && root.modelErrorText() !== qsTr("THE PRESET COULD NOT BE SAVED") ? root.modelErrorText() : qsTr("A FOLDER WITH THIS NAME ALREADY EXISTS")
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
        App.notify(qsTr("PRESET SAVED"), "success")
        root.saved(id)
        root.close()
    }

    function syncWithServer() {
        if (!root.serverSyncPossible || root.readOnly)
            return
        const requested = root.presetModel.requestServerSync(root.presetId)
        root.preset = root.presetModel.presetById(root.presetId)
        App.notify(requested ? qsTr("SERVER SYNC REQUESTED FOR THIS PRESET") : qsTr("NO SERVER CHANGES TO SYNC"), "info")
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
        Accessible.description: root.isBuiltIn ? qsTr("BUILT-IN PRESETS ARE READ-ONLY.") : qsTr("EDIT THE PRESET NAME, PROMPT, MODEL, FOLDER, VISIBILITY, NOTE, AND IMAGE.")
        Accessible.focusable: true
        implicitHeight: Math.min(formColumn.implicitHeight, Math.max(1, root.maximumDialogHeight - root.topPadding - root.bottomPadding))
        contentWidth: width
        contentHeight: formColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("PRESET EDITOR VERTICAL SCROLL BAR")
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
                    textFormat: Text.PlainText
                }

                IconButton {
                    id: closeButton

                    iconText: "×"
                    enabled: !root.busySaving
                    accessibleName: qsTr("CLOSE")
                    onClicked: root.cancel()
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.readOnly
                text: qsTr("BUILT-IN PRESETS ARE READ-ONLY. USE \"SAVE AS NEW PRESET\" TO CREATE YOUR OWN COPY.")
                color: Colors.warning
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            FormField {
                id: nameField

                Layout.fillWidth: true
                label: qsTr("NAME")
                placeholder: qsTr("PRESET NAME")
                value: root.nameValue
                errorText: root.validationAttempted ? root.nameError() : ""
                enabled: !root.readOnly
                onEdited: function(value) { root.nameValue = value }
                onAccepted: root.save()
            }

            FormField {
                id: promptField

                Layout.fillWidth: true
                label: qsTr("PROMPT")
                placeholder: qsTr("DESCRIBE THE STYLE OR EDIT THIS PRESET APPLIES...")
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
                textFormat: Text.PlainText
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Text {
                    text: qsTr("MODEL")
                    color: Colors.foreground
                    font: Theme.fontBody
                    textFormat: Text.PlainText
                }

                SegmentedControl {
                    id: modelControl

                    model: root.modelChoices
                    currentValue: root.modelValue
                    variant: "pills"
                    enabled: !root.readOnly
                    accessibleName: qsTr("MODEL")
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
                    textFormat: Text.PlainText
                }
            }

            FormField {
                id: folderField

                Layout.fillWidth: true
                label: qsTr("FOLDER")
                placeholder: qsTr("NO FOLDER")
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
                    placeholderText: qsTr("NEW FOLDER NAME")
                    accessibleName: qsTr("NEW FOLDER NAME")
                    accessibleDescription: root.folderError.length > 0 ? root.folderError : qsTr("ENTER A FOLDER NAME, THEN PRESS ENTER OR ACTIVATE CREATE FOLDER")
                    enabled: !root.readOnly
                    onTextEdited: {
                        root.newFolderName = text
                        root.folderError = ""
                    }
                    onAccepted: root.createNewFolder()
                }

                SecondaryButton {
                    text: qsTr("ADD FOLDER")
                    compact: true
                    enabled: !root.readOnly && root.newFolderName.trim().length > 0
                    accessibleName: qsTr("CREATE FOLDER")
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
                textFormat: Text.PlainText
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("FOLDERS ARE STORED LOCALLY ON THIS DEVICE; THE CHARACTER API HAS NO FOLDER SUPPORT.")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Text {
                    text: qsTr("VISIBILITY")
                    color: Colors.foreground
                    font: Theme.fontBody
                    textFormat: Text.PlainText
                }

                SegmentedControl {
                    id: visibilityControl

                    model: root.visibilityChoices
                    currentValue: root.visibilityValue
                    variant: "pills"
                    enabled: !root.readOnly
                    accessibleName: qsTr("VISIBILITY")
                    Accessible.description: root.validationAttempted ? root.visibilityError() : qsTr("SHARED PRESETS ARE STORED LOCALLY ONLY AND CANNOT BE PUBLISHED")
                    onActivated: function(value) { root.visibilityValue = String(value) }
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("SHARED PRESETS ARE NOT SUPPORTED BY THE CURRENT BACKEND; THEY ARE STORED LOCALLY ONLY AND CANNOT BE PUBLISHED.")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                }
            }

            FormField {
                id: noteField

                Layout.fillWidth: true
                label: qsTr("NOTE (OPTIONAL, LOCAL ONLY)")
                placeholder: qsTr("PRIVATE NOTE FOR THIS PRESET")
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
                    accessibleName: qsTr("ENHANCE PROMPT")
                    onToggled: function(checked) { root.enhanceValue = checked }
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("LET THE MODEL EXPAND THE PROMPT WHEN THE PRESET IS USED")
                    color: Colors.mutedForeground
                    font: Theme.fontBody
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Text {
                    text: qsTr("IMAGE")
                    color: Colors.foreground
                    font: Theme.fontBody
                    textFormat: Text.PlainText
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
                                text: qsTr("NO IMAGE")
                                color: Colors.mutedForeground
                                font: Theme.fontSmall
                                Accessible.ignored: true
                                textFormat: Text.PlainText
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
                            textFormat: Text.PlainText
                        }

                        RowLayout {
                            spacing: Metrics.spacingSm

                            SecondaryButton {
                                id: pickImageButton

                                text: root.imageValue.toString().length > 0 ? qsTr("REPLACE IMAGE") : qsTr("CHOOSE IMAGE")
                                compact: true
                                enabled: !root.readOnly
                                accessibleName: root.imageValue.toString().length > 0 ? qsTr("REPLACE PRESET IMAGE") : qsTr("CHOOSE PRESET IMAGE")
                                accessibleDescription: root.imageError.length > 0 ? root.imageError : qsTr("CHOOSE A LOCAL PNG, JPEG, OR WEBP IMAGE; THE PREVIEW IS BOUNDED TO %1 PX").arg(root.maxImageDimension)
                                onClicked: imageDialog.open()
                            }

                            GhostButton {
                                text: qsTr("REMOVE")
                                compact: true
                                visible: root.imageValue.toString().length > 0
                                enabled: !root.readOnly
                                accessibleName: qsTr("REMOVE PRESET IMAGE")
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
                            textFormat: Text.PlainText
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("LOCAL IMAGES STAY ON THIS DEVICE AND ARE SENT TO REALTIME SESSIONS DIRECTLY; ONLY REMOTE IMAGE URLS CAN BE ATTACHED TO A SERVER CHARACTER.")
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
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
                        text: root.serverId.length > 0 ? qsTr("LINKED TO A SERVER CHARACTER.") : qsTr("LOCAL ONLY; NOT UPLOADED AS A SERVER CHARACTER.")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    SecondaryButton {
                        text: qsTr("SYNC WITH SERVER")
                        compact: true
                        enabled: root.serverSyncPossible && root.serverSyncNeeded && !root.readOnly
                        accessibleName: qsTr("SYNC PRESET WITH SERVER CHARACTER")
                        accessibleDescription: root.serverSyncPossible ? qsTr("CREATE OR UPDATE THE MATCHING SERVER CHARACTER THROUGH THE CHARACTERS API") : qsTr("SIGN IN TO SYNC PRESETS WITH SERVER CHARACTERS")
                        onClicked: root.syncWithServer()
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.serverSyncPossible
                              ? qsTr("SERVER SYNC USES THE CHARACTER ENDPOINTS AND COVERS NAME, PROMPT, FAVORITE, AND REMOTE IMAGE URL ONLY; FOLDERS, VERSIONS, NOTES, AND VISIBILITY STAY LOCAL.")
                              : qsTr("SIGN IN TO SYNC THIS PRESET AS A SERVER CHARACTER.")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    Switch {
                        checked: false
                        enabled: false
                        accessibleName: qsTr("PUBLISH PRESET (UNAVAILABLE: THE CURRENT BACKEND HAS NO PUBLISH ENDPOINT)")
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("PUBLISHING TO A SHARED GALLERY IS NOT SUPPORTED BY THE CURRENT BACKEND AND STAYS DISABLED.")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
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
                textFormat: Text.PlainText
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                GhostButton {
                    text: qsTr("DELETE")
                    compact: true
                    visible: root.mode === "edit" && !root.isBuiltIn
                    foregroundColor: Colors.destructive
                    hoveredForegroundColor: Colors.destructive
                    accessibleName: qsTr("DELETE THIS PRESET")
                    onClicked: root.deleteRequested(root.presetId)
                }

                SecondaryButton {
                    text: qsTr("VERSION HISTORY")
                    compact: true
                    visible: root.mode === "edit"
                    accessibleName: qsTr("OPEN VERSION HISTORY")
                    onClicked: root.versionHistoryRequested(root.presetId)
                }

                SecondaryButton {
                    text: qsTr("COMPARE")
                    compact: true
                    visible: root.mode === "edit"
                    accessibleName: qsTr("COMPARE STORED AND SELECTED IMAGE")
                    onClicked: root.compareRequested(root.presetId)
                }

                Item {
                    Layout.fillWidth: true
                }

                SecondaryButton {
                    text: qsTr("CANCEL")
                    enabled: !root.busySaving
                    accessibleName: qsTr("CANCEL")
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

        title: qsTr("CHOOSE A PRESET IMAGE")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("IMAGES (*.PNG *.JPG *.JPEG *.WEBP)")]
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
                root.imageError = qsTr("THE IMAGE COULD NOT BE READ")
            }
        }
    }

    function syncStateLabel() {
        if (root.syncState === "synced" || root.syncState === "cached")
            return qsTr("SYNCED")
        if (root.syncState === "local_changes")
            return qsTr("LOCAL CHANGES")
        return qsTr("LOCAL ONLY")
    }
}
