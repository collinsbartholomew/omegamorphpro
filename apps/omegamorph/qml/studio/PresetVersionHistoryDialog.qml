pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import OmegaMorph

Dialog {
    id: root

    property string dialogId: "preset-version-history"
    property var presetModel: Presets
    property string presetId: ""
    property var versions: []
    property var preset: ({})
    property string formError: ""
    property Item focusReturnItem: null
    property Item previousFocusItem: null

    readonly property bool isBuiltIn: root.preset !== null && root.preset !== undefined && Boolean(root.preset.isBuiltIn)
    readonly property int currentVersion: root.preset !== null && root.preset !== undefined && root.preset.currentVersion !== undefined ? Number(root.preset.currentVersion) : 1
    readonly property string presetName: root.preset !== null && root.preset !== undefined && root.preset.name !== undefined ? String(root.preset.name) : ""
    readonly property string syncState: root.preset !== null && root.preset !== undefined && root.preset.syncState !== undefined ? String(root.preset.syncState) : "local"
    readonly property string serverId: root.preset !== null && root.preset !== undefined && root.preset.serverId !== undefined && root.preset.serverId !== null ? String(root.preset.serverId) : ""
    readonly property real dialogAvailableWidth: Overlay.overlay ? Overlay.overlay.width : (parent ? parent.width : Metrics.windowWidth)
    readonly property real dialogAvailableHeight: Overlay.overlay ? Overlay.overlay.height : (parent ? parent.height : Metrics.windowHeight)
    readonly property bool compact: root.dialogAvailableWidth < Metrics.breakpointSm
    readonly property real maximumDialogHeight: root.dialogAvailableHeight * 0.9
    readonly property real naturalHeight: flick.implicitHeight + root.topPadding + root.bottomPadding

    signal versionSelected(int version)
    signal versionCreated(int version)
    signal cancelled()

    function reloadVersions() {
        if (root.presetId.length === 0 || root.presetModel === null || root.presetModel === undefined) {
            root.versions = []
            return
        }
        const list = root.presetModel.versionsForPreset(root.presetId)
        const ordered = []
        for (let index = list.length - 1; index >= 0; --index)
            ordered.push(list[index])
        root.versions = ordered
        root.preset = root.presetModel.presetById(root.presetId)
    }

    function loadContext(data) {
        const context = data !== null && data !== undefined ? data : {}
        root.presetId = context.presetId !== undefined && context.presetId !== null ? String(context.presetId) : ""
        root.formError = ""
        root.reloadVersions()
    }

    function modelErrorText() {
        if (root.presetModel !== null && root.presetModel !== undefined && root.presetModel.lastError !== undefined && String(root.presetModel.lastError).length > 0)
            return String(root.presetModel.lastError)
        return qsTr("The version operation failed")
    }

    function selectVersion(version) {
        if (root.isBuiltIn)
            return
        root.formError = ""
        const ok = root.presetModel.rollback(root.presetId, version)
        if (!ok) {
            root.formError = root.modelErrorText()
            return
        }
        root.reloadVersions()
        App.notify(qsTr("Preset restored to version %1").arg(version), "success")
        root.versionSelected(version)
    }

    function saveCurrentAsVersion() {
        if (root.isBuiltIn)
            return
        root.formError = ""
        const created = root.presetModel.createVersion(root.presetId)
        if (created === undefined || created === null || Number(created) <= 0) {
            root.formError = root.modelErrorText()
            return
        }
        root.reloadVersions()
        App.notify(qsTr("Saved current state as version %1").arg(Number(created)), "success")
        root.versionCreated(Number(created))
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

    function syncStateLabel() {
        if (root.syncState === "synced" || root.syncState === "cached")
            return qsTr("Synced")
        if (root.syncState === "local_changes")
            return qsTr("Local changes")
        return qsTr("Local only")
    }

    function versionSummary(entry) {
        if (entry === null || entry === undefined)
            return ""
        const name = entry.name !== undefined && entry.name !== null && String(entry.name).length > 0 ? String(entry.name) : ""
        const prompt = entry.prompt !== undefined && entry.prompt !== null ? String(entry.prompt) : ""
        if (name.length > 0 && prompt.length > 0)
            return name + " — " + (prompt.length > 80 ? prompt.slice(0, 80) + "…" : prompt)
        return name.length > 0 ? name : prompt
    }

    modal: true
    focus: true
    closePolicy: Popup.CloseOnEscape
    anchors.centerIn: Overlay.overlay ? Overlay.overlay : parent
    width: Math.min(Metrics.dialogWidthLarge, Math.max(280, root.dialogAvailableWidth - Metrics.spacing2xl))
    height: Math.min(root.maximumDialogHeight, root.naturalHeight)
    padding: Metrics.spacingXl
    title: qsTr("Version history")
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
        if (saveVersionButton.enabled)
            saveVersionButton.forceActiveFocus()
        else
            closeButton.forceActiveFocus()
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

        function onPresetUpdated(id) {
            if (String(id) === root.presetId)
                root.reloadVersions()
        }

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
        Accessible.name: qsTr("Version history")
        Accessible.description: root.presetId.length > 0 ? qsTr("Versions of %1").arg(root.presetName) : qsTr("No preset selected")
        Accessible.focusable: true
        implicitHeight: Math.min(formColumn.implicitHeight, Math.max(1, root.maximumDialogHeight - root.topPadding - root.bottomPadding))
        contentWidth: width
        contentHeight: formColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("Version history vertical scroll bar")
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
                    text: qsTr("Version history")
                    color: Colors.foreground
                    font: Theme.fontTitle
                    wrapMode: Text.WordWrap
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                IconButton {
                    id: closeButton

                    iconText: "×"
                    accessibleName: qsTr("Close")
                    onClicked: root.cancel()
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                Text {
                    Layout.fillWidth: true
                    text: root.presetName.length > 0 ? root.presetName : qsTr("No preset selected")
                    color: Colors.textCloud
                    font: Theme.fontBody
                    elide: Text.ElideRight
                }

                StatusPill {
                    status: root.syncState === "synced" || root.syncState === "cached" ? "connected" : root.syncState === "local_changes" ? "warning" : "idle"
                    text: root.syncStateLabel()
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.serverId.length === 0
                text: qsTr("Versions are stored locally on this device; the character API has no version support.")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
            }

            Text {
                Layout.fillWidth: true
                visible: root.isBuiltIn
                text: qsTr("Built-in presets are read-only, so versions cannot be created or restored.")
                color: Colors.warning
                font: Theme.fontBody
                wrapMode: Text.WordWrap
            }

            PrimaryButton {
                id: saveVersionButton

                text: qsTr("Save current as new version")
                enabled: !root.isBuiltIn && root.presetId.length > 0
                accessibleName: qsTr("Save current state as a new version")
                onClicked: root.saveCurrentAsVersion()
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.dividerHeight
                color: Colors.hairline
            }

            Repeater {
                model: root.versions

                delegate: RowLayout {
                    id: versionRow

                    required property var modelData
                    readonly property int versionNumber: Number(versionRow.modelData.version)
                    readonly property bool isCurrent: versionRow.versionNumber === root.currentVersion

                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd
                    Accessible.role: Accessible.Grouping
                    Accessible.name: versionRow.isCurrent ? qsTr("Version %1, current").arg(versionRow.versionNumber) : qsTr("Version %1").arg(versionRow.versionNumber)
                    Accessible.description: (versionRow.modelData.createdAt !== undefined && versionRow.modelData.createdAt !== null ? String(versionRow.modelData.createdAt) + "\n" : "") + root.versionSummary(versionRow.modelData)

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacing2xs

                        RowLayout {
                            spacing: Metrics.spacingSm

                            Text {
                                text: qsTr("Version %1").arg(versionRow.versionNumber)
                                color: Colors.foreground
                                font: Theme.fontStrong
                            }

                            Badge {
                                visible: versionRow.isCurrent
                                text: qsTr("Current")
                                variant: "secondary"
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: versionRow.modelData.createdAt !== undefined && versionRow.modelData.createdAt !== null ? String(versionRow.modelData.createdAt) : ""
                            color: Colors.mutedForeground
                            font: Theme.fontMonoSmall
                            elide: Text.ElideRight
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.versionSummary(versionRow.modelData)
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            wrapMode: Text.WordWrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }
                    }

                    SecondaryButton {
                        text: qsTr("Restore")
                        compact: true
                        enabled: !versionRow.isCurrent && !root.isBuiltIn
                        accessibleName: versionRow.isCurrent ? qsTr("Version %1 is current").arg(versionRow.versionNumber) : qsTr("Restore version %1").arg(versionRow.versionNumber)
                        onClicked: root.selectVersion(versionRow.versionNumber)
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.versions.length === 0
                text: qsTr("No versions recorded yet.")
                color: Colors.mutedForeground
                font: Theme.fontBody
                wrapMode: Text.WordWrap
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

                Item {
                    Layout.fillWidth: true
                }

                SecondaryButton {
                    text: qsTr("Close")
                    accessibleName: qsTr("Close")
                    onClicked: root.cancel()
                }
            }
        }
    }
}
