import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "Navigation"
    visible: true

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    Component { id: navItemComp; NavigationItem {} }
    Component { id: sidebarComp; Sidebar {} }
    Component { id: crumbsComp; Breadcrumbs {} }
    Component { id: segmentedComp; SegmentedControl {} }
    Component { id: drawerComp; MobileDrawer {} }
    Component { id: headerComp; AppHeader {} }

    function findByAccessibleName(item, name) {
        if (item.Accessible !== undefined && item.Accessible.name === name)
            return item
        for (let i = 0; i < item.children.length; ++i) {
            const found = findByAccessibleName(item.children[i], name)
            if (found !== null)
                return found
        }
        return null
    }

    function findByObjectName(item, name) {
        if (item.objectName === name)
            return item
        for (let i = 0; i < item.children.length; ++i) {
            const found = findByObjectName(item.children[i], name)
            if (found !== null)
                return found
        }
        return null
    }

    function collectNavItems(item, out) {
        if (typeof item.fillPathForIcon === "function")
            out.push(item)
        for (let i = 0; i < item.children.length; ++i)
            collectNavItems(item.children[i], out)
        return out
    }

    function test_navigation_item_geometry() {
        const item = createTemporaryObject(navItemComp, root)
        compare(item.implicitWidth, 174)
        compare(item.implicitHeight, 38)
        item.compact = true
        compare(item.implicitHeight, 32)
        item.compact = false
        item.collapsed = true
        compare(item.implicitWidth, 48)
        compare(item.implicitHeight, 52)
        compare(item.iconPixelSize, 20)
        item.collapsed = false
        compare(item.iconPixelSize, 16)
    }

    function test_navigation_item_colors_and_icons() {
        const item = createTemporaryObject(navItemComp, root)
        compare(item.foregroundColor, Colors.mutedForeground)
        item.active = true
        compare(item.foregroundColor, Colors.foreground)
        compare(item.checked, true)
        item.active = false
        compare(item.fillPathForIcon("home").length > 0, true)
        compare(item.fillPathForIcon("billing").length > 0, true)
        compare(item.fillPathForIcon("no-such-icon"), "")
        compare(item.strokePathForIcon("studio").length > 0, true)
        compare(item.strokePathForIcon("home"), "")
        item.iconName = "studio"
        compare(item.iconViewSize, 24)
        compare(item.iconScale, item.iconPixelSize / 24)
    }

    function test_sidebar_route_matching() {
        const sidebar = createTemporaryObject(sidebarComp, root)
        sidebar.currentRoute = "/models/lucy-vton"
        compare(sidebar.isActive("/models/lucy-vton"), true)
        compare(sidebar.isActive("/models"), true)
        compare(sidebar.isActive("/models/lucy"), false)
        compare(sidebar.isActive("/"), false)
        sidebar.currentRoute = "/"
        compare(sidebar.isActive("/"), true)
        compare(sidebar.isActive("/studio"), false)
    }

    function test_sidebar_layout_modes() {
        const sidebar = createTemporaryObject(sidebarComp, root)
        compare(sidebar.implicitWidth, Metrics.sidebarWidth)
        compare(sidebar.color, Colors.sidebar)
        sidebar.collapsed = true
        compare(sidebar.implicitWidth, Metrics.sidebarCollapsedWidth)
        sidebar.collapsed = false
        compare(sidebar.implicitWidth, Metrics.sidebarWidth)
    }

    function test_sidebar_contains_all_routes() {
        const sidebar = createTemporaryObject(sidebarComp, root)
        const items = collectNavItems(sidebar, [])
        const titles = items.map(function(item) { return item.title })
        const expected = ["Home", "Preset Studio", "Lucy", "Virtual Try-On", "Restyle",
                          "API Keys", "Usage", "Billing", "Documentation", "Contact us"]
        for (const title of expected)
            verify(titles.indexOf(title) >= 0, "missing nav item " + title)
        compare(items.length, expected.length)
        for (let index = 0; index < titles.length; ++index)
            verify(titles.indexOf(titles[index]) === index,
                   "duplicate sidebar title: " + titles[index])
        for (let index = 0; index < items.length; ++index)
            verify(items[index].iconName.length > 0,
                   "sidebar item without an icon: " + items[index].title)
    }

    function test_sidebar_titles_match_header_destinations() {
        const sidebar = createTemporaryObject(sidebarComp, root)
        const items = collectNavItems(sidebar, [])
        const titles = items.map(function(item) { return item.title })
        const header = createTemporaryObject(headerComp, root)
        const destinations = ["/studio", "/models/lucy", "/models/lucy-vton",
                              "/models/lucy-restyle", "/api-keys", "/usage", "/billing"]
        for (const route of destinations) {
            header.route = route
            const crumbs = header.breadcrumbItems
            verify(crumbs.length > 0, route)
            const label = crumbs[crumbs.length - 1].label
            verify(titles.indexOf(label) >= 0,
                   "sidebar has no destination titled " + label + " for route " + route)
        }
        for (let index = 0; index < titles.length; ++index)
            verify(titles[index].length > 0, "sidebar destination without a title")
    }

    function test_sidebar_click_navigates_via_app() {
        App.currentRoute = "/"
        App.navigatedRoutes = []
        const sidebar = createTemporaryObject(sidebarComp, root)
        const billing = findByAccessibleName(sidebar, "Billing")
        verify(billing !== null)
        click(billing)
        verify(App.navigatedRoutes.indexOf("/billing") >= 0)
        compare(App.currentRoute, "/billing")
        compare(sidebar.isActive("/billing"), true)
        App.currentRoute = "/"
    }

    function test_sidebar_dialog_item_opens_local_dialog() {
        App.openedDialogs = []
        App.activeDialog = ""
        const sidebar = createTemporaryObject(sidebarComp, root)
        const contact = findByAccessibleName(sidebar, "Contact us")
        verify(contact !== null)
        click(contact)
        verify(App.openedDialogs.indexOf("contact") >= 0)
        compare(App.activeDialog, "contact")
        App.activeDialog = ""
    }

    function test_breadcrumbs_labels() {
        const crumbs = createTemporaryObject(crumbsComp, root)
        compare(crumbs.labelForRoute("/models/lucy"), "Lucy")
        compare(crumbs.labelForRoute("/models/lucy-vton"), "Virtual Try-On")
        compare(crumbs.labelForRoute("/models/lucy-restyle"), "Restyle")
        compare(crumbs.labelForRoute("/studio"), "Preset Studio")
        compare(crumbs.labelForRoute("/api-keys"), "API Keys")
        compare(crumbs.labelForRoute("/usage"), "Usage")
        compare(crumbs.labelForRoute("/billing"), "Billing")
        compare(crumbs.labelForRoute("/auth"), "Account")
        crumbs.homeLabel = "Welcome!"
        compare(crumbs.labelForRoute("/"), "Welcome!")
        compare(crumbs.labelForRoute("/unknown"), "Welcome!")
    }

    function test_route_titles_are_unique() {
        const header = createTemporaryObject(headerComp, root)
        const expected = {
            "/": "Welcome!",
            "/models/lucy": "Lucy",
            "/models/lucy-restyle": "Restyle",
            "/models/lucy-vton": "Virtual Try-On",
            "/studio": "Preset Studio",
            "/api-keys": "API Keys",
            "/usage": "Usage",
            "/billing": "Billing",
            "/auth": "Account"
        }
        const routes = Object.keys(expected)
        compare(routes.length, 9)
        const titles = []
        for (const route of routes) {
            header.route = route
            const items = header.breadcrumbItems
            verify(items.length > 0, route)
            const last = items[items.length - 1]
            compare(last.label, expected[route], route)
            compare(last.isLast, true, route)
            verify(last.href.length > 0, route + ": destination without a link")
            verify(titles.indexOf(last.label) < 0,
                   "route " + route + " reuses the title " + last.label)
            titles.push(last.label)
        }
        compare(titles.length, routes.length)
    }

    function test_breadcrumbs_model_route_and_signal() {
        const crumbs = createTemporaryObject(crumbsComp, root)
        const spy = createTemporaryObject(navSpyComp, root, { target: crumbs, signalName: "navigateRequested" })
        crumbs.route = "/models/lucy"
        compare(crumbs.modelRoute, true)
        compare(crumbs.currentLabel, "Lucy")
        const modelsLink = findByAccessibleName(crumbs, "Models")
        verify(modelsLink !== null)
        compare(modelsLink.visible, true)
        click(modelsLink)
        compare(spy.count, 1)
        compare(spy.signalArguments[0][0], "/")
        crumbs.route = "/billing"
        compare(crumbs.modelRoute, false)
        crumbs.mobile = true
        crumbs.route = "/models/lucy"
        compare(findByAccessibleName(crumbs, "Models").visible, false)
    }

    function test_segmented_control_model_api() {
        const seg = createTemporaryObject(segmentedComp, root)
        seg.model = [{ value: "all", label: "All" }, { value: "mine", label: "Mine" }, "raw"]
        compare(seg.count, 3)
        compare(seg.valueAt(0), "all")
        compare(seg.valueAt(2), "raw")
        compare(seg.labelAt(0), "All")
        compare(seg.labelAt(2), "raw")
        compare(seg.valueAt(9), "")
        compare(seg.itemAt(9), undefined)
    }

    function test_segmented_control_activation() {
        const seg = createTemporaryObject(segmentedComp, root)
        seg.model = [{ value: "a" }, { value: "b" }, { value: "c", enabled: false }]
        const spy = createTemporaryObject(navSpyComp, root, { target: seg, signalName: "activated" })
        seg.currentValue = "a"
        compare(seg.currentIndex(), 0)
        compare(seg.activateIndex(1), true)
        compare(spy.count, 1)
        compare(spy.signalArguments[0][0], "b")
        compare(seg.activateIndex(2), false)
        compare(spy.count, 1)
        compare(seg.activateIndex(-1), false)
        compare(seg.move(1), true)
        compare(spy.signalArguments[1][0], "b")
        seg.currentValue = "b"
        compare(seg.move(1), true)
        compare(spy.signalArguments[2][0], "a")
        compare(spy.count, 3)
        seg.currentValue = ""
        compare(seg.move(-1), true)
        compare(spy.signalArguments[3][0], "b")
        compare(seg.activateEdge(true), true)
        compare(seg.activateEdge(false), true)
    }

    function test_segmented_control_variants() {
        const seg = createTemporaryObject(segmentedComp, root)
        compare(seg.variant, "toggle")
        compare(seg.trackHeight, 32)
        compare(seg.segmentHeight, 28)
        seg.variant = "underline"
        compare(seg.trackHeight, 44)
        compare(seg.segmentHeight, 44)
        seg.variant = "pills"
        compare(seg.trackHeight, 36)
        compare(seg.segmentSpacing, Metrics.spacingXs)
        seg.variant = "default"
        compare(seg.trackHeight, 36)
        compare(seg.trackPadding, Metrics.spacingXs - 1)
        compare(seg.implicitHeight, 44)
        compare(seg.opacity, 1)
        seg.enabled = false
        compare(seg.opacity, 0.5)
        compare(seg.activeFocusOnTab, false)
    }

    function test_mobile_drawer_open_close_geometry() {
        const drawer = createTemporaryObject(drawerComp, root)
        drawer.width = 390
        drawer.height = 844
        compare(drawer.visible, true)
        drawer.open = true
        compare(drawer.enabled, true)
        const panel = drawer.children[1]
        compare(panel.width, 288)
        compare(panel.x, 0)
        drawer.open = false
        compare(panel.x, -288)
        compare(drawer.enabled, false)
    }

    function test_mobile_drawer_scrim_closes_via_app() {
        App.mobileSidebarOpen = true
        const drawer = createTemporaryObject(drawerComp, root)
        drawer.width = 390
        drawer.height = 844
        drawer.open = true
        const scrimArea = findByAccessibleName(drawer, "Close navigation")
        verify(scrimArea !== null)
        waitForRendering(scrimArea)
        mouseClick(scrimArea, drawer.width - 2, drawer.height / 2)
        compare(App.mobileSidebarOpen, false)
    }

    function test_app_header_breadcrumbs() {
        const header = createTemporaryObject(headerComp, root)
        header.route = "/models/lucy-vton"
        header.authenticated = true
        header.profile = { display_name: "Ada Lovelace" }
        const items = header.breadcrumbItems
        compare(items.length, 2)
        compare(items[0].label, "Models")
        compare(items[0].href, "/")
        compare(items[0].isLast, false)
        compare(items[1].label, "Virtual Try-On")
        compare(items[1].href, "/models/lucy-vton")
        compare(items[1].isLast, true)
        header.route = "/"
        header.authenticated = false
        const home = header.breadcrumbItems
        compare(home.length, 1)
        compare(home[0].label, "Welcome!")
        compare(home[0].isLast, true)
    }

    function test_app_header_compact_and_aliases() {
        const header = createTemporaryObject(headerComp, root)
        compare(header.implicitHeight, Metrics.headerHeight)
        compare(header.objectName, "appHeader")
        header.width = 1280
        compare(header.compact, false)
        header.width = 500
        compare(header.compact, true)
        verify(header.accountMenuControl !== null)
        verify(header.creditBalanceControl !== null)
        compare(header.accountMenuControl.objectName, "accountMenu")
        compare(header.creditBalanceControl.objectName, "headerCreditBalance")
    }

    function test_app_header_model_breadcrumb_link_keeps_natural_width() {
        const header = createTemporaryObject(headerComp, root)
        const modelRoutes = ["/models/lucy", "/models/lucy-restyle", "/models/lucy-vton"]
        for (const width of [1082, 636]) {
            header.width = width
            header.compact = false
            header.authenticated = false
            for (const route of modelRoutes) {
                header.route = route
                waitForRendering(header)
                const link = findByAccessibleName(header, "Models")
                verify(link !== null, route + "/" + width + ": non-last Models link missing")
                if (link === null)
                    continue
                const linkText = link.contentItem
                verify(linkText !== null, route + "/" + width + ": Models link text missing")
                if (linkText === null)
                    continue
                verify(linkText.width >= linkText.implicitWidth,
                       route + "/" + width + ": Models link text is clipped: "
                       + linkText.width + " < " + linkText.implicitWidth)
                const breadcrumbs = findByObjectName(header, "breadcrumbs")
                const accountArea = findByObjectName(header, "accountArea")
                verify(breadcrumbs !== null && accountArea !== null,
                       route + "/" + width + ": header areas missing")
                verify(breadcrumbs.x + link.x + link.width <= accountArea.x,
                       route + "/" + width + ": Models link overflows the account controls")
            }
        }
    }

    Component { id: navSpyComp; SignalSpy {} }
}
