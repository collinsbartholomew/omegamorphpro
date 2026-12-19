pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import QtQuick.Window

Controls.Dialog {
    id: root

    property string dialogId: "library-folder"
    property var presetModel: null
    property string mode: "create"
    property string folderId: ""
    property string initialName: ""
    property string errorText: ""
    property Item focusReturnItem: null
    property Item previousFocusItem: null
    readonly property string descriptionText: root.mode === "delete" ? qsTr("REMOVE %1? PRESETS INSIDE ARE NOT DELETED AND WILL MOVE TO GENERAL. THIS CHANGES ONLY THIS DEVICE.").arg(root.initialName) : qsTr("FOLDERS ORGANIZE THE LIBRARY ON THIS DEVICE. THEY ARE NOT SYNCHRONIZED TO THE SERVER.")

    signal succeeded(string message)

    function present(nextMode, nextFolderId, nextName) {
        root.mode = nextMode
        root.folderId = nextFolderId || ""
        root.initialName = nextName || ""
        root.errorText = ""
        nameField.text = root.initialName
        open()
    }

    function syncDialog() {
        const data = App.dialogData !== null && App.dialogData !== undefined ? App.dialogData : ({})
        if (data.presetModel !== undefined && data.presetModel !== null)
            root.presetModel = data.presetModel
        if (App.activeDialog === root.dialogId && !root.opened)
            root.open()
        else if (App.activeDialog !== root.dialogId && root.opened)
            root.close()
    }

    function loadContext(data) {
        const context = data !== null && data !== undefined ? data : ({})
        root.mode = context.mode !== undefined && context.mode !== null ? String(context.mode) : "create"
        root.folderId = context.folderId !== undefined && context.folderId !== null ? String(context.folderId) : ""
        root.initialName = context.name !== undefined && context.name !== null ? String(context.name) : ""
        root.errorText = ""
        if (context.presetModel !== undefined && context.presetModel !== null)
            root.presetModel = context.presetModel
    }

    function submit() {
        if (root.presetModel === null || root.presetModel === undefined) {
            root.errorText = qsTr("THE LOCAL PRESET LIBRARY IS UNAVAILABLE.")
            return
        }
        if (root.mode === "delete") {
            if (!root.presetModel.deleteFolder(root.folderId)) {
                root.errorText = qsTr("THIS FOLDER COULD NOT BE REMOVED.")
                return
            }
            const removedName = root.initialName
            close()
            root.succeeded(qsTr("FOLDER %1 WAS REMOVED ON THIS DEVICE. ITS PRESETS MOVED TO GENERAL.").arg(removedName))
            return
        }
        const name = nameField.text.trim()
        if (name.length === 0) {
            root.errorText = qsTr("ENTER A FOLDER NAME.")
            nameField.forceActiveFocus()
            return
        }
        if (root.mode === "rename") {
            if (!root.presetModel.renameFolder(root.folderId, name)) {
                root.errorText = qsTr("CHOOSE A UNIQUE FOLDER NAME.")
                nameField.forceActiveFocus()
                return
            }
            close()
            root.succeeded(qsTr("FOLDER RENAMED ON THIS DEVICE."))
            return
        }
        const id = root.presetModel.createFolder(name)
        if (String(id).length === 0) {
            root.errorText = qsTr("CHOOSE A UNIQUE FOLDER NAME. FOLDER CAPACITY MAY ALSO BE FULL.")
            nameField.forceActiveFocus()
            return
        }
        close()
        root.succeeded(qsTr("FOLDER CREATED ON THIS DEVICE."))
    }

    parent: Controls.Overlay.overlay
    x: Math.round((parent.width - width) / 2)
    y: Math.round((parent.height - height) / 2)
    width: Math.max(Metrics.mobileWindowMinWidth - Metrics.spacing2xl, Math.min(Metrics.dialogWidthSmall, parent.width - Metrics.spacing2xl))
    modal: true
    focus: true
    padding: Metrics.spacingXl
    title: root.mode === "delete" ? qsTr("REMOVE FOLDER") : root.mode === "rename" ? qsTr("RENAME FOLDER") : qsTr("NEW LOCAL FOLDER")
    closePolicy: Controls.Popup.CloseOnEscape
    standardButtons: Controls.Dialog.NoButton
    header: null

    Controls.Overlay.modal: Rectangle {
        color: Colors.scrimSoft
    }

    onAboutToShow: {
        root.previousFocusItem = root.focusReturnItem
        if (!root.previousFocusItem && dialogContent.Window.window)
            root.previousFocusItem = dialogContent.Window.window.activeFocusItem
    }
    onOpened: Qt.callLater(function() {
        if (root.mode === "delete")
            deleteButton.forceActiveFocus()
        else
            nameField.forceActiveFocus()
    })
    onErrorTextChanged: {
        if (root.opened && root.errorText.length > 0)
            dialogContent.announceError(root.errorText)
    }
    onClosed: {
        root.errorText = ""
        const item = root.focusReturnItem ? root.focusReturnItem : root.previousFocusItem
        root.previousFocusItem = null
        if (item) {
            Qt.callLater(function() {
                if (item && item.visible && item.enabled)
                    item.forceActiveFocus()
            })
        }
    }

    background: Rectangle {
        color: Colors.popover
        border.width: Metrics.borderWidth
        border.color: root.activeFocus ? Colors.inputBorder : Colors.border
        radius: Metrics.radiusBase
    }

    contentItem: ColumnLayout {
        id: dialogContent

        function announceError(message) {
            if (message.length > 0)
                Accessible.announce(message, Accessible.Assertive)
        }

        spacing: Metrics.spacingMd

        Accessible.role: Accessible.Dialog
        Accessible.name: root.title
        Accessible.description: root.descriptionText
        Accessible.focusable: true

        Text {
            Layout.fillWidth: true
            text: root.descriptionText
            color: Colors.mutedForeground
            font: Theme.fontBody
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            visible: root.mode !== "delete"
            text: qsTr("FOLDER NAME")
            color: Colors.foreground
            font: Theme.fontLabel
            Accessible.ignored: true
            textFormat: Text.PlainText
        }

        TextField {
            id: nameField

            Layout.fillWidth: true
            Layout.preferredHeight: Metrics.inputHeight
            visible: root.mode !== "delete"
            maximumLength: 100
            placeholderText: qsTr("FOLDER NAME")
            accessibleName: qsTr("FOLDER NAME")
            accessibleDescription: root.errorText
            onAccepted: root.submit()
        }

        Text {
            Layout.fillWidth: true
            visible: root.errorText.length > 0
            text: root.errorText
            color: Colors.destructive
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text
        }
    }

    footer: RowLayout {
        height: Metrics.minimumTouchTarget
        spacing: Metrics.spacingSm

        Item {
            Layout.fillWidth: true
        }

        SecondaryButton {
            text: qsTr("CANCEL")
            implicitHeight: Metrics.minimumTouchTarget
            onClicked: root.close()
        }

        PrimaryButton {
            id: deleteButton

            text: root.mode === "delete" ? qsTr("REMOVE FOLDER") : root.mode === "rename" ? qsTr("RENAME") : qsTr("CREATE FOLDER")
            normalBackground: root.mode === "delete" ? Colors.destructive : Colors.accent
            foregroundColor: root.mode === "delete" ? Colors.destructiveForeground : Colors.textOnAccent
            implicitHeight: Metrics.minimumTouchTarget
            onClicked: root.submit()
        }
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
}
