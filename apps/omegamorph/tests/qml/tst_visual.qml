import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "VisualFormFactors"
    visible: true

    property var formFactors: [
        { id: "desktop", width: 1280, height: 800 },
        { id: "tablet", width: 834, height: 1112 },
        { id: "mobile", width: 390, height: 844 }
    ]

    Component { id: gridComp; PresetGrid {} }
    Component { id: confirmComp; ConfirmDialog {} }

    function controlMinimum(formFactorId) {
        if (formFactorId === "mobile")
            return Metrics.minimumTouchTarget
        if (formFactorId === "desktop")
            return Metrics.desktopTargetMin
        return Metrics.minimumTargetSize
    }

    function isControl(item) {
        if (item.Accessible === undefined || item.Accessible === null)
            return false
        const role = item.Accessible.role
        return role === Accessible.Button || role === Accessible.PageTab
                || role === Accessible.RadioButton || role === Accessible.CheckBox
    }

    function assertControlsMeetMinimum(item, context, minimum) {
        if (item === null || item === undefined || !item.visible)
            return
        if (isControl(item)) {
            const label = context + "/" + (item.Accessible.name.length > 0
                                           ? item.Accessible.name : item.objectName)
            verify(item.width >= minimum && item.height >= minimum,
                   label + ": control below " + minimum + " px: "
                   + item.width + "x" + item.height)
        }
        for (let index = 0; index < item.children.length; ++index)
            assertControlsMeetMinimum(item.children[index], context, minimum)
    }

    function test_form_factor_breakpoints() {
        for (const ff of formFactors) {
            const mobile = ff.width < Metrics.mobileBreakpoint
            compare(mobile, ff.id === "mobile", ff.id)
            const tablet = ff.width >= Metrics.mobileBreakpoint && ff.width < Metrics.desktopBreakpoint
            compare(tablet, ff.id === "tablet", ff.id)
            const desktop = ff.width >= Metrics.desktopBreakpoint
            compare(desktop, ff.id === "desktop", ff.id)
        }
    }

    function test_shell_layout_per_form_factor() {
        App.currentRoute = "/"
        App.sidebarCollapsed = false
        for (const ff of formFactors) {
            const comp = Qt.createComponent("../../qml/main.qml")
            const win = createTemporaryObject(comp, null)
            win.minimumWidth = 0
            win.minimumHeight = 0
            win.width = ff.width
            win.height = ff.height
            waitForRendering(win.contentItem)
            const expectMobile = ff.width < Metrics.mobileBreakpoint
            compare(win.mobileLayout, expectMobile, ff.id)
            compare(win.sidebarItem.visible, !expectMobile, ff.id)
            compare(win.headerItem.height, Metrics.headerHeight, ff.id)
            compare(win.headerItem.compact, win.headerItem.width < Metrics.mobileBreakpoint, ff.id)
            const sidebar = win.sidebarItem
            if (!expectMobile) {
                compare(sidebar.x, 0, ff.id)
                compare(sidebar.width, Metrics.sidebarWidth, ff.id)
                compare(win.headerItem.mapToItem(win.contentItem, 0, 0).x, Metrics.sidebarWidth, ff.id)
                compare(win.headerItem.width, ff.width - Metrics.sidebarWidth, ff.id)
            } else {
                compare(win.headerItem.mapToItem(win.contentItem, 0, 0).x, 0, ff.id)
                compare(win.headerItem.width, ff.width, ff.id)
            }
            verify(win.headerItem.width > 0, ff.id)
            win.destroy()
        }
    }

    function test_shell_controls_meet_form_factor_minimums() {
        App.currentRoute = "/"
        App.sidebarCollapsed = false
        for (const ff of formFactors) {
            const comp = Qt.createComponent("../../qml/main.qml")
            const win = createTemporaryObject(comp, null)
            win.minimumWidth = 0
            win.minimumHeight = 0
            win.width = ff.width
            win.height = ff.height
            waitForRendering(win.contentItem)
            const minimum = controlMinimum(ff.id)
            assertControlsMeetMinimum(win.headerItem, ff.id + ": header", minimum)
            assertControlsMeetMinimum(win.sidebarItem, ff.id + ": sidebar", minimum)
            win.destroy()
        }
    }

    function test_account_menu_fits_window_per_form_factor() {
        Auth.profile = { display_name: "Ada Lovelace", email: "ada@example.com" }
        for (const ff of formFactors) {
            const comp = Qt.createComponent("../../qml/main.qml")
            const win = createTemporaryObject(comp, null)
            win.minimumWidth = 0
            win.minimumHeight = 0
            win.width = ff.width
            win.height = ff.height
            waitForRendering(win.contentItem)
            const menu = win.headerItem.accountMenuControl
            menu.openMenu(false)
            const popup = null
            let found = null
            for (let i = 0; i < menu.data.length; ++i) {
                const entry = menu.data[i]
                if (entry !== null && entry.opened !== undefined && entry.count !== undefined)
                    found = entry
            }
            verify(found !== null, ff.id)
            compare(found.opened, true, ff.id)
            compare(found.width, 256, ff.id)
            const scenePos = found.parent ? found.parent.mapToItem(win.contentItem, 0, 0) : Qt.point(0, 0)
            const popupSceneX = scenePos.x + found.x
            const popupSceneRight = popupSceneX + found.width
            verify(popupSceneX >= 0, ff.id + " popup overflows left edge: " + popupSceneX)
            verify(popupSceneRight <= ff.width, ff.id + " popup overflows right edge: " + popupSceneRight)
            assertControlsMeetMinimum(found.contentItem, ff.id + ": account menu",
                                      controlMinimum(ff.id))
            found.close()
            win.destroy()
        }
        Auth.profile = null
    }

    function test_preset_grid_fits_content_per_form_factor() {
        for (const ff of formFactors) {
            const contentWidth = ff.width - (ff.width < Metrics.mobileBreakpoint ? 0 : Metrics.sidebarWidth)
            const grid = createTemporaryObject(gridComp, root)
            grid.width = contentWidth
            grid.presets = [
                { id: "a", name: "A" }, { id: "b", name: "B" }, { id: "c", name: "C" },
                { id: "d", name: "D" }, { id: "e", name: "E" }, { id: "f", name: "F" }
            ]
            verify(grid.columnCount >= 1, ff.id)
            verify(grid.columnCount <= grid.maximumColumns, ff.id)
            verify(grid.tileWidth > 0, ff.id)
            const totalWidth = grid.columnCount * grid.tileWidth + (grid.columnCount - 1) * grid.spacing
            verify(totalWidth <= contentWidth + 1, ff.id + " grid overflows: " + totalWidth + " > " + contentWidth)
            verify(grid.tileHeight > 0, ff.id)
            grid.destroy()
        }
    }

    function test_dialog_fits_window_per_form_factor() {
        for (const ff of formFactors) {
            const comp = Qt.createComponent("../../qml/main.qml")
            const win = createTemporaryObject(comp, null)
            win.minimumWidth = 0
            win.minimumHeight = 0
            win.width = ff.width
            win.height = ff.height
            waitForRendering(win.contentItem)
            const dlg = createTemporaryObject(confirmComp, win.contentItem)
            dlg.message = "Confirm this action for the visual pass."
            verify(dlg.dialogHost !== null, ff.id)
            compare(dlg.maximumWidth, dlg.dialogHost.width - Metrics.spacing2xl, ff.id)
            compare(dlg.maximumWidth, ff.width - Metrics.spacing2xl, ff.id)
            compare(dlg.width, Math.min(512, dlg.maximumWidth), ff.id)
            verify(dlg.width <= ff.width, ff.id)
            dlg.open()
            tryVerify(function() { return dlg.opened }, 2000, ff.id)
            compare(dlg.compactActions, dlg.width < 480, ff.id)
            dlg.close()
            dlg.destroy()
            win.destroy()
        }
    }

    function test_mobile_drawer_covers_window_on_mobile() {
        App.mobileSidebarOpen = true
        const comp = Qt.createComponent("../../qml/main.qml")
        const win = createTemporaryObject(comp, null)
        win.minimumWidth = 0
        win.minimumHeight = 0
        win.width = 390
        win.height = 844
        waitForRendering(win.contentItem)
        compare(win.mobileLayout, true)
        let drawer = null
        for (let i = 0; i < win.contentItem.children.length; ++i) {
            const child = win.contentItem.children[i]
            if (child.mobile === true && child.open !== undefined)
                drawer = child
        }
        verify(drawer !== null)
        compare(drawer.open, true)
        const panel = drawer.children[1]
        compare(panel.width, 288)
        compare(panel.x, 0)
        // The scrim must cover the whole window so taps outside the panel
        // dismiss the drawer, and drawer controls meet the mobile minimum.
        const scrim = drawer.children[0]
        verify(scrim !== null)
        compare(scrim.width, 390, "drawer scrim does not cover the window width")
        compare(scrim.height, 844, "drawer scrim does not cover the window height")
        assertControlsMeetMinimum(panel, "mobile drawer", Metrics.minimumTouchTarget)
        App.mobileSidebarOpen = false
        compare(drawer.open, false)
        compare(panel.x, -288)
        win.destroy()
    }
}
