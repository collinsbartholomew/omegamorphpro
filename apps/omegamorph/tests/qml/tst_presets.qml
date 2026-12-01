import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "PresetGrids"
    visible: true

    Component { id: gridComp; PresetGrid {} }
    Component { id: tileComp; PresetTile {} }
    Component { id: sectionsComp; PresetFolderSections {} }
    Component { id: spyComp; SignalSpy {} }

    function samplePresets() {
        return [
            { id: "restyle-01", name: "Cyber", prompt: "cyberpunk", model: "lucy-restyle" },
            { id: "short-01", name: "Noir", prompt: "film noir", model: "lucy", folderId: "f1" },
            { presetId: "char-01", label: "Knight", modelFamily: "lucy", isBuiltIn: true }
        ]
    }

    function test_grid_geometry_full() {
        const grid = createTemporaryObject(gridComp, root)
        compare(grid.minimumTileWidth, 220)
        compare(grid.maximumColumns, 3)
        compare(grid.spacing, 16)
        grid.width = 720
        compare(grid.columnCount, 3)
        compare(grid.tileWidth, 229)
        compare(grid.tileHeight, Math.ceil(229 * 9 / 16) + 20 + 12 + 48)
        grid.width = 500
        compare(grid.columnCount, 2)
        compare(grid.tileWidth, Math.floor((500 - 16) / 2))
        grid.width = 100
        compare(grid.columnCount, 1)
    }

    function test_grid_geometry_compact() {
        const grid = createTemporaryObject(gridComp, root)
        grid.compact = true
        compare(grid.minimumTileWidth, 92)
        compare(grid.maximumColumns, 4)
        compare(grid.spacing, 12)
        grid.width = 360
        compare(grid.columnCount, 3)
        compare(grid.tileWidth, 112)
        compare(grid.tileHeight, Math.ceil(112) + 20 + 12 + 30)
        grid.width = 200
        compare(grid.columnCount, 2)
        grid.width = 180
        compare(grid.columnCount, 1)
    }

    function test_grid_model_helpers() {
        const grid = createTemporaryObject(gridComp, root)
        compare(grid.effectiveModel.length, 0)
        grid.presets = samplePresets()
        compare(grid.itemCount(), 3)
        compare(grid.entryId(grid.itemAt(0)), "restyle-01")
        compare(grid.entryId(grid.itemAt(2)), "char-01")
        compare(grid.entryId(null), "")
        grid.model = null
        compare(grid.effectiveModel, grid.presets)
        verify(grid.itemAt(9) === null || grid.itemAt(9) === undefined)
    }

    function test_grid_model_options_and_labels() {
        const grid = createTemporaryObject(gridComp, root)
        compare(grid.modelOptions, ["all", "lucy", "lucy-restyle", "lucy-vton"])
        compare(grid.modelLabel("all"), "All models")
        compare(grid.modelLabel("lucy"), "Lucy")
        compare(grid.modelLabel("lucy-restyle"), "Lucy Restyle")
        compare(grid.modelLabel("lucy-vton"), "Lucy Try-On")
        compare(grid.modelLabel("custom"), "custom")
        grid.selectModel("lucy")
        compare(grid.modelFilter, "lucy")
        grid.selectTab("mine")
        compare(grid.activeTab, "mine")
    }

    function test_grid_activation_signals() {
        const grid = createTemporaryObject(gridComp, root)
        grid.presets = samplePresets()
        grid.width = 720
        const activatedSpy = createTemporaryObject(spyComp, root, { target: grid, signalName: "presetActivated" })
        const openSpy = createTemporaryObject(spyComp, root, { target: grid, signalName: "openRequested" })
        grid.activateEntry(grid.itemAt(0), 0)
        compare(activatedSpy.count, 1)
        compare(activatedSpy.signalArguments[0][0].id, "restyle-01")
        compare(openSpy.count, 1)
        compare(openSpy.signalArguments[0][0], "restyle-01")
        compare(grid.currentIndex, 0)
    }

    function test_grid_keyboard_navigation() {
        const grid = createTemporaryObject(gridComp, root)
        grid.presets = samplePresets()
        grid.width = 720
        grid.navigateFrom(0, 1)
        compare(grid.currentIndex, 1)
        grid.navigateFrom(0, -1)
        compare(grid.currentIndex, 0)
        grid.navigateFrom(2, 5)
        compare(grid.currentIndex, 2)
        grid.focusIndex(2)
        compare(grid.currentIndex, 2)
        grid.focusIndex(-1)
        compare(grid.currentIndex, 2)
    }

    function test_tile_effective_fields() {
        const tile = createTemporaryObject(tileComp, root)
        tile.preset = { id: "p1", name: "Cyber", shortPrompt: "neon", model: "lucy", visibility: "org", isBuiltIn: true }
        compare(tile.effectiveId, "p1")
        compare(tile.effectiveName, "Cyber")
        compare(tile.effectivePrompt, "neon")
        compare(tile.effectiveModel, "lucy")
        compare(tile.modelLabel, "Lucy")
        compare(tile.effectiveVisibility, "org")
        compare(tile.builtIn, true)
        tile.presetId = "override"
        compare(tile.effectiveId, "override")
        tile.preset = null
        tile.presetId = ""
        tile.presetName = ""
        compare(tile.effectiveName, "Untitled preset")
        compare(tile.effectiveVisibility, "private")
        compare(tile.builtIn, false)
    }

    function test_tile_model_labels() {
        const tile = createTemporaryObject(tileComp, root)
        compare(tile.labelForModel("lucy"), "Lucy")
        compare(tile.labelForModel("lucy-restyle"), "Lucy Restyle")
        compare(tile.labelForModel("lucy-vton"), "Lucy Try-On")
        compare(tile.labelForModel("general"), "Any model")
        compare(tile.labelForModel(""), "Any model")
        compare(tile.labelForModel("other"), "other")
    }

    function test_tile_geometry_and_click_signals() {
        const tile = createTemporaryObject(tileComp, root)
        compare(tile.implicitWidth, 280)
        tile.compact = true
        compare(tile.implicitWidth, 112)
        tile.preset = { id: "p9", name: "Nine" }
        const activatedSpy = createTemporaryObject(spyComp, root, { target: tile, signalName: "activated" })
        const openSpy = createTemporaryObject(spyComp, root, { target: tile, signalName: "openRequested" })
        waitForRendering(tile)
        mouseClick(tile)
        compare(activatedSpy.count, 1)
        compare(openSpy.count, 1)
        compare(openSpy.signalArguments[0][0], "p9")
    }

    function test_folder_sections_grouping() {
        const sections = createTemporaryObject(sectionsComp, root)
        sections.folders = [{ id: "f1", name: "Favorites", modelFamily: "lucy" }, { id: "f2", name: "Empty" }]
        sections.presets = samplePresets()
        const data = sections.sectionData
        const keys = data.map(function(s) { return s.key })
        verify(keys.indexOf("default") >= 0)
        verify(keys.indexOf("f1") >= 0)
        compare(keys.indexOf("f2"), -1)
        const general = data[keys.indexOf("default")]
        compare(general.name, "General")
        compare(general.items.length, 2)
        const fav = data[keys.indexOf("f1")]
        compare(fav.name, "Favorites")
        compare(fav.items.length, 1)
        compare(fav.items[0].id, "short-01")
    }

    function test_folder_sections_family_filter() {
        const sections = createTemporaryObject(sectionsComp, root)
        sections.folders = [{ id: "f1", name: "Favorites", modelFamily: "lucy" }]
        sections.presets = samplePresets()
        sections.family = "lucy-restyle"
        const data = sections.sectionData
        const keys = data.map(function(s) { return s.key })
        verify(keys.indexOf("f1") === -1 || data[keys.indexOf("f1")].items.length === 0)
        const general = data[keys.indexOf("default")]
        compare(general.items.length, 1)
        compare(general.items[0].id, "restyle-01")
        sections.family = "all"
        compare(sections.matchesFamily({}), true)
        compare(sections.matchesFamily({ model: "lucy" }), true)
    }

    function test_folder_sections_expansion() {
        const sections = createTemporaryObject(sectionsComp, root)
        sections.presets = samplePresets()
        compare(sections.isExpanded("f1"), true)
        sections.toggleExpanded("f1")
        compare(sections.isExpanded("f1"), false)
        sections.toggleExpanded("f1")
        compare(sections.isExpanded("f1"), true)
        sections.collapsible = false
        sections.toggleExpanded("f2")
        compare(sections.isExpanded("f2"), true)
        sections.collapsible = true
    }

    function test_folder_sections_model_helpers() {
        const sections = createTemporaryObject(sectionsComp, root)
        compare(sections.itemCount(), 0)
        sections.presets = samplePresets()
        compare(sections.itemCount(), 3)
        compare(sections.entryValue(sections.itemAt(2), ["presetId", "id"], ""), "char-01")
        compare(sections.entryValue(null, ["id"], "fb"), "fb")
        compare(sections.effectiveModel, sections.presets)
    }
}
