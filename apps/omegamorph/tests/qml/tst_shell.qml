import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "Shell"
    visible: true

    function test_main_window_loads() {
        App.currentRoute = "/"
        App.sidebarCollapsed = false
        App.mobileSidebarOpen = false
        const comp = Qt.createComponent("../../qml/main.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const win = createTemporaryObject(comp, null)
        verify(win !== null)
        compare(win.width, Metrics.windowWidth)
        compare(win.height, Metrics.windowHeight)
        compare(win.minimumWidth, Metrics.windowMinWidth)
        compare(win.minimumHeight, Metrics.windowMinHeight)
        compare(win.mobileLayout, false)
        compare(win.color, Colors.background)
        verify(win.sidebarItem !== null)
        verify(win.headerItem !== null)
        compare(win.sidebarItem.visible, true)
        compare(win.sidebarItem.implicitWidth, Metrics.sidebarWidth)
        compare(win.headerItem.height, Metrics.headerHeight)
        compare(win.headerItem.compact, false)
        win.minimumWidth = Metrics.mobileWindowMinWidth
        win.minimumHeight = Metrics.mobileWindowMinHeight
        win.width = 500
        win.height = 700
        waitForRendering(win.contentItem)
        compare(win.mobileLayout, true)
        compare(win.sidebarItem.visible, false)
        compare(win.headerItem.compact, true)
        win.width = Metrics.windowWidth
        win.height = Metrics.windowHeight
        waitForRendering(win.contentItem)
        compare(win.mobileLayout, false)
        win.destroy()
    }

    function test_shell_follows_app_route() {
        App.currentRoute = "/studio"
        const comp = Qt.createComponent("../../qml/main.qml")
        const win = createTemporaryObject(comp, null)
        compare(win.sidebarItem.currentRoute, "/studio")
        compare(win.sidebarItem.isActive("/studio"), true)
        App.currentRoute = "/billing"
        compare(win.sidebarItem.currentRoute, "/billing")
        compare(win.sidebarItem.isActive("/billing"), true)
        compare(win.headerItem.route, "/billing")
        App.currentRoute = "/"
        win.destroy()
    }

    function test_shell_sidebar_collapse_follows_app() {
        App.sidebarCollapsed = false
        const comp = Qt.createComponent("../../qml/main.qml")
        const win = createTemporaryObject(comp, null)
        compare(win.sidebarItem.implicitWidth, Metrics.sidebarWidth)
        App.sidebarCollapsed = true
        compare(win.sidebarItem.implicitWidth, Metrics.sidebarCollapsedWidth)
        App.sidebarCollapsed = false
        win.destroy()
    }
}
