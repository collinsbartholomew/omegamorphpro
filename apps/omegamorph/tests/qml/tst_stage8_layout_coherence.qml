import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

TestCase {
    id: root

    name: "Stage8LayoutCoherence"
    visible: true
    width: 1536
    height: 900

    Component {
        id: mainWindowComponent
        Controls.ApplicationWindow {
            id: shell

            width: 1536
            height: 900
            visible: true
            color: Colors.background
        }
    }

    function chooseRoute(win, route) {
        App.currentRoute = route
        tryVerify(function() { return win.pageItem !== null }, 3000)
        return win.pageItem
    }

    function init() {
        App.currentRoute = "/"
        App.currentSurface = "realtime"
        App.windowWidth = 1536
        App.windowHeight = 900
        App.activeDialog = ""
        App.dialogData = null
        App.dialogStack = []
        App.openedDialogs = []
        App.sidebarCollapsed = false
        App.mobileSidebarOpen = false
        Platform.mobile = false
        Session.reset()
        Media.reset()
    }

    function cleanup() {
        App.activeDialog = ""
        App.dialogData = null
        App.dialogStack = []
        App.openedDialogs = []
        App.currentRoute = "/"
        App.currentSurface = "realtime"
        Session.reset()
        Media.reset()
    }

    function test_wide_workspace_reaches_split_layout() {
        const comp = Qt.createComponent("../../qml/main.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const win = createTemporaryObject(comp, null, {})
        verify(win !== null)
        if (win === null)
            return
        waitForRendering(win.contentItem)
        win.width = 1536
        win.height = 900
        App.sidebarCollapsed = false

        const page = root.chooseRoute(win, "/models/lucy")
        const workspace = page.workspaceItem
        verify(workspace !== null)
        const realtime = workspace.realtimeItem
        verify(realtime !== null)
        tryVerify(function() { return realtime.splitControls }, 2000)
        verify(realtime.splitControls, "the reduced-width desktop surface must exercise the split workspace branch")

        const stage = realtime.stageItem
        const controls = realtime.controlItem
        verify(stage !== null && controls !== null)
        waitForRendering(realtime)
        verify(stage.width > 0 && controls.width > 0)
        verify(controls.mapToItem(realtime, 0, 0).x
                   >= stage.mapToItem(realtime, 0, 0).x + stage.width - 1,
               "the split workspace must place controls beside the stage")
        win.destroy()
    }

    function test_side_by_side_stage_uses_pane_aspect_ratio() {
        const comp = Qt.createComponent("../../qml/workspace/RealtimeWorkspace.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const workspace = createTemporaryObject(comp, root, { width: 1200, height: 700 })
        verify(workspace !== null)
        if (workspace === null)
            return
        waitForRendering(workspace)
        const stage = workspace.stageItem
        verify(stage !== null)
        const fullAspect = stage.width / 2
        stage.layoutMode = "side-by-side"
        tryVerify(function() { return stage.sideBySide }, 2000)
        compare(stage.stageAspectWidth, fullAspect)
        verify(stage.stageAspectWidth < stage.width,
               "side-by-side layout reserves the pane width rather than the full stage width")
    }

    function test_parent_propagates_model_context_to_child_surfaces() {
        Session.reset()
        App.currentSurface = "realtime"
        const comp = Qt.createComponent("../../qml/workspace/ModelWorkspace.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const workspace = createTemporaryObject(comp, root, {
            modelFamily: "lucy-restyle",
            currentVersion: "lucy-2.5"
        })
        verify(workspace !== null)
        if (workspace === null)
            return
        tryVerify(function() { return workspace.realtimeItem !== null })
        const batchComponent = Qt.createComponent("../../qml/workspace/BatchEditor.qml")
        compare(batchComponent.status, Component.Ready, String(batchComponent.errorString()))
        workspace.batchComponent = batchComponent
        verify(workspace.selectSurface("batch"))
        tryVerify(function() { return workspace.batchItem !== null }, 2000)
        const batch = workspace.batchItem
        compare(batch.modelFamily, "lucy-restyle")
        compare(batch.registry, workspace.registry)
        compare(batch.currentVersion, workspace.selectedVersionId)
        compare(batch.surface, "batch")
    }

    function test_dialog_stack_returns_to_the_underlying_dialog() {
        App.openDialog("add-credits", { message: "Stage 8 stack" })
        tryVerify(function() { return App.activeDialog === "add-credits" }, 2000)
        App.openDialog("update-available")
        tryVerify(function() { return App.activeDialog === "update-available" }, 2000)
        compare(App.dialogStack.length, 2)

        App.closeDialog("update-available")
        tryVerify(function() { return App.activeDialog === "add-credits" }, 2000)
        compare(App.dialogStack.length, 1)
        App.closeDialog()
        tryVerify(function() { return App.activeDialog.length === 0 }, 2000)
    }

    function test_escape_closes_ordinary_dialogs_and_keeps_mandatory_dialogs() {
        App.openDialog("contact")
        tryVerify(function() { return App.activeDialog === "contact" }, 2000)
        App.requestEscape()
        compare(App.activeDialog, "contact")

        App.closeDialog("contact")
        tryVerify(function() { return App.activeDialog.length === 0 }, 2000)

        App.openDialog("add-credits", { message: "Stage 8 escape" })
        tryVerify(function() { return App.activeDialog === "add-credits" }, 2000)
        App.requestEscape()
        tryVerify(function() { return App.activeDialog.length === 0 }, 2000)

        App.mobileSidebarOpen = true
        App.requestEscape()
        tryVerify(function() { return !App.mobileSidebarOpen }, 2000)
    }

    function test_page_layouts_arrange_without_recursive_rearrange_loops() {
        failOnWarning(/Detected recursive rearrange/)
        const comp = Qt.createComponent("../../qml/main.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const routes = ["/", "/usage", "/studio", "/billing", "/api-keys", "/models/lucy"]
        for (const route of routes) {
            for (const width of [390, 1280]) {
                App.windowWidth = width
                App.windowHeight = width === 390 ? 844 : 800
                Platform.mobile = width === 390
                const win = createTemporaryObject(comp, null)
                verify(win !== null, route + "@" + width)
                App.currentRoute = route
                tryVerify(function() { return win.pageItem !== null && win.pageItem.width > 0 }, 3000)
                wait(100)
                win.destroy()
                wait(50)
            }
        }
        Platform.mobile = false
        App.windowWidth = 1536
        App.windowHeight = 900
    }
}