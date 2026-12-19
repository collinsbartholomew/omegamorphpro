import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

TestCase {
    id: root

    name: "Stage8UICoherence"
    visible: true
    width: 1280
    height: 800

    Component {
        id: videoSurfaceComponent
        VideoSurface {
            autoBind: false
        }
    }

    Component {
        id: windowHostComponent

        Controls.ApplicationWindow {
            width: 1024
            height: 768
            visible: true
            color: Colors.background
        }
    }

    Component {
        id: returnItemComponent

        Rectangle {}
    }

    function findByAccessibleName(item, name) {
        if (item.Accessible !== undefined && item.Accessible.name === name)
            return item
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index) {
            const found = root.findByAccessibleName(entries[index], name)
            if (found !== null)
                return found
        }
        return null
    }

    function findByObjectName(item, name) {
        if (item.objectName === name)
            return item
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index) {
            const found = root.findByObjectName(entries[index], name)
            if (found !== null)
                return found
        }
        return null
    }

    function init() {
        App.currentRoute = "/"
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-2.6"
        App.windowWidth = 1280
        App.windowHeight = 800
        App.activeDialog = ""
        App.dialogData = null
        App.lastDialogData = null
        App.mobileSidebarOpen = false
        Platform.mobile = false
        Session.reset()
        Media.reset()
    }

    function cleanup() {
        App.activeDialog = ""
        App.dialogData = null
        App.currentSurface = "realtime"
        App.mobileSidebarOpen = false
        Session.reset()
        Media.reset()
    }

    function test_active_session_blocks_surface_switching() {
        Session.startSession("lucy-2.6", "", "standard")
        const comp = Qt.createComponent("../../qml/workspace/ModelWorkspace.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const workspace = createTemporaryObject(comp, root, { currentVersion: "lucy-2.6" })
        verify(workspace !== null)
        if (workspace === null)
            return

        const tabs = root.findByAccessibleName(workspace, "MODEL WORKSPACE SECTIONS")
        verify(tabs !== null, "workspace section tabs not found")
        if (tabs !== null)
            compare(tabs.enabled, false)

        verify(!workspace.selectSurface("about"), "an active session must block surface switches")
        compare(Session.stopSessionCalls, 0)
        compare(Session.active, true)
    }

    function test_stacked_dialog_close_does_not_steal_focus() {
        const host = createTemporaryObject(windowHostComponent, null)
        verify(host !== null)
        if (host === null)
            return
        waitForRendering(host.contentItem)

        const comp = Qt.createComponent("../../qml/studio/PresetEditorDialog.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const editor = createTemporaryObject(comp, host.contentItem, {})
        verify(editor !== null)
        if (editor === null) {
            host.destroy()
            return
        }

        editor.enter = null
        editor.exit = null
        const returnItem = createTemporaryObject(returnItemComponent, host.contentItem)
        if (returnItem === null) {
            editor.close()
            host.destroy()
            return
        }
        returnItem.objectName = "editorReturnFocus"
        returnItem.width = 160
        returnItem.height = 40
        returnItem.color = Colors.muted
        returnItem.visible = true
        returnItem.enabled = true
        editor.focusReturnItem = returnItem

        App.activeDialog = "preset-editor"
        editor.open()
        tryVerify(function() { return editor.opened })
        waitForRendering(host.contentItem)

        App.activeDialog = "preset-delete"
        editor.close()
        tryVerify(function() { return !editor.opened })
        wait(50)

        verify(!returnItem.activeFocus,
               "a dialog closing behind a newer modal must not steal the active modal focus")
        host.destroy()
    }

    function test_escape_leaves_fullscreen_video() {
        const host = createTemporaryObject(windowHostComponent, null)
        verify(host !== null)
        if (host === null)
            return
        waitForRendering(host.contentItem)

        const comp = Qt.createComponent("../../qml/components/VideoSurface.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const surface = createTemporaryObject(comp, host.contentItem, { autoBind: false })
        verify(surface !== null)
        if (surface === null) {
            host.destroy()
            return
        }

        surface.toggleFullscreen()
        tryVerify(function() { return surface.fullscreen })
        App.requestEscape()
        tryVerify(function() { return !surface.fullscreen })
        host.destroy()
    }

    function test_billing_page_does_not_duplicate_add_credits_dialog() {
        const comp = Qt.createComponent("../../qml/pages/BillingPage.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const page = createTemporaryObject(comp, root, { autoRefresh: false, width: 1024, height: 768 })
        verify(page !== null)
        if (page === null)
            return
        waitForRendering(page)

        App.openDialog("add-credits", { message: "Stage 8 coherence" })
        tryVerify(function() { return page.addCreditsActive })
        compare(page.addCreditsDialog, null,
                "the billing page must not own a second add-credits dialog loader")
        App.closeDialog("add-credits")
        tryVerify(function() { return !page.addCreditsActive })
    }

    function test_idle_modal_suppresses_duplicate_control_banner() {
        Session.startSession("lucy-2.6", "", "standard")
        Session.idleConfirmationOpen = true
        App.activeDialog = "idle-disconnect"

        const comp = Qt.createComponent("../../qml/workspace/RealtimeControlPanel.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const panel = createTemporaryObject(comp, root, { compact: false })
        verify(panel !== null)
        if (panel === null) {
            App.activeDialog = ""
            Session.reset()
            return
        }
        panel.width = 800
        panel.height = 480
        waitForRendering(panel)

        const banner = root.findByObjectName(panel, "idleConfirmationBanner")
        verify(banner !== null, "idle confirmation banner not found")
        if (banner !== null)
            verify(!banner.visible, "the idle modal owns this confirmation state")

        Session.confirmActive()
        compare(Session.idleConfirmationOpen, false)
        App.activeDialog = ""
        Session.reset()
    }

    function test_workspaces_are_retained_across_sibling_surfaces() {
        Session.reset()
        App.currentSurface = "realtime"
        const comp = Qt.createComponent("../../qml/workspace/ModelWorkspace.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const workspace = createTemporaryObject(comp, root, { currentVersion: "lucy-2.6" })
        verify(workspace !== null)
        if (workspace === null)
            return

        tryVerify(function() { return workspace.realtimeItem !== null })
        const firstRealtime = workspace.realtimeItem
        verify(firstRealtime !== null)

        verify(workspace.selectSurface("about"))
        tryVerify(function() { return workspace.surfaceIndex === 2 })
        verify(workspace.realtimeItem === firstRealtime,
               "leaving a sibling surface must not destroy the retained workspace")
        verify(workspace.selectSurface("realtime"))
        tryVerify(function() { return workspace.surfaceIndex === 0 })
        compare(workspace.realtimeItem, firstRealtime)
        compare(Session.stopSessionCalls, 0)
    }

    function test_header_uses_available_width_not_window_width() {
        App.sidebarCollapsed = false
        Platform.mobile = false
        const comp = Qt.createComponent("../../qml/main.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const win = createTemporaryObject(comp, null, {})
        verify(win !== null)
        if (win === null)
            return
        win.width = 834
        win.height = 1112
        waitForRendering(win.contentItem)
        tryVerify(function() { return win.headerItem !== null }, 2000)
        verify(win.headerItem.compact,
               "the header must follow its sidebar-reduced available width")
        win.destroy()
        App.sidebarCollapsed = false
    }
}