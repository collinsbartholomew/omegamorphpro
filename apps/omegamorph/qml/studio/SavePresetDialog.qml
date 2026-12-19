pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import OmegaMorph

Dialog {
    id: root

    property string dialogId: "save-preset"
    property var presetModel: Presets
    property bool validationAttempted: false
    property string formError: ""
    property bool busySaving: false
    property Item focusReturnItem: null
    property Item previousFocusItem: null

    property string nameValue: ""
    property string promptValue: ""
    property string modelValue: "lucy"
    property string folderIdValue: ""
    property string folderNameValue: ""
    property url imageValue: ""
    property string imageName: ""
    property string imageError: ""
    property bool imagePending: false

    readonly property int maxNameLength: 200
    readonly property int maxPromptLength: 5000
    readonly property int maxImageDimension: 1024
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

    signal saved(string presetId)
    signal cancelled()

    function modelLabel(family) {
        if (family === "lucy")
            return qsTr("LUCY")
        if (family === "lucy-restyle")
            return qsTr("LUCY RESTYLE")
        if (family === "lucy-vton")
            return qsTr("LUCY TRY-ON")
        return family
    }

    function normalizeSessionModel(model) {
        const value = String(model !== undefined && model !== null ? model : "")
        if (value.indexOf("restyle") >= 0)
            return "lucy-restyle"
        if (value.indexOf("vton") >= 0 || value.indexOf("try") >= 0)
            return "lucy-vton"
        return "lucy"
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

    function validForm() {
        return root.nameError().length === 0 && root.promptError().length === 0
                && root.modelError().length === 0 && root.folderFieldError().length === 0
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
        else if (root.imageError.length > 0)
            chooseImageButton.forceActiveFocus()
        else
            nameField.focusInput()
    }

    function modelErrorText() {
        if (root.presetModel !== null && root.presetModel !== undefined && root.presetModel.lastError !== undefined && String(root.presetModel.lastError).length > 0)
            return String(root.presetModel.lastError)
        return qsTr("THE PRESET COULD NOT BE SAVED")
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

    function resetForm() {
        root.nameValue = ""
        root.promptValue = Session.prompt
        root.modelValue = root.normalizeSessionModel(Session.model)
        root.folderIdValue = ""
        root.folderNameValue = ""
        root.imageValue = ""
        root.imageName = ""
        root.imageError = ""
        root.imagePending = false
        root.validationAttempted = false
        root.formError = ""
    }

    function loadContext(data) {
        const context = data !== null && data !== undefined ? data : {}
        root.resetForm()
        if (context.prompt !== undefined && context.prompt !== null && String(context.prompt).length > 0)
            root.promptValue = String(context.prompt)
        if (context.model !== undefined && context.model !== null && String(context.model).length > 0)
            root.modelValue = root.normalizeSessionModel(context.model)
        if (context.name !== undefined && context.name !== null)
            root.nameValue = String(context.name)
        // The realtime composer and the library's save-a-copy flow already
        // validated the reference; attach it instead of dropping the payload.
        const carriedImage = context.imageUrl !== undefined && context.imageUrl !== null ? String(context.imageUrl) : ""
        if (carriedImage.length > 0) {
            root.imageValue = carriedImage
            root.imageName = root.imageFileName(carriedImage)
            root.imageError = ""
            root.imagePending = false
        }
    }

    function save() {
        if (root.busySaving)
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
        const fields = {
            "name": root.nameValue.trim(),
            "prompt": root.promptValue.trim(),
            "modelFamily": root.modelValue,
            "folderId": root.folderIdValue,
            "visibility": "private",
            "imageUrl": root.imageValue.toString(),
            "select": true
        }
        const created = root.presetModel.createPreset(fields)
        if (created === undefined || created === null || String(created).length === 0) {
            root.busySaving = false
            root.formError = root.modelErrorText()
            return
        }
        root.busySaving = false
        App.notify(qsTr("PRESET SAVED"), "success")
        root.saved(String(created))
        root.close()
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

    modal: true
    focus: true
    closePolicy: root.busySaving ? Popup.NoAutoClose : Popup.CloseOnEscape
    anchors.centerIn: Overlay.overlay ? Overlay.overlay : parent
    width: Math.min(Metrics.dialogWidth, Math.max(280, root.dialogAvailableWidth - Metrics.spacing2xl))
    height: Math.min(root.maximumDialogHeight, root.naturalHeight)
    padding: Metrics.spacingXl
    title: qsTr("SAVE AS PRESET")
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
        nameField.focusInput()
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

    contentItem: Flickable {
        id: flick

        function announceError(message) {
            if (message.length > 0)
                Accessible.announce(message, Accessible.Assertive)
        }

        Accessible.role: Accessible.Dialog
        Accessible.name: qsTr("SAVE AS PRESET")
        Accessible.description: qsTr("SAVE THE CURRENT PROMPT AS A NEW LOCAL PRESET.")
        Accessible.focusable: true
        implicitHeight: Math.min(formColumn.implicitHeight, Math.max(1, root.maximumDialogHeight - root.topPadding - root.bottomPadding))
        contentWidth: width
        contentHeight: formColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("SAVE PRESET VERTICAL SCROLL BAR")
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
                    text: qsTr("SAVE AS PRESET")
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
                text: qsTr("SAVED PRESETS ARE PRIVATE TO THIS DEVICE. THE CURRENT BACKEND HAS NO PUBLISH ENDPOINT, AND FOLDERS, VERSIONS, AND NOTES ARE STORED LOCALLY ONLY.")
                color: Colors.mutedForeground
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

                Text {
                    Layout.fillWidth: true
                    text: qsTr("GENERAL, ANY MODEL")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    textFormat: Text.PlainText
                    Accessible.ignored: true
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
                onEdited: function(value) {
                    root.folderNameValue = value
                    root.folderIdValue = root.folderIdForName(value)
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Text {
                    text: qsTr("IMAGE (OPTIONAL)")
                    color: Colors.foreground
                    font: Theme.fontBody
                    textFormat: Text.PlainText
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    Rectangle {
                        Layout.preferredWidth: Metrics.presetPreviewWidth
                        Layout.preferredHeight: Metrics.presetPreviewHeight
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

                        Text {
                            anchors.centerIn: parent
                            visible: root.imageValue.toString().length === 0
                            text: qsTr("NO IMAGE")
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            Accessible.ignored: true
                            textFormat: Text.PlainText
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
                                id: chooseImageButton

                                text: root.imageValue.toString().length > 0 ? qsTr("REPLACE IMAGE") : qsTr("CHOOSE IMAGE")
                                compact: true
                                accessibleName: root.imageValue.toString().length > 0 ? qsTr("REPLACE PRESET IMAGE") : qsTr("CHOOSE PRESET IMAGE")
                                accessibleDescription: root.imageError.length > 0 ? root.imageError : qsTr("CHOOSE A LOCAL PNG, JPEG, OR WEBP IMAGE; THE PREVIEW IS BOUNDED TO %1 PX").arg(root.maxImageDimension)
                                onClicked: imageDialog.open()
                            }

                            GhostButton {
                                text: qsTr("REMOVE")
                                compact: true
                                visible: root.imageValue.toString().length > 0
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
                    text: qsTr("SAVE PRESET")
                    busy: root.busySaving
                    enabled: !root.busySaving
                    accessibleName: qsTr("SAVE PRESET")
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
}
