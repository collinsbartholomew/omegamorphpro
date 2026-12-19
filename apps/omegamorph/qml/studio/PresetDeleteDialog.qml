pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import OmegaMorph

Dialog {
    id: root

    property string dialogId: "preset-delete"
    property var presetModel: Presets
    property string presetId: ""
    property var preset: ({})
    property bool busy: false
    property string formError: ""
    property Item focusReturnItem: null
    property Item previousFocusItem: null
    property bool canDeleteLocal: true
    property bool canRequestServerDelete: true
    property bool requestServerChecked: true
    property string contextServerId: ""

    readonly property string presetName: root.preset !== null && root.preset !== undefined && root.preset.name !== undefined ? String(root.preset.name) : ""
    readonly property string confirmationText: root.presetName.length > 0 ? qsTr("THIS PERMANENTLY DELETES \"%1\" AND ITS LOCAL VERSIONS, FOLDER ASSIGNMENT, NOTE, AND VISIBILITY FROM THIS DEVICE.").arg(root.presetName) : qsTr("THIS PERMANENTLY DELETES THE SELECTED PRESET AND ITS LOCAL METADATA FROM THIS DEVICE.")
    readonly property string modelServerId: root.preset !== null && root.preset !== undefined && root.preset.serverId !== undefined && root.preset.serverId !== null ? String(root.preset.serverId) : ""
    readonly property string serverId: root.contextServerId.length > 0 ? root.contextServerId : root.modelServerId
    readonly property bool serverLinked: root.serverId.length > 0
    readonly property bool isBuiltIn: root.preset !== null && root.preset !== undefined && Boolean(root.preset.isBuiltIn)
    readonly property real dialogAvailableWidth: Overlay.overlay ? Overlay.overlay.width : (parent ? parent.width : Metrics.windowWidth)
    readonly property real dialogAvailableHeight: Overlay.overlay ? Overlay.overlay.height : (parent ? parent.height : Metrics.windowHeight)
    readonly property bool compact: root.dialogAvailableWidth < Metrics.breakpointSm
    readonly property real maximumDialogHeight: root.dialogAvailableHeight * 0.9
    readonly property real naturalHeight: flick.implicitHeight + root.topPadding + root.bottomPadding

    signal deleted(string presetId)
    signal serverDeleteRequested(string presetId)
    signal cancelled()

    function loadContext(data) {
        const context = data !== null && data !== undefined ? data : {}
        root.presetId = context.presetId !== undefined && context.presetId !== null ? String(context.presetId) : ""
        root.contextServerId = context.serverId !== undefined && context.serverId !== null ? String(context.serverId) : ""
        root.canDeleteLocal = context.canDeleteLocal !== undefined ? Boolean(context.canDeleteLocal) : true
        root.canRequestServerDelete = context.canRequestServerDelete !== undefined ? Boolean(context.canRequestServerDelete) : true
        root.requestServerChecked = root.canRequestServerDelete
        root.formError = ""
        root.preset = root.presetId.length > 0 && root.presetModel !== null && root.presetModel !== undefined
                       ? root.presetModel.presetById(root.presetId) : ({})
    }

    function modelErrorText() {
        if (root.presetModel !== null && root.presetModel !== undefined && root.presetModel.lastError !== undefined && String(root.presetModel.lastError).length > 0)
            return String(root.presetModel.lastError)
        return qsTr("THE PRESET COULD NOT BE DELETED")
    }

    function confirmDelete() {
        if (root.busy || root.isBuiltIn || root.presetId.length === 0)
            return
        root.busy = true
        root.formError = ""
        if (root.requestServerChecked && root.canRequestServerDelete && root.serverId.length > 0) {
            if (root.presetModel.requestServerDelete(root.presetId))
                root.serverDeleteRequested(root.presetId)
        }
        let ok = true
        if (root.canDeleteLocal) {
            ok = root.presetModel.removePreset(root.presetId)
            if (ok) {
                App.notify(qsTr("PRESET DELETED FROM THIS DEVICE"), "success")
                root.deleted(root.presetId)
            }
        }
        root.busy = false
        if (!ok) {
            root.formError = root.modelErrorText()
            return
        }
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
    closePolicy: root.busy ? Popup.NoAutoClose : Popup.CloseOnEscape
    anchors.centerIn: Overlay.overlay ? Overlay.overlay : parent
    width: Math.min(Metrics.dialogWidth, Math.max(280, root.dialogAvailableWidth - Metrics.spacing2xl))
    height: Math.min(root.maximumDialogHeight, root.naturalHeight)
    padding: Metrics.spacingXl
    title: qsTr("DELETE PRESET")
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
        cancelButton.forceActiveFocus()
    })

    onClosed: {
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId)
        const item = root.focusReturnItem ? root.focusReturnItem : root.previousFocusItem
        root.previousFocusItem = null
        if (item) {
            Qt.callLater(function() {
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

        function onPresetRemoved(id) {
            if (String(id) === root.presetId && root.opened)
                root.close()
        }
    }

    contentItem: Flickable {
        id: flick

        function announceError(message) {
            if (message.length > 0)
                Accessible.announce(message, Accessible.Assertive)
        }

        Accessible.role: Accessible.Dialog
        Accessible.name: qsTr("DELETE PRESET")
        Accessible.description: root.confirmationText
        Accessible.focusable: true
        implicitHeight: Math.min(formColumn.implicitHeight, Math.max(1, root.maximumDialogHeight - root.topPadding - root.bottomPadding))
        contentWidth: width
        contentHeight: formColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        ColumnLayout {
            id: formColumn

            width: flick.width
            spacing: Metrics.spacingLg

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                Icon {
                    name: "warning"
                    size: Metrics.iconLg
                    color: Colors.destructive
                    Accessible.ignored: true
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("DELETE PRESET?")
                    color: Colors.foreground
                    font: Theme.fontTitle
                    wrapMode: Text.WordWrap
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                    textFormat: Text.PlainText
                }

                IconButton {
                    iconText: "×"
                    enabled: !root.busy
                    accessibleName: qsTr("CLOSE")
                    onClicked: root.cancel()
                }
            }

            Text {
                Layout.fillWidth: true
                text: root.confirmationText
                color: Colors.mutedForeground
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            CheckBox {
                id: serverDeleteCheck

                Layout.fillWidth: true
                visible: root.serverLinked && root.canRequestServerDelete
                text: qsTr("ALSO REQUEST DELETION OF THE LINKED SERVER CHARACTER THROUGH THE CHARACTERS API")
                checked: root.requestServerChecked
                font: Theme.fontBody
                Accessible.role: Accessible.CheckBox
                Accessible.name: text
                onToggled: root.requestServerChecked = checked
            }

            Text {
                Layout.fillWidth: true
                visible: root.serverLinked
                text: root.canRequestServerDelete
                      ? qsTr("A SERVER DELETION REQUEST IS DISPATCHED THROUGH THE LOCAL PRESET MODEL; THE LOCAL COPY IS REMOVED IMMEDIATELY.")
                      : qsTr("THIS PRESET IS LINKED TO A SERVER CHARACTER, BUT SERVER DELETION CANNOT BE REQUESTED FROM THIS DIALOG.")
                color: Colors.warning
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            Text {
                Layout.fillWidth: true
                visible: root.isBuiltIn
                text: qsTr("BUILT-IN PRESETS CANNOT BE DELETED.")
                color: Colors.warning
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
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
                    id: cancelButton

                    text: qsTr("CANCEL")
                    enabled: !root.busy
                    accessibleName: qsTr("CANCEL DELETION")
                    onClicked: root.cancel()
                }

                PrimaryButton {
                    text: qsTr("DELETE PRESET")
                    busy: root.busy
                    enabled: !root.busy && !root.isBuiltIn && root.presetId.length > 0 && root.canDeleteLocal
                    normalBackground: Colors.destructive
                    hoveredBackground: Colors.destructiveMuted
                    foregroundColor: Colors.destructiveForeground
                    selectionBorder: false
                    accessibleName: qsTr("DELETE PRESET PERMANENTLY")
                    accessibleDescription: qsTr("THIS CANNOT BE UNDONE")
                    onClicked: root.confirmDelete()
                }
            }
        }
    }
}
