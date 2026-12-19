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
        return qsTr("THE VERSION OPERATION FAILED")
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
        App.notify(qsTr("PRESET RESTORED TO VERSION %1").arg(version), "success")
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
        App.notify(qsTr("SAVED CURRENT STATE AS VERSION %1").arg(Number(created)), "success")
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
            return qsTr("SYNCED")
        if (root.syncState === "local_changes")
            return qsTr("LOCAL CHANGES")
        return qsTr("LOCAL ONLY")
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
    title: qsTr("VERSION HISTORY")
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
        Accessible.name: qsTr("VERSION HISTORY")
        Accessible.description: root.presetId.length > 0 ? qsTr("VERSIONS OF %1").arg(root.presetName) : qsTr("NO PRESET SELECTED")
        Accessible.focusable: true
        implicitHeight: Math.min(formColumn.implicitHeight, Math.max(1, root.maximumDialogHeight - root.topPadding - root.bottomPadding))
        contentWidth: width
        contentHeight: formColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("VERSION HISTORY VERTICAL SCROLL BAR")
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
                    text: qsTr("VERSION HISTORY")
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
                    accessibleName: qsTr("CLOSE")
                    onClicked: root.cancel()
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                Text {
                    Layout.fillWidth: true
                    text: root.presetName.length > 0 ? root.presetName : qsTr("NO PRESET SELECTED")
                    color: Colors.textCloud
                    font: Theme.fontBody
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                }

                StatusPill {
                    status: root.syncState === "synced" || root.syncState === "cached" ? "connected" : root.syncState === "local_changes" ? "warning" : "idle"
                    text: root.syncStateLabel()
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.serverId.length === 0
                text: qsTr("VERSIONS ARE STORED LOCALLY ON THIS DEVICE; THE CHARACTER API HAS NO VERSION SUPPORT.")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            Text {
                Layout.fillWidth: true
                visible: root.isBuiltIn
                text: qsTr("BUILT-IN PRESETS ARE READ-ONLY, SO VERSIONS CANNOT BE CREATED OR RESTORED.")
                color: Colors.warning
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            PrimaryButton {
                id: saveVersionButton

                text: qsTr("SAVE CURRENT AS NEW VERSION")
                enabled: !root.isBuiltIn && root.presetId.length > 0
                accessibleName: qsTr("SAVE CURRENT STATE AS A NEW VERSION")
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
                    Accessible.name: versionRow.isCurrent ? qsTr("VERSION %1, CURRENT").arg(versionRow.versionNumber) : qsTr("VERSION %1").arg(versionRow.versionNumber)
                    Accessible.description: (versionRow.modelData.createdAt !== undefined && versionRow.modelData.createdAt !== null ? String(versionRow.modelData.createdAt) + "\n" : "") + root.versionSummary(versionRow.modelData)

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacing2xs

                        RowLayout {
                            spacing: Metrics.spacingSm

                            Text {
                                text: qsTr("VERSION %1").arg(versionRow.versionNumber)
                                color: Colors.foreground
                                font: Theme.fontStrong
                                textFormat: Text.PlainText
                            }

                            Badge {
                                visible: versionRow.isCurrent
                                text: qsTr("CURRENT")
                                variant: "secondary"
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: versionRow.modelData.createdAt !== undefined && versionRow.modelData.createdAt !== null ? String(versionRow.modelData.createdAt) : ""
                            color: Colors.mutedForeground
                            font: Theme.fontMonoSmall
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.versionSummary(versionRow.modelData)
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            wrapMode: Text.WordWrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                        }
                    }

                    SecondaryButton {
                        text: qsTr("RESTORE")
                        compact: true
                        enabled: !versionRow.isCurrent && !root.isBuiltIn
                        accessibleName: versionRow.isCurrent ? qsTr("VERSION %1 IS CURRENT").arg(versionRow.versionNumber) : qsTr("RESTORE VERSION %1").arg(versionRow.versionNumber)
                        onClicked: root.selectVersion(versionRow.versionNumber)
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.versions.length === 0
                text: qsTr("NO VERSIONS RECORDED YET.")
                color: Colors.mutedForeground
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
                    text: qsTr("CLOSE")
                    accessibleName: qsTr("CLOSE")
                    onClicked: root.cancel()
                }
            }
        }
    }
}
