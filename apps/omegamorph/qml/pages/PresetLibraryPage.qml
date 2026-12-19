pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import "../studio" as Studio
import OmegaMorph

Controls.Page {
    id: root

    property var presetModel: Presets
    property var appController: App
    property bool busy: false
    property bool showPreview: true
    property string activeTab: "builtin"
    property string selectedPresetId: ""
    property var selectedPreset: null
    property Item presetDeleteReturnFocus: null
    property bool presetDeleteFocusPending: false

    readonly property bool windowCompact: App.windowWidth < Metrics.mobileBreakpoint
    readonly property bool windowNarrowLayout: App.windowWidth < Metrics.tabletBreakpoint
    readonly property int pagePadding: windowCompact ? Metrics.pagePaddingMobile : App.windowWidth >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide : Metrics.pagePadding
    readonly property int builtInCount: root.presetModel !== null && root.presetModel !== undefined ? Number(root.presetModel.builtInCount) : 0
    readonly property int userCount: root.presetModel !== null && root.presetModel !== undefined ? Number(root.presetModel.userCount) : 0
    readonly property int totalCount: root.presetModel !== null && root.presetModel !== undefined ? Number(root.presetModel.totalCount) : 0
    readonly property int resultCount: root.presetModel !== null && root.presetModel !== undefined ? Number(root.presetModel.count) : 0
    readonly property string currentSearch: root.presetModel !== null && root.presetModel !== undefined ? String(root.presetModel.searchText) : ""
    readonly property string currentModelFilter: root.presetModel !== null && root.presetModel !== undefined ? String(root.presetModel.modelFilter) : "all"
    readonly property string currentFolderFilter: root.presetModel !== null && root.presetModel !== undefined ? String(root.presetModel.folderFilter) : "all"
    readonly property string errorText: root.presetModel !== null && root.presetModel !== undefined ? String(root.presetModel.lastError) : qsTr("THE PRESET LIBRARY IS UNAVAILABLE.")
    readonly property bool loading: root.busy || root.presetModel === null || root.presetModel === undefined || root.presetModel.loaded !== true
    readonly property bool filtersActive: root.currentSearch.trim().length > 0 || root.currentModelFilter !== "all" || (root.currentFolderFilter !== "all" && root.currentFolderFilter.length > 0)
    readonly property bool authenticated: root.appController !== null && root.appController !== undefined && root.appController.authenticated !== undefined ? Boolean(root.appController.authenticated) : true
    readonly property var availableModels: root.presetModel !== null && root.presetModel !== undefined && root.presetModel.availableModels !== undefined ? root.presetModel.availableModels : ["lucy", "lucy-restyle", "lucy-vton"]
    readonly property var tabOptions: [
        { value: "all", label: qsTr("ALL PRESETS (%1)").arg(root.totalCount) },
        { value: "mine", label: qsTr("MY PRESETS (%1)").arg(root.userCount) }
    ]

    function notify(message, type) {
        const level = type || "info"
        if (root.appController !== null && root.appController !== undefined && typeof root.appController.notify === "function")
            root.appController.notify(message, level)
    }

    function openDialog(dialogId, data) {
        if (root.appController !== null && root.appController !== undefined && typeof root.appController.openDialog === "function")
            root.appController.openDialog(dialogId, data)
        else
            root.notify(qsTr("THE REQUESTED PRESET DIALOG IS UNAVAILABLE."), "error")
    }

    function field(entry, names, fallback) {
        if (entry === null || entry === undefined)
            return fallback
        for (var index = 0; index < names.length; ++index) {
            const value = entry[names[index]]
            if (value !== undefined && value !== null)
                return value
        }
        return fallback
    }

    function presetById(presetId) {
        if (root.presetModel === null || root.presetModel === undefined || String(presetId).length === 0)
            return null
        if (typeof root.presetModel.presetById === "function")
            return root.presetModel.presetById(String(presetId))
        if (root.presetModel.selectedPreset !== undefined && root.presetModel.selectedPreset !== null && String(root.presetModel.selectedPreset.id) === String(presetId))
            return root.presetModel.selectedPreset
        return null
    }

    function isBuiltIn(entry) {
        return Boolean(root.field(entry, ["isBuiltIn", "builtin"], false))
    }

    function hasPresetEntry(entry) {
        return entry !== null && entry !== undefined && String(root.field(entry, ["id", "presetId"], "")).length > 0
    }

    function syncTab() {
        if (root.presetModel === null || root.presetModel === undefined)
            return
        let tab = String(root.presetModel.activeTab)
        if (tab !== "all" && tab !== "builtin" && tab !== "mine") {
            tab = "all"
            root.presetModel.activeTab = tab
        }
        root.activeTab = tab
        root.ensureSelection()
    }

    function selectTab(tab) {
        if (root.presetModel === null || root.presetModel === undefined || (tab !== "all" && tab !== "builtin" && tab !== "mine"))
            return
        root.presetModel.activeTab = tab
        root.activeTab = tab
        root.ensureSelection()
    }

    function setSearch(text) {
        if (root.presetModel !== null && root.presetModel !== undefined)
            root.presetModel.searchText = String(text)
    }

    function setModelFilter(family) {
        if (root.presetModel !== null && root.presetModel !== undefined)
            root.presetModel.modelFilter = String(family)
    }

    function clearFilters() {
        if (root.presetModel === null || root.presetModel === undefined)
            return
        root.presetModel.searchText = ""
        root.presetModel.modelFilter = "all"
        root.presetModel.folderFilter = "all"
    }

    function refreshSelectedPreset() {
        if (root.presetModel === null || root.presetModel === undefined) {
            root.selectedPresetId = ""
            root.selectedPreset = null
            return
        }
        root.selectedPresetId = String(root.presetModel.selectedPresetId)
        root.selectedPreset = root.presetById(root.selectedPresetId)
    }

    function ensureSelection() {
        if (root.presetModel === null || root.presetModel === undefined || root.presetModel.loaded !== true)
            return
        if (root.resultCount <= 0) {
            root.presetModel.clearSelection()
            root.selectedPresetId = ""
            root.selectedPreset = null
            return
        }
        const selected = String(root.presetModel.selectedPresetId)
        if (selected.length > 0 && root.presetModel.indexOfId(selected) >= 0) {
            root.refreshSelectedPreset()
            return
        }
        const first = root.presetModel.get(0)
        const firstId = String(root.field(first, ["id", "presetId"], ""))
        if (firstId.length > 0)
            root.presetModel.selectPreset(firstId)
        root.refreshSelectedPreset()
    }

    function selectPreset(presetId) {
        if (root.presetModel === null || root.presetModel === undefined)
            return false
        const selected = root.presetModel.selectPreset(String(presetId))
        root.refreshSelectedPreset()
        return selected
    }

    function reloadLibrary() {
        if (root.presetModel === null || root.presetModel === undefined)
            return false
        root.busy = true
        const loaded = root.presetModel.load()
        root.busy = false
        root.syncTab()
        root.refreshSelectedPreset()
        root.ensureSelection()
        if (!loaded)
            root.notify(qsTr("THE LOCAL PRESET LIBRARY COULD NOT BE FULLY LOADED."), "error")
        return loaded
    }

    function openCreate() {
        const family = root.currentModelFilter === "all" ? "lucy" : root.currentModelFilter
        const folderId = root.activeTab !== "builtin" && root.currentFolderFilter !== "all" && root.currentFolderFilter !== "none" && root.currentFolderFilter !== "ungrouped" ? root.currentFolderFilter : ""
        const draft = {
            name: "",
            prompt: "",
            shortPrompt: "",
            modelFamily: family,
            mode: family === "lucy-vton" ? "garment" : "prompt",
            kind: "user",
            source: "user",
            folderId: folderId,
            note: "",
            visibility: "private",
            published: false,
            enhance: true,
            isBuiltIn: false,
            builtin: false,
            syncState: "local"
        }
        root.openDialog("preset-editor", {
            mode: "create",
            presetId: "",
            preset: draft,
            folderId: folderId,
            storageScope: "local",
            canSyncCharacter: true
        })
    }

    function openSaveCopy(presetId) {
        const source = root.presetById(presetId)
        if (!root.hasPresetEntry(source))
            return
        const sourceId = String(root.field(source, ["id", "presetId"], presetId))
        const copyName = qsTr("%1 COPY").arg(root.field(source, ["name"], qsTr("PRESET")))
        root.openDialog("save-preset", {
            mode: "save-as",
            presetId: "",
            sourcePresetId: sourceId,
            duplicateOf: sourceId,
            name: copyName,
            prompt: String(root.field(source, ["prompt"], "")),
            model: String(root.field(source, ["modelFamily", "model", "family"], "lucy")),
            imageUrl: String(root.field(source, ["imageUrl", "referenceImage", "image"], "")),
            storageScope: "local",
            canSyncCharacter: true
        })
    }

    function openEditor(presetId) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry))
            return
        if (root.isBuiltIn(entry)) {
            root.openSaveCopy(presetId)
            return
        }
        root.openDialog("preset-editor", {
            mode: "edit",
            presetId: String(presetId),
            preset: entry,
            folderId: String(root.field(entry, ["folderId"], "")),
            storageScope: "local",
            serverId: String(root.field(entry, ["serverId"], "")),
            canSyncCharacter: true
        })
    }

    function openVersionHistory(presetId, rollbackMode) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry) || root.isBuiltIn(entry))
            return
        const versions = typeof root.presetModel.versionsForPreset === "function" ? root.presetModel.versionsForPreset(String(presetId)) : root.field(entry, ["versions"], [])
        root.openDialog("preset-version-history", {
            mode: rollbackMode === true ? "rollback" : "history",
            presetId: String(presetId),
            preset: entry,
            versions: versions,
            currentVersion: Number(root.field(entry, ["currentVersion"], 1)),
            canRollback: true,
            storageScope: "local"
        })
    }

    function saveVersion(presetId) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry) || root.isBuiltIn(entry))
            return false
        const version = Number(root.presetModel.createVersion(String(presetId)))
        if (version <= 0) {
            root.notify(qsTr("THE LOCAL VERSION COULD NOT BE SAVED."), "error")
            return false
        }
        root.notify(qsTr("VERSION %1 SAVED ON THIS DEVICE. THE SERVER CHARACTER WAS NOT CHANGED.").arg(version), "success")
        return true
    }

    function rollbackPreset(presetId, version) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry) || root.isBuiltIn(entry) || Number(version) <= 0)
            return false
        if (!root.presetModel.rollback(String(presetId), Number(version))) {
            root.notify(qsTr("THE SELECTED LOCAL VERSION COULD NOT BE RESTORED."), "error")
            return false
        }
        root.notify(qsTr("VERSION %1 RESTORED ON THIS DEVICE. REVIEW AND SYNC CHARACTER CHANGES SEPARATELY.").arg(Number(version)), "success")
        return true
    }

    function togglePublished(presetId) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry) || root.isBuiltIn(entry))
            return false
        const publish = !Boolean(root.field(entry, ["published"], false))
        if (!root.presetModel.updatePreset(String(presetId), { published: publish })) {
            root.notify(qsTr("THE LOCAL PUBLISHING MARKER COULD NOT BE CHANGED."), "error")
            return false
        }
        root.notify(publish ? qsTr("PUBLISHED LOCALLY. THIS DOES NOT SHARE THE PRESET OR CHANGE SERVER VISIBILITY.") : qsTr("REMOVED THE LOCAL PUBLISHING MARKER. NO SERVER STATE WAS CHANGED."), "success")
        return true
    }

    function hasLocalReference(entry) {
        const image = String(root.field(entry, ["imageUrl", "referenceImage"], ""))
        const normalized = image.toLowerCase()
        return image.length > 0 && normalized.indexOf("https://") !== 0 && normalized.indexOf("http://127.0.0.1") !== 0 && normalized.indexOf("http://localhost") !== 0 && normalized.indexOf("http://" + "[::1]") !== 0
    }

    function openAuthentication() {
        if (root.appController !== null && root.appController !== undefined && typeof root.appController.openAuth === "function")
            root.appController.openAuth()
        else if (root.appController !== null && root.appController !== undefined && typeof root.appController.navigateTo === "function")
            root.appController.navigateTo("/auth")
    }

    function syncCharacter(presetId) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry) || root.isBuiltIn(entry))
            return false
        if (!root.authenticated) {
            root.notify(qsTr("SIGN IN TO CREATE OR UPDATE A SERVER CHARACTER. LOCAL PRESETS REMAIN AVAILABLE."), "info")
            root.openAuthentication()
            return false
        }
        if (String(root.field(entry, ["prompt"], "")).trim().length === 0) {
            root.notify(qsTr("SERVER CHARACTERS REQUIRE A PROMPT. EDIT THE PRESET BEFORE SYNCHRONIZING."), "error")
            return false
        }
        const serverId = String(root.field(entry, ["serverId"], ""))
        const localChanges = Boolean(root.field(entry, ["localChanges"], false))
        const serverPresent = Boolean(root.field(entry, ["serverPresent"], false))
        if (serverId.length > 0 && !localChanges) {
            if (serverPresent) {
                root.notify(qsTr("THERE ARE NO LOCAL CHARACTER CHANGES TO SYNCHRONIZE."), "info")
                return true
            }
            root.notify(qsTr("THE LINKED CHARACTER IS NOT CONFIRMED ON THE SERVER, AND THERE ARE NO CHANGED FIELDS TO SEND. EDIT THE PRESET OR RECONCILE SERVER CHARACTERS BEFORE RETRYING."), "info")
            return false
        }
        if (!root.presetModel.requestServerSync(String(presetId))) {
            root.notify(qsTr("THE CHARACTER COULD NOT BE QUEUED FOR SYNCHRONIZATION. CHECK ITS NAME, PROMPT, AND REMOTE IMAGE URL."), "error")
            return false
        }
        let message = serverId.length > 0 ? qsTr("SERVER CHARACTER UPDATE REQUESTED. WAIT FOR THE SERVER RESPONSE BEFORE TREATING IT AS SYNCED.") : qsTr("SERVER CHARACTER CREATION REQUESTED. WAIT FOR THE SERVER RESPONSE BEFORE TREATING IT AS SYNCED.")
        if (root.hasLocalReference(entry))
            message += " " + qsTr("LOCAL IMAGE FILES ARE NOT UPLOADED BY THIS OPERATION.")
        root.notify(message, "info")
        return true
    }

    function requestDelete(presetId) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry) || root.isBuiltIn(entry))
            return
        presetDeleteReturnFocus = root.Window.window ? root.Window.window.activeFocusItem : null
        presetDeleteFocusPending = true
        const serverId = String(root.field(entry, ["serverId"], ""))
        root.openDialog("preset-delete", {
            presetId: String(presetId),
            preset: entry,
            serverId: serverId,
            serverLinked: serverId.length > 0,
            serverPresent: Boolean(root.field(entry, ["serverPresent"], false)),
            canRequestServerDelete: serverId.length > 0,
            canDeleteLocal: true,
            storageScope: "local"
        })
    }

    function deleteLocalPreset(presetId) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry) || root.isBuiltIn(entry))
            return false
        const hadServerCharacter = String(root.field(entry, ["serverId"], "")).length > 0
        if (!root.presetModel.removePreset(String(presetId))) {
            root.notify(qsTr("THE PRESET COULD NOT BE DELETED FROM THIS DEVICE."), "error")
            return false
        }
        root.notify(hadServerCharacter ? qsTr("DELETED FROM THIS DEVICE. THE SERVER CHARACTER WAS NOT DELETED.") : qsTr("PRESET DELETED FROM THIS DEVICE."), "success")
        root.refreshSelectedPreset()
        root.ensureSelection()
        root.restoreLibraryFocus(null)
        return true
    }

    function requestServerCharacterDelete(presetId) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry) || root.isBuiltIn(entry))
            return false
        if (!root.authenticated) {
            root.notify(qsTr("SIGN IN TO DELETE A SERVER CHARACTER."), "info")
            root.openAuthentication()
            return false
        }
        if (!root.presetModel.requestServerDelete(String(presetId))) {
            root.notify(qsTr("NO LINKED SERVER CHARACTER DELETION COULD BE REQUESTED."), "error")
            return false
        }
        root.notify(qsTr("SERVER CHARACTER DELETION REQUESTED. THE LOCAL PRESET REMAINS UNTIL A SEPARATE LOCAL DELETE OR CONFIRMED RECONCILIATION."), "info")
        return true
    }

    function openComparison(presetId, afterImage, afterPrompt) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry))
            return false
        const data = { presetId: String(presetId) }
        if (afterImage !== undefined && afterImage !== null && String(afterImage).length > 0)
            data.afterImage = String(afterImage)
        if (afterPrompt !== undefined && afterPrompt !== null && String(afterPrompt).length > 0)
            data.afterPrompt = String(afterPrompt)
        root.openDialog("preview-comparison", data)
        return true
    }

    function useInPlayground(presetId) {
        const entry = root.presetById(presetId)
        if (!root.hasPresetEntry(entry))
            return
        root.selectPreset(presetId)
        const family = String(root.field(entry, ["modelFamily", "model", "family"], "lucy"))
        if (root.appController !== null && root.appController !== undefined && typeof root.appController.openModel === "function")
            root.appController.openModel(family)
        else if (root.appController !== null && root.appController !== undefined && typeof root.appController.navigateTo === "function")
            root.appController.navigateTo("/models/" + family)
    }

    function folderNameFor(entry) {
        const folderId = String(root.field(entry, ["folderId"], ""))
        if (folderId.length === 0 || root.presetModel === null || root.presetModel === undefined)
            return ""
        const folders = root.presetModel.folders || []
        for (var index = 0; index < folders.length; ++index) {
            if (String(folders[index].id) === folderId)
                return String(folders[index].name)
        }
        return ""
    }

    function stateTitle() {
        if (root.loading)
            return qsTr("LOADING PRESET LIBRARY")
        if (root.errorText.length > 0 && root.totalCount === 0)
            return qsTr("PRESET LIBRARY UNAVAILABLE")
        if (root.currentSearch.trim().length > 0)
            return qsTr("NO PRESETS MATCH “%1”").arg(root.currentSearch.trim())
        if (root.filtersActive)
            return qsTr("NO PRESETS IN THIS FILTERED VIEW")
        return root.activeTab === "mine" ? qsTr("NO CUSTOM PRESETS YET") : root.activeTab === "all" ? qsTr("NO PRESETS YET") : qsTr("NO BUILT-IN PRESETS AVAILABLE")
    }

    function stateBody() {
        if (root.loading)
            return qsTr("LOADING THE BUNDLED LIBRARY AND PRESETS STORED ON THIS DEVICE.")
        if (root.errorText.length > 0 && root.totalCount === 0)
            return root.errorText
        if (root.filtersActive)
            return qsTr("TRY ANOTHER SEARCH OR MODEL FAMILY, OR CLEAR THE FILTERS TO SEE THE FULL TAB.")
        if (root.activeTab === "mine")
            return qsTr("CREATE A REUSABLE PROMPT OR REFERENCE PRESET, OR SAVE THE PROMPT FROM ANY BUILT-IN AS A NEW LOCAL PRESET.")
        return qsTr("RELOAD THE LOCAL LIBRARY TO RESTORE THE BUNDLED PRESETS.")
    }

    function stateActionText() {
        if (root.loading)
            return ""
        if (root.errorText.length > 0 && root.totalCount === 0)
            return qsTr("TRY AGAIN")
        if (root.filtersActive)
            return qsTr("CLEAR FILTERS")
        return root.activeTab === "mine" ? qsTr("CREATE A PRESET") : qsTr("RELOAD LIBRARY")
    }

    function runStateAction() {
        if (root.errorText.length > 0 && root.totalCount === 0) {
            root.reloadLibrary()
            return
        }
        if (root.filtersActive) {
            root.clearFilters()
            return
        }
        if (root.activeTab === "mine")
            root.openCreate()
        else
            root.reloadLibrary()
    }

    padding: 0
    background: Rectangle {
        color: Colors.background
    }

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("PRESET STUDIO LIBRARY")
    Accessible.description: qsTr("BUILD AND MANAGE REUSABLE LOCAL PROMPTS, CHARACTERS, STYLES, AND GARMENT REFERENCES")
    Accessible.focusable: false

    function focusPage() {
        pageHeading.forceActiveFocus(Qt.OtherFocusReason)
    }

    function restoreLibraryFocus(item) {
        Qt.callLater(function() {
            if (!root.Window.window || App.activeDialog !== undefined && App.activeDialog.length > 0)
                return
            if (item && item.visible && item.enabled && item.Window.window)
                item.forceActiveFocus(Qt.OtherFocusReason)
            else
                newPresetButton.forceActiveFocus(Qt.OtherFocusReason)
        })
    }

    function restorePresetDeleteFocus() {
        if (!presetDeleteFocusPending)
            return
        const item = presetDeleteReturnFocus
        presetDeleteReturnFocus = null
        presetDeleteFocusPending = false
        root.restoreLibraryFocus(item)
    }

    function presentFolderDialog(mode, folderId, folderName) {
        root.openDialog("library-folder", {
            mode: mode,
            folderId: String(folderId || ""),
            name: String(folderName || ""),
            presetModel: root.presetModel
        })
    }

    Component.onCompleted: {
        root.syncTab()
        root.refreshSelectedPreset()
        root.ensureSelection()
    }
    onPresetModelChanged: {
        root.syncTab()
        root.refreshSelectedPreset()
        root.ensureSelection()
    }

    Connections {
        target: root.presetModel

        function onActiveTabChanged() {
            root.syncTab()
        }

        function onCountChanged() {
            root.ensureSelection()
        }

        function onLibraryChanged() {
            root.refreshSelectedPreset()
        }

        function onSelectedPresetChanged() {
            root.refreshSelectedPreset()
        }

        function onLoadedChanged() {
            root.ensureSelection()
        }
    }

    Connections {
        target: root.appController

        function onDialogClosed(dialogId) {
            if (dialogId === "preset-delete")
                root.restorePresetDeleteFocus()
        }
    }

    Flickable {
        id: flickable

        anchors.fill: flickable.parent
        contentWidth: flickable.width
        contentHeight: contentColumn.y + contentColumn.implicitHeight + root.pagePadding
        interactive: flickable.contentHeight > flickable.height
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        Controls.ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("PRESET LIBRARY VERTICAL SCROLL BAR")
        }

        ColumnLayout {
            id: contentColumn

            x: Math.max(root.pagePadding, (flickable.width - width) / 2)
            y: root.pagePadding
            width: Math.max(0, Math.min(Metrics.contentMaxWidth, flickable.width - 2 * root.pagePadding - (root.windowCompact ? Metrics.scrollBarSize + Metrics.spacingSm : 0)))
            spacing: Metrics.spacingXl

            GridLayout {
                Layout.fillWidth: true
                columns: root.windowCompact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingMd

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingXs

                    Text {
                        id: pageHeading

                        Layout.fillWidth: true
                        activeFocusOnTab: false
                        text: qsTr("PRESET STUDIO")
                        color: Colors.foreground
                        font: root.windowCompact ? Theme.fontHeading : Theme.fontHeadline
                        wrapMode: Text.WordWrap
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                        Accessible.focusable: true
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("SAVE THE PROMPTS AND REFERENCE IMAGES YOU KEEP REUSING, SHARE THEM WITH YOUR TEAM, AND ROLL BACK TO ANY EARLIER VERSION. START FROM SCRATCH, OR BUILD ON A DECART PRESET, THEN TRY ANY PRESET IN THE MODEL PLAYGROUND.")
                        color: Colors.mutedForeground
                        font: Theme.fontBodyLarge
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                PrimaryButton {
                    id: newPresetButton

                    Layout.alignment: parent.columns === 1 ? Qt.AlignLeft : Qt.AlignRight | Qt.AlignBottom
                    Layout.fillWidth: root.windowCompact
                    Layout.maximumWidth: parent.width
                    Layout.preferredHeight: Metrics.minimumTouchTarget
                    text: qsTr("CREATE PRESET")
                    iconText: "+"
                    Accessible.name: qsTr("CREATE A NEW LOCAL PRESET")
                    accessibleDescription: qsTr("CREATE A REUSABLE PRESET STORED ON THIS DEVICE")
                    onClicked: root.openCreate()
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingLg

                SegmentedControl {
                    Layout.fillWidth: true
                    Layout.maximumWidth: Metrics.contentWidthNarrow
                    model: root.tabOptions
                    currentValue: root.activeTab
                    equalWidths: true
                    variant: "toggle"
                    accessibleName: qsTr("PRESET LIBRARY TABS")
                    onActivated: function(value) {
                        root.selectTab(String(value))
                    }
                }

                Studio.LibraryFilterBar {
                    Layout.fillWidth: true
                    searchText: root.currentSearch
                    modelFilter: root.currentModelFilter
                    availableModels: root.availableModels
                    onSearchEdited: function(text) {
                        root.setSearch(text)
                    }
                    onModelSelected: function(family) {
                        root.setModelFilter(family)
                    }
                    onClearRequested: root.clearFilters()
                }

                GridLayout {
                    Layout.fillWidth: true
                    columns: root.windowCompact ? 1 : 2
                    columnSpacing: Metrics.spacingSm
                    rowSpacing: Metrics.spacing2xs

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("%1 SHOWN").arg(root.resultCount)
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.name: qsTr("%1 PRESETS SHOWN").arg(root.resultCount)
                    }

                    Text {
                        Layout.fillWidth: root.windowCompact
                        Layout.alignment: root.windowCompact ? Qt.AlignLeft : Qt.AlignRight
                        text: root.activeTab === "builtin" ? qsTr("BUNDLED WITH THE APP") : root.activeTab === "mine" ? qsTr("STORED ON THIS DEVICE") : qsTr("BUILT-IN AND LOCAL PRESETS")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        horizontalAlignment: root.windowCompact ? Text.AlignLeft : Text.AlignRight
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }
            }

            Studio.LibraryStateView {
                Layout.fillWidth: true
                visible: root.errorText.length > 0 && root.totalCount > 0
                kind: "error"
                title: qsTr("SOME LOCAL PRESET DATA NEEDS ATTENTION")
                body: qsTr("%1 BUILT-IN AND AVAILABLE LOCAL PRESETS REMAIN USABLE.").arg(root.errorText)
                actionText: qsTr("RELOAD LOCAL LIBRARY")
                onAction: root.reloadLibrary()
            }

            GridLayout {
                id: libraryBody

                Layout.fillWidth: true
                columns: root.windowNarrowLayout || !root.showPreview ? 1 : 2
                columnSpacing: Metrics.spacingXl
                rowSpacing: Metrics.spacingXl

                ColumnLayout {
                    id: browserColumn

                    Layout.fillWidth: true
                    Layout.preferredHeight: implicitHeight
                    spacing: Metrics.spacingLg

                    PresetFolderSections {
                        id: presetFolderSections

                        Layout.fillWidth: true
                        Layout.preferredHeight: implicitHeight
                        visible: !root.loading && root.resultCount > 0
                        model: root.presetModel
                        folders: root.presetModel !== null && root.presetModel !== undefined ? root.presetModel.folders : []
                        family: root.currentModelFilter
                        selectedPresetId: root.selectedPresetId
                        readOnly: root.activeTab === "builtin"
                        showFolderActions: root.activeTab !== "builtin"
                        hideEmptyFolders: true
                        collapsible: true
                        onOpenRequested: function(presetId) {
                            root.selectPreset(presetId)
                        }
                        onEditRequested: function(presetId) {
                            root.openEditor(presetId)
                        }
                        onTestRequested: function(presetId) {
                            root.useInPlayground(presetId)
                        }
                        onDeleteRequested: function(presetId) {
                            root.requestDelete(presetId)
                        }
                        onCreateFolderRequested: root.presentFolderDialog("create", "", "")
                        onRenameFolderRequested: function(folderId, folderName) {
                            root.presentFolderDialog("rename", folderId, folderName)
                        }
                        onDeleteFolderRequested: function(folderId, folderName) {
                            root.presentFolderDialog("delete", folderId, folderName)
                        }
                    }

                    Studio.LibraryStateView {
                        Layout.fillWidth: true
                        visible: root.loading || (root.resultCount === 0 && !presetFolderSections.hasSections)
                        kind: root.loading ? "loading" : root.errorText.length > 0 && root.totalCount === 0 ? "error" : "empty"
                        title: root.stateTitle()
                        body: root.stateBody()
                        actionText: root.stateActionText()
                        secondaryActionText: !root.loading && root.filtersActive && root.activeTab === "mine" ? qsTr("CREATE A PRESET") : ""
                        onAction: root.runStateAction()
                        onSecondaryAction: root.openCreate()
                    }
                }

                Studio.LibraryPreviewPane {
                    Layout.fillWidth: root.windowNarrowLayout
                    Layout.preferredWidth: root.windowNarrowLayout ? -1 : Metrics.drawerWidth
                    Layout.alignment: Qt.AlignTop
                    visible: root.showPreview
                    preset: root.selectedPreset
                    folderName: root.folderNameFor(root.selectedPreset)
                    authenticated: root.authenticated
                    busy: root.busy
                    onEditRequested: function(presetId) {
                        root.openEditor(presetId)
                    }
                    onSaveCopyRequested: function(presetId) {
                        root.openSaveCopy(presetId)
                    }
                    onSaveVersionRequested: function(presetId) {
                        root.saveVersion(presetId)
                    }
                    onHistoryRequested: function(presetId) {
                        root.openVersionHistory(presetId, false)
                    }
                    onRollbackRequested: function(presetId) {
                        root.openVersionHistory(presetId, true)
                    }
                    onPublishRequested: function(presetId) {
                        root.togglePublished(presetId)
                    }
                    onSyncRequested: function(presetId) {
                        root.syncCharacter(presetId)
                    }
                    onDeleteRequested: function(presetId) {
                        root.requestDelete(presetId)
                    }
                    onPlaygroundRequested: function(presetId) {
                        root.useInPlayground(presetId)
                    }
                    onCompareRequested: function(presetId) {
                        root.openComparison(presetId)
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: contractColumn.implicitHeight + Metrics.spacingLg * 2
                color: Colors.card
                border.width: Metrics.borderWidth
                border.color: Colors.border
                radius: Metrics.radiusBase

                ColumnLayout {
                    id: contractColumn

                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Metrics.spacingLg
                    spacing: Metrics.spacingXs

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("LOCAL LIBRARY AND SERVER CHARACTERS")
                        color: Colors.foreground
                        font: Theme.fontTitle
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("CREATE, EDIT, FOLDERS, VERSIONS, ROLLBACK, NOTES, THUMBNAILS, AND PUBLISHING MARKERS ARE PERSISTED LOCALLY. SERVER SYNCHRONIZATION USES ONLY THE EXISTING CHARACTER CONTRACTS AND IS CONFIRMED ONLY BY A SERVER RESPONSE. LOCAL PUBLISHING NEVER CREATES ORGANIZATION OR PUBLIC SHARING.")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        lineHeight: Theme.leadingNormal
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }
            }
        }
    }
}
