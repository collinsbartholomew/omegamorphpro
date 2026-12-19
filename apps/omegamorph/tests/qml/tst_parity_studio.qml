import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "ParityStudio"
    visible: true
    width: 1280
    height: 800

    Component { id: gridComp; PresetGrid {} }
    Component { id: tileComp; PresetTile {} }
    Component { id: sectionsComp; PresetFolderSections {} }
    Component { id: spyComp; SignalSpy {} }

    readonly property string compDir: "../../qml/components/"
    readonly property string studioDir: "../../qml/studio/"
    readonly property string pagesDir: "../../qml/pages/"

    function samplePresets() {
        return [
            { id: "builtin-lucy-clean", name: "Clean studio look", prompt: "Keep the framing smooth.", model: "lucy", modelFamily: "lucy", isBuiltIn: true, serverId: "", syncState: "local", localChanges: false, versions: [] },
            { id: "builtin-vton-denim", name: "Denim jacket swap", prompt: "Replace the upper garment.", model: "lucy-vton", modelFamily: "lucy-vton", isBuiltIn: true, serverId: "", syncState: "local", localChanges: false, versions: [] },
            { id: "user-local-preset", name: "Local test preset", prompt: "Local-only preset used to verify honest sync intent.", model: "lucy", modelFamily: "lucy", isBuiltIn: false, serverId: "", syncState: "local", localChanges: true, versions: [] },
            { id: "user-synced-preset", name: "Synced character preset", prompt: "Synced prompt.", model: "lucy", modelFamily: "lucy", isBuiltIn: false, serverId: "srv-123", syncState: "synced", serverPresent: true, localChanges: false, versions: [{ version: 1, createdAt: "2026-11-24T00:00:00Z", prompt: "Synced prompt." }], currentVersion: 1, versionCount: 1 }
        ]
    }

    readonly property var originalUserEntries: [
        { id: "user-local-preset", name: "Local test preset", prompt: "Local-only preset used to verify honest sync intent.", model: "lucy", modelFamily: "lucy", isBuiltIn: false, serverId: "", syncState: "local", localChanges: true, versions: [] },
        { id: "user-synced-preset", name: "Synced character preset", prompt: "Synced prompt.", model: "lucy", modelFamily: "lucy", isBuiltIn: false, serverId: "srv-123", syncState: "synced", serverPresent: true, localChanges: false, versions: [{ version: 1, createdAt: "2026-11-24T00:00:00Z", prompt: "Synced prompt." }], currentVersion: 1, versionCount: 1 }
    ]

    function init() {
        App.activeDialog = ""
        App.dialogData = null
        App.lastDialogData = null
        App.notifications = []
        App.mobileSidebarOpen = false
        App.windowWidth = 1280
        App.windowHeight = 800
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
        App.authenticated = true
        Presets.activeTab = "builtin"
        Presets.searchText = ""
        Presets.modelFilter = "all"
        Presets.folderFilter = "all"
        Presets.selectedPresetId = ""
        Presets.lastError = ""
        Presets.createdRequests = []
        Presets.updateRequests = []
        Presets.deleteRequests = []
        Presets.folders = []
        Presets.userEntries = root.originalUserEntries
        Presets.countChanged()
        Presets.libraryChanged()
    }

    function cleanup() {
        App.activeDialog = ""
        App.dialogData = null
        Presets.activeTab = "builtin"
        Presets.searchText = ""
        Presets.modelFilter = "all"
        Presets.folders = []
        Presets.userEntries = root.originalUserEntries
        Presets.countChanged()
        Presets.libraryChanged()
    }

    function make(comp, props) {
        const item = props === undefined ? createTemporaryObject(comp, root)
                                         : createTemporaryObject(comp, root, props)
        verify(item !== null, "component creation failed")
        return item
    }

    function load(source, props) {
        const component = Qt.createComponent(source)
        compare(component.status, Component.Ready, source + ": " + String(component.errorString()))
        if (component.status !== Component.Ready)
            return null
        const item = props === undefined ? component.createObject(root)
                                         : component.createObject(root, props)
        verify(item !== null, source + ": object creation failed")
        return item
    }

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    // ── PresetGrid ──
    function test_grid_geometry() {
        const grid = make(gridComp)
        compare(grid.minimumTileWidth, 220)
        compare(grid.maximumColumns, 3)
        compare(grid.spacing, 16)
        grid.width = 720
        compare(grid.columnCount, 3)
        grid.width = 500
        compare(grid.columnCount, 2)
        grid.width = 100
        compare(grid.columnCount, 1)
    }

    function test_grid_model_helpers() {
        const grid = make(gridComp)
        compare(grid.effectiveModel.length, 0)
        grid.presets = samplePresets()
        compare(grid.itemCount(), 4)
        compare(grid.entryId(grid.itemAt(0)), "builtin-lucy-clean")
        compare(grid.entryId(grid.itemAt(3)), "user-synced-preset")
        compare(grid.entryId(null), "")
        grid.model = null
        compare(grid.effectiveModel, grid.presets)
        compare(grid.modelLabel("all"), "ALL MODELS")
        compare(grid.modelLabel("lucy"), "LUCY")
        compare(grid.modelLabel("lucy-restyle"), "LUCY RESTYLE")
        compare(grid.modelLabel("lucy-vton"), "LUCY TRY-ON")
        compare(grid.modelLabel("custom"), "custom")
    }

    function test_grid_keyboard_and_activation() {
        const grid = make(gridComp)
        grid.presets = samplePresets()
        grid.width = 720
        const activatedSpy = make(spyComp, { target: grid, signalName: "presetActivated" })
        const openSpy = make(spyComp, { target: grid, signalName: "openRequested" })
        grid.activateEntry(grid.itemAt(0), 0)
        compare(activatedSpy.count, 1)
        compare(activatedSpy.signalArguments[0][0].id, "builtin-lucy-clean")
        compare(openSpy.count, 1)
        compare(openSpy.signalArguments[0][0], "builtin-lucy-clean")
        grid.navigateFrom(0, 1)
        compare(grid.currentIndex, 1)
        grid.focusIndex(3)
        compare(grid.currentIndex, 3)
        grid.focusIndex(-1)
        compare(grid.currentIndex, 3)
    }

    // ── PresetTile ──
    function test_tile_effective_fields() {
        const tile = make(tileComp)
        tile.preset = { id: "p1", name: "Cyber", shortPrompt: "neon", model: "lucy", visibility: "org", isBuiltIn: true }
        compare(tile.effectiveId, "p1")
        compare(tile.effectiveName, "Cyber")
        compare(tile.effectivePrompt, "neon")
        compare(tile.effectiveModel, "lucy")
        compare(tile.modelLabel, "LUCY")
        compare(tile.effectiveVisibility, "org")
        compare(tile.builtIn, true)
        tile.presetId = "override"
        compare(tile.effectiveId, "override")
        tile.preset = null
        tile.presetId = ""
        tile.presetName = ""
        compare(tile.effectiveName, "UNTITLED PRESET")
        compare(tile.effectiveVisibility, "private")
        compare(tile.builtIn, false)
    }

    function test_tile_click_signals() {
        const tile = make(tileComp)
        tile.preset = { id: "p9", name: "Nine" }
        const activatedSpy = make(spyComp, { target: tile, signalName: "activated" })
        const openSpy = make(spyComp, { target: tile, signalName: "openRequested" })
        const editSpy = make(spyComp, { target: tile, signalName: "editRequested" })
        const deleteSpy = make(spyComp, { target: tile, signalName: "deleteRequested" })
        click(tile)
        compare(activatedSpy.count, 1)
        compare(openSpy.count, 1)
        compare(openSpy.signalArguments[0][0], "p9")
        compare(editSpy.count, 0)
        compare(deleteSpy.count, 0)
    }

    function test_tile_accessible_names() {
        const tile = make(tileComp)
        tile.preset = { id: "p1", name: "Cyber", prompt: "a prompt", model: "lucy", isBuiltIn: false, visibility: "private" }
        waitForRendering(tile)
        verify(tile.Accessible.name.length > 0 && tile.Accessible.name.indexOf("Cyber") >= 0)
        verify(tile.Accessible.description.indexOf("a prompt") >= 0)
        compare(tile.Accessible.selectable, true)
        compare(tile.Accessible.selected, false)
    }

    // ── PresetFolderSections ──
    function test_sections_grouping() {
        const sections = make(sectionsComp)
        sections.folders = [{ id: "f1", name: "Favorites", modelFamily: "lucy" }, { id: "f2", name: "Empty" }]
        sections.presets = samplePresets()
        // file the local preset under Favorites so the folder section is non-empty
        sections.presets[2].folderId = "f1"
        sections.rebuildSections()
        const data = sections.sectionData
        const keys = data.map(function(s) { return s.key })
        var defaultFound = false
        for (let i = 0; i < keys.length; ++i) {
            if (keys[i] === "default")
                defaultFound = true
        }
        verify(defaultFound)
        verify(keys.indexOf("f1") >= 0)
        compare(keys.indexOf("f2"), -1)
        const general = data[keys.indexOf("default")]
        compare(general.name, "GENERAL")
        compare(general.items.length, 3)
        const fav = data[keys.indexOf("f1")]
        compare(fav.name, "Favorites")
        compare(fav.items.length, 1)
        compare(fav.items[0].id, "user-local-preset")
    }

    function test_sections_family_filter() {
        const sections = make(sectionsComp)
        sections.folders = [{ id: "f1", name: "Favorites", modelFamily: "lucy" }]
        sections.presets = samplePresets()
        // file two lucy-family presets under Favorites
        sections.presets[2].folderId = "f1"
        sections.presets[3].folderId = "f1"
        sections.family = "lucy"
        sections.rebuildSections()
        const data = sections.sectionData
        const keys = data.map(function(s) { return s.key })
        verify(keys.indexOf("default") >= 0)
        const general = data[keys.indexOf("default")]
        // lucy-vton denim must be excluded from the lucy family default section
        verify(general.items.every(function(it) { return it.modelFamily !== "lucy-vton" }))
        compare(general.items.length, 1)
        const fav = data[keys.indexOf("f1")]
        compare(fav.name, "Favorites")
        compare(fav.items.length, 2)
    }

    function test_sections_expansion() {
        const sections = make(sectionsComp)
        sections.presets = samplePresets()
        compare(sections.isExpanded("f1"), true)
        sections.toggleExpanded("f1")
        compare(sections.isExpanded("f1"), false)
        sections.toggleExpanded("f1")
        compare(sections.isExpanded("f1"), true)
    }

    // ── LibraryFilterBar ──
    function test_filter_bar_search_and_model() {
        const bar = load(studioDir + "LibraryFilterBar.qml")
        bar.availableModels = ["lucy", "lucy-restyle", "lucy-vton"]
        const searchEditedSpy = make(spyComp, { target: bar, signalName: "searchEdited" })
        const modelSelectedSpy = make(spyComp, { target: bar, signalName: "modelSelected" })
        const clearSpy = make(spyComp, { target: bar, signalName: "clearRequested" })
        bar.searchText = "denim"
        bar.searchEdited("denim")
        compare(searchEditedSpy.count, 1)
        compare(searchEditedSpy.signalArguments[0][0], "denim")
        bar.modelSelected("lucy-vton")
        compare(modelSelectedSpy.count, 1)
        compare(modelSelectedSpy.signalArguments[0][0], "lucy-vton")
        bar.clearRequested()
        compare(clearSpy.count, 1)
        compare(bar.searchText, "denim")
    }

    // ── LibraryFamilyFilter ──
    function test_family_filter_selection_and_keys() {
        const ff = load(studioDir + "LibraryFamilyFilter.qml")
        ff.families = ["all", "lucy", "lucy-restyle", "lucy-vton"]
        ff.currentFamily = "lucy"
        compare(ff.selectedIndex, 1)
        compare(ff.labelFor("all"), "ALL MODELS")
        compare(ff.labelFor("lucy"), "LUCY")
        compare(ff.labelFor("lucy-restyle"), "RESTYLE")
        compare(ff.labelFor("lucy-vton"), "TRY-ON")
        const activatedSpy = make(spyComp, { target: ff, signalName: "familySelected" })
        waitForRendering(ff)
        ff.activateFamily(2)
        compare(activatedSpy.count, 1)
        compare(activatedSpy.signalArguments[0][0], "lucy-restyle")
        // activateFamily emits familySelected; the page/shell owns currentFamily
        ff.currentFamily = "lucy-restyle"
        compare(ff.selectedIndex, 2)
        verify(ff.Accessible.name.indexOf("MODEL FAMILY") >= 0)
    }

    // ── LibraryStateView ──
    function test_state_view_states() {
        const empty = load(studioDir + "LibraryStateView.qml")
        empty.kind = "empty"
        empty.title = qsTr("NO CUSTOM PRESETS YET")
        empty.body = qsTr("CREATE A REUSABLE PROMPT OR REFERENCE PRESET.")
        empty.actionText = qsTr("CREATE A PRESET")
        compare(empty.Accessible.role, Accessible.Grouping)
        compare(empty.Accessible.name, qsTr("NO CUSTOM PRESETS YET"))

        const loading = load(studioDir + "LibraryStateView.qml")
        loading.kind = "loading"
        loading.title = qsTr("LOADING PRESET LIBRARY")
        compare(loading.title, qsTr("LOADING PRESET LIBRARY"))

        const error = load(studioDir + "LibraryStateView.qml")
        error.kind = "error"
        error.title = qsTr("PRESET LIBRARY UNAVAILABLE")
        error.body = qsTr("THE PRESET LIBRARY IS UNAVAILABLE.")
        error.actionText = qsTr("TRY AGAIN")
        compare(error.kind, "error")
    }

    // ── LibraryPreviewPane (no fake thumbnails) ──
    function test_preview_pane_sync_labels() {
        const pane = load(studioDir + "LibraryPreviewPane.qml")
        pane.preset = samplePresets()[3]
        pane.folderName = "General"
        pane.authenticated = true
        compare(pane.hasPreset, true)
        compare(pane.presetId, "user-synced-preset")
        compare(pane.builtIn, false)
        compare(pane.serverPresent, true)
        compare(pane.localChanges, false)
        compare(pane.syncLabel(), qsTr("SYNCED CHARACTER"))
        compare(pane.family, "lucy")
        compare(pane.familyLabel("lucy-vton"), qsTr("LUCY TRY-ON"))
        verify(pane.Accessible.name.indexOf("Synced character preset") >= 0)
    }

    function test_preview_pane_local_changes_and_missing() {
        const pane = load(studioDir + "LibraryPreviewPane.qml")
        pane.preset = { id: "x", name: "Changed", isBuiltIn: false, syncState: "local_changes", serverPresent: false, localChanges: true }
        compare(pane.syncLabel(), qsTr("LOCAL CHANGES"))

        const missing = load(studioDir + "LibraryPreviewPane.qml")
        missing.preset = { id: "x", name: "Missing", isBuiltIn: false, syncState: "missing", serverPresent: false, serverId: "" }
        compare(missing.syncLabel(), qsTr("MISSING ON SERVER"))

        const conflict = load(studioDir + "LibraryPreviewPane.qml")
        conflict.preset = { id: "x", name: "Conflict", isBuiltIn: false, syncState: "conflict", serverPresent: true, localChanges: true }
        compare(conflict.syncLabel(), qsTr("SYNC CONFLICT"))
    }

    function test_preview_pane_no_fake_thumbnail() {
        const pane = load(studioDir + "LibraryPreviewPane.qml")
        verify(pane.sampleSource === undefined)
        pane.preset = { id: "x", name: "No art", isBuiltIn: false, generatedThumbnailUrl: "", thumbnailUrl: "", imageUrl: "" }
        compare(pane.previewSource, "")
        compare(pane.comparisonSource, "")
    }

    // ── SavePresetDialog ──
    function test_save_dialog_validation_and_save() {
        const dlg = load(studioDir + "SavePresetDialog.qml", { presetModel: Presets })
        dlg.nameValue = "New preset"
        dlg.promptValue = "A prompt"
        dlg.modelValue = "lucy"
        compare(dlg.nameError(), "")
        compare(dlg.promptError(), "")
        compare(dlg.validForm(), true)
        const savedSpy = make(spyComp, { target: dlg, signalName: "saved" })
        const cancelledSpy = make(spyComp, { target: dlg, signalName: "cancelled" })
        dlg.save()
        compare(savedSpy.count, 1)
        compare(savedSpy.signalArguments[0][0].length > 0, true)
        compare(cancelledSpy.count, 0)
        compare(Presets.userCount, 3)
        verify(Presets.containsPreset(savedSpy.signalArguments[0][0]))
    }

    function test_save_dialog_empty_name_fails() {
        const dlg = load(studioDir + "SavePresetDialog.qml", { presetModel: Presets })
        dlg.nameValue = ""
        dlg.promptValue = "A prompt"
        dlg.modelValue = "lucy"
        compare(dlg.validForm(), false)
        compare(dlg.nameError(), qsTr("NAME IS REQUIRED"))
        const savedSpy = make(spyComp, { target: dlg, signalName: "saved" })
        dlg.save()
        compare(savedSpy.count, 0)
    }

    function test_save_dialog_load_context_forwards_data() {
        const dlg = load(studioDir + "SavePresetDialog.qml", { presetModel: Presets })
        dlg.loadContext({
            mode: "save-as",
            presetId: "",
            sourcePresetId: "builtin-lucy-clean",
            duplicateOf: "builtin-lucy-clean",
            name: "Clean studio look copy",
            prompt: "Keep the framing smooth.",
            model: "lucy",
            imageUrl: "",
            storageScope: "local",
            canSyncCharacter: true
        })
        compare(dlg.nameValue, "Clean studio look copy")
        compare(dlg.promptValue, "Keep the framing smooth.")
        compare(dlg.modelValue, "lucy")
    }

    // ── PresetEditorDialog ──
    function test_editor_create_mode() {
        const dlg = load(studioDir + "PresetEditorDialog.qml", { presetModel: Presets, mode: "create", presetId: "" })
        dlg.loadContext({ mode: "create", presetId: "", preset: { name: "Draft", prompt: "Draft prompt", modelFamily: "lucy", folderId: "", note: "", enhance: true, visibility: "private" } })
        compare(dlg.mode, "create")
        compare(dlg.nameValue, "Draft")
        compare(dlg.promptValue, "Draft prompt")
        compare(dlg.readOnly, false)
        compare(dlg.isBuiltIn, false)
        const savedSpy = make(spyComp, { target: dlg, signalName: "saved" })
        dlg.nameValue = "New"
        dlg.promptValue = "New prompt"
        dlg.modelValue = "lucy"
        dlg.save()
        compare(savedSpy.count, 1)
    }

    function test_editor_edit_mode_read_only_built_in() {
        const dlg = load(studioDir + "PresetEditorDialog.qml", { presetModel: Presets, mode: "edit", presetId: "builtin-lucy-clean" })
        dlg.loadContext({ mode: "edit", presetId: "builtin-lucy-clean", preset: samplePresets()[0], folderId: "", serverId: "", canSyncCharacter: true })
        compare(dlg.mode, "edit")
        compare(dlg.readOnly, true)
        compare(dlg.isBuiltIn, true)
        compare(dlg.nameValue, "Clean studio look")
        dlg.busySaving = false
        const beforeCount = Presets.userCount
        dlg.save()
        compare(Presets.userCount, beforeCount)
    }

    function test_editor_edit_mode_user_preset() {
        const dlg = load(studioDir + "PresetEditorDialog.qml", { presetModel: Presets, mode: "edit", presetId: "user-local-preset" })
        dlg.loadContext({ mode: "edit", presetId: "user-local-preset", preset: samplePresets()[2], folderId: "", serverId: "", canSyncCharacter: true })
        compare(dlg.readOnly, false)
        compare(dlg.isBuiltIn, false)
        compare(dlg.nameValue, "Local test preset")
        compare(dlg.syncState, "local")
        compare(dlg.serverSyncPossible, true)
        compare(dlg.serverSyncNeeded, true)
    }

    function test_editor_sync_with_server() {
        const dlg = load(studioDir + "PresetEditorDialog.qml", { presetModel: Presets, mode: "edit", presetId: "user-local-preset" })
        dlg.loadContext({ mode: "edit", presetId: "user-local-preset", preset: samplePresets()[2], folderId: "", serverId: "", canSyncCharacter: true })
        const createSpy = make(spyComp, { target: Presets, signalName: "characterCreateRequested" })
        dlg.syncWithServer()
        compare(createSpy.count, 1)
        compare(Presets.createRequests.length, 1)
        compare(Presets.createRequests[0].id, "user-local-preset")
    }

    function test_editor_signals() {
        const dlg = load(studioDir + "PresetEditorDialog.qml", { presetModel: Presets, mode: "edit", presetId: "user-local-preset" })
        dlg.loadContext({ mode: "edit", presetId: "user-local-preset", preset: samplePresets()[2], folderId: "", serverId: "", canSyncCharacter: true })
        const delSpy = make(spyComp, { target: dlg, signalName: "deleteRequested" })
        const verSpy = make(spyComp, { target: dlg, signalName: "versionHistoryRequested" })
        const cmpSpy = make(spyComp, { target: dlg, signalName: "compareRequested" })
        dlg.deleteRequested("user-local-preset")
        dlg.versionHistoryRequested("user-local-preset")
        dlg.compareRequested("user-local-preset")
        compare(delSpy.count, 1)
        compare(verSpy.count, 1)
        compare(cmpSpy.count, 1)
    }

    // ── PresetDeleteDialog ──
    function test_delete_dialog_confirm_local() {
        const dlg = load(studioDir + "PresetDeleteDialog.qml", { presetModel: Presets, presetId: "user-local-preset", preset: samplePresets()[2], serverId: "", canDeleteLocal: true, canRequestServerDelete: false })
        dlg.loadContext({ presetId: "user-local-preset", preset: samplePresets()[2], serverId: "", serverLinked: false, canRequestServerDelete: false, canDeleteLocal: true, storageScope: "local" })
        compare(dlg.serverLinked, false)
        compare(dlg.presetName, "Local test preset")
        const delSpy = make(spyComp, { target: dlg, signalName: "deleted" })
        const srvSpy = make(spyComp, { target: dlg, signalName: "serverDeleteRequested" })
        const cancelSpy = make(spyComp, { target: dlg, signalName: "cancelled" })
        dlg.confirmDelete()
        compare(delSpy.count, 1)
        compare(srvSpy.count, 0)
        compare(cancelSpy.count, 0)
        verify(Presets.containsPreset("user-local-preset") === false)
        compare(Presets.userCount, 1)
    }

    function test_delete_dialog_server_request() {
        const dlg = load(studioDir + "PresetDeleteDialog.qml", { presetModel: Presets, presetId: "user-synced-preset", preset: samplePresets()[3], serverId: "srv-123", canDeleteLocal: true, canRequestServerDelete: true })
        dlg.loadContext({ presetId: "user-synced-preset", preset: samplePresets()[3], serverId: "srv-123", serverLinked: true, canRequestServerDelete: true, canDeleteLocal: true, storageScope: "local" })
        compare(dlg.serverLinked, true)
        compare(dlg.requestServerChecked, true)
        const srvSpy = make(spyComp, { target: dlg, signalName: "serverDeleteRequested" })
        const delSpy = make(spyComp, { target: dlg, signalName: "deleted" })
        dlg.confirmDelete()
        compare(srvSpy.count, 1)
        compare(srvSpy.signalArguments[0][0], "user-synced-preset")
        compare(delSpy.count, 1)
    }

    function test_delete_dialog_built_in_refused() {
        const dlg = load(studioDir + "PresetDeleteDialog.qml", { presetModel: Presets, presetId: "builtin-lucy-clean", preset: samplePresets()[0], serverId: "", canDeleteLocal: true })
        dlg.loadContext({ presetId: "builtin-lucy-clean", preset: samplePresets()[0], serverId: "", serverLinked: false, canRequestServerDelete: false, canDeleteLocal: true, storageScope: "local" })
        compare(dlg.isBuiltIn, true)
        const delSpy = make(spyComp, { target: dlg, signalName: "deleted" })
        dlg.confirmDelete()
        compare(delSpy.count, 0)
    }

    // ── PresetVersionHistoryDialog ──
    function test_version_history_save_and_rollback() {
        const dlg = load(studioDir + "PresetVersionHistoryDialog.qml", { presetModel: Presets, presetId: "user-local-preset", preset: samplePresets()[2], versions: [] })
        dlg.loadContext({ mode: "history", presetId: "user-local-preset", preset: samplePresets()[2], versions: [], currentVersion: 1, canRollback: true, storageScope: "local" })
        compare(dlg.isBuiltIn, false)
        compare(dlg.currentVersion, 1)
        compare(dlg.versions.length, 0)
        const createSpy = make(spyComp, { target: dlg, signalName: "versionCreated" })
        dlg.saveCurrentAsVersion()
        compare(createSpy.count, 1)
        compare(createSpy.signalArguments[0][0], 1)
        compare(dlg.versions.length, 1)
        const rollbackSpy = make(spyComp, { target: dlg, signalName: "versionSelected" })
        dlg.selectVersion(1)
        compare(rollbackSpy.count, 1)
        compare(rollbackSpy.signalArguments[0][0], 1)
    }

    function test_version_history_built_in_read_only() {
        const dlg = load(studioDir + "PresetVersionHistoryDialog.qml", { presetModel: Presets, presetId: "builtin-lucy-clean", preset: samplePresets()[0], versions: [] })
        dlg.loadContext({ mode: "history", presetId: "builtin-lucy-clean", preset: samplePresets()[0], versions: [], currentVersion: 1, canRollback: true, storageScope: "local" })
        compare(dlg.isBuiltIn, true)
        const saveSpy = make(spyComp, { target: dlg, signalName: "versionCreated" })
        dlg.saveCurrentAsVersion()
        compare(saveSpy.count, 0)
        const selSpy = make(spyComp, { target: dlg, signalName: "versionSelected" })
        dlg.selectVersion(1)
        compare(selSpy.count, 0)
    }

    // ── PreviewComparison ──
    function test_comparison_load_context_and_accept() {
        const dlg = load(studioDir + "PreviewComparison.qml", { presetModel: Presets, presetId: "", beforeSource: "", afterSource: "" })
        dlg.loadContext({ presetId: "builtin-lucy-clean", preset: samplePresets()[0], afterImage: "file:///tmp/after.png", afterPrompt: "A prompt" })
        compare(dlg.presetId, "builtin-lucy-clean")
        compare(dlg.afterSource, "file:///tmp/after.png")
        compare(dlg.beforeText, "Keep the framing and smooth out background noise in the scene.")
        compare(dlg.afterText, "A prompt")
        const acceptedSpy = make(spyComp, { target: dlg, signalName: "imageAccepted" })
        const dismissedSpy = make(spyComp, { target: dlg, signalName: "dismissed" })
        dlg.acceptImage()
        compare(acceptedSpy.count, 1)
        compare(acceptedSpy.signalArguments[0][0], "file:///tmp/after.png")
    }

    function test_comparison_dismiss_and_empty() {
        const dlg = load(studioDir + "PreviewComparison.qml", { presetModel: Presets, presetId: "", beforeSource: "", afterSource: "" })
        dlg.loadContext({ presetId: "", preset: {} })
        compare(dlg.hasImages, false)
        compare(dlg.hasText, false)
        const dismissedSpy = make(spyComp, { target: dlg, signalName: "dismissed" })
        dlg.dismiss()
        compare(dismissedSpy.count, 1)
    }

    // ── LibraryFolderDialog (shell data forwarding) ──
    function test_folder_dialog_data_forwarding() {
        const dlg = load(studioDir + "LibraryFolderDialog.qml", { presetModel: Presets, mode: "create", folderId: "", initialName: "" })
        dlg.loadContext({ mode: "create", folderId: "", name: "", presetModel: Presets })
        compare(dlg.presetModel, Presets)
        compare(dlg.dialogId, "library-folder")
        compare(dlg.mode, "create")
        compare(dlg.folderId, "")
        compare(dlg.initialName, "")
    }

    function test_folder_dialog_delete() {
        const dlg = load(studioDir + "LibraryFolderDialog.qml", { presetModel: Presets, mode: "delete", folderId: "f1", initialName: "Old" })
        Presets.folders = [{ id: "f1", name: "Old" }]
        dlg.loadContext({ mode: "delete", folderId: "f1", name: "Old", presetModel: Presets })
        const succSpy = make(spyComp, { target: dlg, signalName: "succeeded" })
        dlg.submit()
        compare(Presets.folders.length, 0)
        compare(succSpy.count, 1)
    }

    function test_folder_dialog_rename_loads_context() {
        const dlg = load(studioDir + "LibraryFolderDialog.qml", { presetModel: Presets, mode: "rename", folderId: "f1", initialName: "Old" })
        Presets.folders = [{ id: "f1", name: "Old" }]
        dlg.loadContext({ mode: "rename", folderId: "f1", name: "Old", presetModel: Presets })
        compare(dlg.presetModel, Presets)
        compare(dlg.mode, "rename")
        compare(dlg.folderId, "f1")
        compare(dlg.initialName, "Old")
    }

    function test_folder_dialog_empty_name_error() {
        const dlg = load(studioDir + "LibraryFolderDialog.qml", { presetModel: Presets, mode: "create", folderId: "", initialName: "" })
        dlg.loadContext({ mode: "create", folderId: "", name: "", presetModel: Presets })
        dlg.submit()
        compare(dlg.errorText, qsTr("ENTER A FOLDER NAME."))
    }

    function test_folder_dialog_requires_preset_model() {
        const dlg = load(studioDir + "LibraryFolderDialog.qml", { presetModel: null, mode: "create", folderId: "", initialName: "" })
        dlg.submit()
        compare(dlg.errorText.length > 0, true)
    }

    // ── PresetLibraryPage tabs/search/filter/dialog forwarding ──
    function test_page_tabs_and_selection() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.syncTab()
        compare(page.activeTab, "builtin")
        page.selectTab("mine")
        compare(page.activeTab, "mine")
        compare(Presets.activeTab, "mine")
        page.selectTab("builtin")
        compare(page.activeTab, "builtin")
    }

    function test_page_search_and_filter() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.setSearch("denim")
        compare(Presets.searchText, "denim")
        page.setModelFilter("lucy-vton")
        compare(Presets.modelFilter, "lucy-vton")
        page.clearFilters()
        compare(Presets.searchText, "")
        compare(Presets.modelFilter, "all")
        compare(Presets.folderFilter, "all")
    }

    function test_page_ensure_selection() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        Presets.loaded = true
        page.syncTab()
        page.refreshSelectedPreset()
        page.ensureSelection()
        compare(page.selectedPresetId, "builtin-lucy-clean")
        verify(page.selectedPreset !== null)
        compare(page.selectedPreset.id, "builtin-lucy-clean")
    }

    function test_page_open_create_forwards_data() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.currentModelFilter = "lucy-vton"
        page.activeTab = "mine"
        page.openCreate()
        compare(App.activeDialog, "preset-editor")
        compare(App.dialogData.mode, "create")
        compare(App.dialogData.preset.modelFamily, "lucy-vton")
        compare(App.dialogData.preset.mode, "garment")
        App.closeDialog("preset-editor")
    }

    function test_page_open_editor_built_in_becomes_save_copy() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.openEditor("builtin-lucy-clean")
        compare(App.activeDialog, "save-preset")
        compare(App.dialogData.mode, "save-as")
        compare(App.dialogData.sourcePresetId, "builtin-lucy-clean")
        App.closeDialog("save-preset")
    }

    function test_page_open_editor_user_forwards_preset() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.openEditor("user-local-preset")
        compare(App.activeDialog, "preset-editor")
        compare(App.dialogData.mode, "edit")
        compare(App.dialogData.presetId, "user-local-preset")
        compare(App.dialogData.preset.id, "user-local-preset")
        App.closeDialog("preset-editor")
    }

    function test_page_open_version_history() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.openVersionHistory("user-synced-preset", false)
        compare(App.activeDialog, "preset-version-history")
        compare(App.dialogData.presetId, "user-synced-preset")
        compare(App.dialogData.currentVersion, 1)
        App.closeDialog("preset-version-history")
    }

    function test_page_open_comparison() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.openComparison("builtin-lucy-clean", "file:///tmp/after.png", "A prompt")
        compare(App.activeDialog, "preview-comparison")
        compare(App.dialogData.presetId, "builtin-lucy-clean")
        compare(App.dialogData.afterImage, "file:///tmp/after.png")
        App.closeDialog("preview-comparison")
    }

    function test_page_request_delete_forwards_data() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.requestDelete("user-synced-preset")
        compare(App.activeDialog, "preset-delete")
        compare(App.dialogData.presetId, "user-synced-preset")
        compare(App.dialogData.serverId, "srv-123")
        compare(App.dialogData.serverLinked, true)
        compare(App.dialogData.canRequestServerDelete, true)
        App.closeDialog("preset-delete")
    }

    function test_page_delete_built_in_refused() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.requestDelete("builtin-lucy-clean")
        compare(App.activeDialog, "")
    }

    function test_page_delete_and_restore_focus() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.requestDelete("user-local-preset")
        compare(App.activeDialog, "preset-delete")
        App.closeDialog("preset-delete")
        page.restorePresetDeleteFocus()
        compare(App.activeDialog, "")
    }

    function test_page_state_title_body() {
        const page = load(pagesDir + "PresetLibraryPage.qml", { presetModel: Presets, appController: App })
        page.busy = true
        compare(page.stateTitle(), qsTr("LOADING PRESET LIBRARY"))
        page.busy = false
        Presets.lastError = "boom"
        Presets.totalCount = 0
        compare(page.stateTitle(), qsTr("PRESET LIBRARY UNAVAILABLE"))
        Presets.lastError = ""
        Presets.totalCount = 2
        page.activeTab = "mine"
        page.setSearch("zzz")
        compare(page.stateTitle(), qsTr("NO PRESETS MATCH “zzz”"))
    }
}
