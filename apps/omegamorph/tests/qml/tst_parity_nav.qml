import QtQuick
import QtTest
import OmegaMorph

// Navigation/shell-chrome parity contracts: the documented route matrix
// (tests/visual/stage6-states.json + PARITY_MATRIX.md "Navigation"), the
// desktop rail's collapse/active-route behavior, the mobile drawer's
// open/close/scrim/safe-area/focus semantics, the header action cluster,
// keyboard traversal, and design-token/translation discipline for the
// navigation surface. The reference visual language is pure black canvas,
// hairline borders, white accent, 0-4px corners, Maple Mono via Theme.
TestCase {
    id: root
    name: "ParityNav"
    visible: true
    width: 1280
    height: 800

    Component { id: sidebarComp; Sidebar {} }
    Component { id: drawerComp; MobileDrawer {} }
    Component { id: headerComp; AppHeader {} }
    Component { id: invokerComp; PrimaryButton {} }

    // Every state id in tests/visual/stage6-states.json (10 states, 9 routes
    // plus the dialog state on "/") plus the parity-matrix-only /auth route.
    readonly property var documentedRoutes: [
        { id: "home", route: "/", pageFile: "HomePage.qml" },
        { id: "model-lucy", route: "/models/lucy", pageFile: "LucyModelPage.qml" },
        { id: "model-restyle", route: "/models/lucy-restyle", pageFile: "RestyleModelPage.qml" },
        { id: "model-tryon", route: "/models/lucy-vton", pageFile: "TryOnModelPage.qml" },
        { id: "preset-studio", route: "/studio", pageFile: "PresetLibraryPage.qml" },
        { id: "access-keys", route: "/api-keys", pageFile: "AccessKeysPage.qml" },
        { id: "usage", route: "/usage", pageFile: "UsagePage.qml" },
        { id: "billing", route: "/billing", pageFile: "BillingPage.qml" },
        { id: "auth", route: "/auth", pageFile: "AuthPage.qml" },
        { id: "global-dialogs", route: "/", pageFile: "HomePage.qml" }
    ]

    // The sidebar destinations, in the order the rail renders them.
    readonly property var sidebarDestinations: [
        { title: "Home", route: "/" },
        { title: "Preset Studio", route: "/studio" },
        { title: "Lucy", route: "/models/lucy" },
        { title: "Virtual Try-On", route: "/models/lucy-vton" },
        { title: "Restyle", route: "/models/lucy-restyle" },
        { title: "API Keys", route: "/api-keys" },
        { title: "Usage", route: "/usage" },
        { title: "Billing", route: "/billing" }
    ]

    function init() {
        App.currentRoute = "/"
        App.sidebarCollapsed = false
        App.mobileSidebarOpen = false
        App.activeDialog = ""
        App.dialogData = null
        App.navigatedRoutes = []
        App.openedDialogs = []
        App.canGoBack = false
        App.canGoForward = false
        App.stubbedNavigations = 0
        App.escapeRequests = 0
        App.windowWidth = 1280
        App.windowHeight = 800
        Auth.authenticated = false
        Auth.profile = null
        Auth.ready = true
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
    }

    function cleanup() {
        App.currentRoute = "/"
        App.sidebarCollapsed = false
        App.mobileSidebarOpen = false
        App.activeDialog = ""
        App.navigatedRoutes = []
        App.openedDialogs = []
        App.canGoBack = false
        App.canGoForward = false
        Auth.authenticated = false
        Auth.profile = null
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
    }

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    function findByAccessibleName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible !== null && item.Accessible.name === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const found = findByAccessibleName(item.children[index], name)
            if (found !== null)
                return found
        }
        return null
    }

    function findByObjectName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.objectName === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const found = findByObjectName(item.children[index], name)
            if (found !== null)
                return found
        }
        return null
    }

    function collectNavItems(item, out) {
        if (item === null || item === undefined)
            return out
        if (typeof item.fillPathForIcon === "function")
            out.push(item)
        for (let index = 0; index < item.children.length; ++index)
            collectNavItems(item.children[index], out)
        return out
    }

    function createRouter() {
        const component = Qt.createComponent("../../qml/pages/PageRouter.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        if (component.status !== Component.Ready)
            return null
        const router = createTemporaryObject(component, root, { width: 800, height: 600 })
        verify(router !== null)
        return router
    }

    function waitForRoute(router, route) {
        App.currentRoute = route
        for (let attempt = 0; attempt < 40; ++attempt) {
            waitForRendering(router)
            if (router.pageStatus === Component.Ready || router.pageSource.length === 0)
                return true
        }
        return false
    }

    // ---------------------------------------------------------------- routes

    function test_documented_route_matrix_is_routable() {
        const router = createRouter()
        verify(router !== null)
        if (router === null)
            return
        for (let index = 0; index < documentedRoutes.length; ++index) {
            const spec = documentedRoutes[index]
            verify(waitForRoute(router, spec.route),
                   spec.id + " (" + spec.route + "): router never settled")
            compare(router.pageSource, spec.pageFile,
                    spec.id + " (" + spec.route + "): wrong page source")
            compare(router.pageAvailable, true, spec.route + ": route is not reachable")
            verify(router.pageItem !== null, spec.route + ": page did not instantiate")
            compare(router.loadedPageSource, spec.pageFile, spec.route + ": loaded page source")
        }
    }

    function test_unknown_route_falls_back_cleanly() {
        const router = createRouter()
        verify(router !== null)
        if (router === null)
            return
        verify(waitForRoute(router, "/"), "home route did not settle")
        const homePage = router.pageItem
        verify(homePage !== null, "home page missing before the unknown route")
        verify(waitForRoute(router, "/no-such-route"), "unknown route never settled")
        compare(router.pageSource, "", "unknown route must not resolve a page")
        compare(router.pageAvailable, false, "unknown route must not claim a page")
        compare(router.pageItem, null, "unknown route must not keep the previous page alive")
        compare(router.loadedPageSource, "", "unknown route must clear the loaded page source")
    }

    function test_route_switch_replaces_the_page_instance() {
        const router = createRouter()
        verify(router !== null)
        if (router === null)
            return
        verify(waitForRoute(router, "/usage"), "/usage did not settle")
        const usagePage = router.pageItem
        verify(usagePage !== null, "usage page missing")
        verify(waitForRoute(router, "/billing"), "/billing did not settle")
        verify(router.pageItem !== null, "billing page missing")
        verify(router.pageItem !== usagePage, "route switch kept the previous page instance")
        compare(router.loadedPageSource, "BillingPage.qml", "loaded page source after switch")
    }

    // --------------------------------------------------------------- sidebar

    function test_sidebar_active_route_indication() {
        const sidebar = createTemporaryObject(sidebarComp, root, { height: 800 })
        const items = collectNavItems(sidebar, [])
        compare(items.length, root.sidebarDestinations.length + 2,
                "sidebar destination count changed")
        for (let index = 0; index < root.sidebarDestinations.length; ++index) {
            const destination = root.sidebarDestinations[index]
            let matched = null
            for (let itemIndex = 0; itemIndex < items.length; ++itemIndex) {
                if (items[itemIndex].title === destination.title)
                    matched = items[itemIndex]
            }
            verify(matched !== null, "sidebar has no item titled " + destination.title)
            if (matched === null)
                continue
            sidebar.currentRoute = destination.route
            compare(matched.active, true,
                    destination.route + ": " + destination.title + " is not the active item")
            let activeCount = 0
            for (let itemIndex = 0; itemIndex < items.length; ++itemIndex) {
                if (items[itemIndex].active)
                    ++activeCount
            }
            compare(activeCount, 1,
                    destination.route + ": exactly one active nav item, found " + activeCount)
            // A sibling model route must not light up a different model item.
            for (let itemIndex = 0; itemIndex < items.length; ++itemIndex) {
                const other = items[itemIndex]
                if (other === matched || other.title === "Documentation" || other.title === "Contact us")
                    continue
                compare(other.active, false,
                        destination.route + ": " + other.title + " must not be active")
            }
        }
    }

    function test_sidebar_prefix_route_does_not_activate_other_destinations() {
        const sidebar = createTemporaryObject(sidebarComp, root, { height: 800 })
        sidebar.currentRoute = "/models/lucy-vton"
        compare(sidebar.isActive("/models/lucy-vton"), true)
        compare(sidebar.isActive("/models/lucy"), false)
        compare(sidebar.isActive("/models/lucy-restyle"), false)
        compare(sidebar.isActive("/studio"), false)
        compare(sidebar.isActive("/"), false)
        sidebar.currentRoute = "/models/lucy"
        compare(sidebar.isActive("/models/lucy"), true)
        compare(sidebar.isActive("/models/lucy-vton"), false)
    }

    function test_sidebar_collapse_round_trip_uses_app_state() {
        const sidebar = createTemporaryObject(sidebarComp, root, { height: 800 })
        compare(sidebar.collapsed, false)
        compare(sidebar.implicitWidth, Metrics.sidebarWidth)
        compare(sidebar.color, Colors.sidebar)

        const collapseButton = findByAccessibleName(sidebar, "Collapse navigation")
        verify(collapseButton !== null, "collapse control missing")
        const expandButton = findByAccessibleName(sidebar, "Expand navigation")
        verify(expandButton !== null, "expand control missing")
        compare(expandButton.visible, false, "expand control must be hidden while expanded")

        compare(App.sidebarCollapsed, false)
        click(collapseButton)
        // The rail has no private collapse state: it must ask the shell, the
        // single persistence owner (QSettings ui/sidebarCollapsed).
        compare(App.sidebarCollapsed, true, "collapse must go through App.toggleSidebar()")
        sidebar.collapsed = App.sidebarCollapsed
        waitForRendering(sidebar)
        compare(sidebar.implicitWidth, Metrics.sidebarCollapsedWidth)

        const shownExpand = findByAccessibleName(sidebar, "Expand navigation")
        verify(shownExpand !== null)
        compare(shownExpand.visible, true, "expand control must appear when collapsed")
        click(shownExpand)
        compare(App.sidebarCollapsed, false, "expand must toggle back through App")
    }

    function test_collapsed_sidebar_keeps_rail_navigable() {
        const sidebar = createTemporaryObject(sidebarComp, root, { height: 800 })
        sidebar.collapsed = true
        App.navigatedRoutes = []
        const items = collectNavItems(sidebar, [])
        for (let index = 0; index < items.length; ++index) {
            if (items[index].title === "Billing") {
                click(items[index])
                verify(App.navigatedRoutes.indexOf("/billing") >= 0,
                       "collapsed rail lost the billing destination")
                return
            }
        }
        verify(false, "collapsed rail has no billing destination")
    }

    function test_collapsed_sidebar_focus_moves_off_the_hidden_toggle() {
        const sidebar = createTemporaryObject(sidebarComp, root, { height: 800 })
        sidebar.collapsed = true
        const expandButton = findByAccessibleName(sidebar, "Expand navigation")
        verify(expandButton !== null)
        expandButton.forceActiveFocus(Qt.OtherFocusReason)
        compare(expandButton.activeFocus, true)
        sidebar.collapsed = false
        const homeButton = findByAccessibleName(sidebar, "OmegaMorph")
        verify(homeButton !== null)
        compare(homeButton.activeFocus, true,
                "expanding must move focus to the rail's first control")
    }

    function test_sidebar_keyboard_traversal_is_ordered() {
        const sidebar = createTemporaryObject(sidebarComp, root, { height: 800 })
        const items = collectNavItems(sidebar, [])
        verify(items.length >= 3, "sidebar has too few destinations to traverse")
        items[0].forceActiveFocus(Qt.OtherFocusReason)
        compare(items[0].activeFocus, true, "first destination could not take focus")
        keyClick(Qt.Key_Tab)
        compare(items[1].activeFocus, true, "Tab must move to the next destination")
        keyClick(Qt.Key_Backtab)
        compare(items[0].activeFocus, true, "Backtab must move to the previous destination")
    }

    function test_mobile_sidebar_wraps_tab_at_the_rail_ends() {
        const sidebar = createTemporaryObject(sidebarComp, root, { mobile: true, height: 800 })
        const brand = findByAccessibleName(sidebar, "OmegaMorph")
        verify(brand !== null, "brand control missing")
        const items = collectNavItems(sidebar, [])
        const last = items[items.length - 1]
        brand.forceActiveFocus(Qt.OtherFocusReason)
        compare(brand.activeFocus, true)
        keyClick(Qt.Key_Backtab)
        compare(last.activeFocus, true,
                "Backtab on the first mobile control must wrap to the last")
        keyClick(Qt.Key_Tab)
        compare(brand.activeFocus, true,
                "Tab on the last mobile control must wrap to the first (focus trap)")
    }

    function test_sidebar_dialog_destinations_open_shell_dialogs() {
        const sidebar = createTemporaryObject(sidebarComp, root, { height: 800 })
        App.openedDialogs = []
        const documentation = findByAccessibleName(sidebar, "Documentation")
        verify(documentation !== null)
        click(documentation)
        verify(App.openedDialogs.indexOf("documentation") >= 0,
               "documentation destination did not open its dialog")
        const contact = findByAccessibleName(sidebar, "Contact us")
        verify(contact !== null)
        click(contact)
        verify(App.openedDialogs.indexOf("contact") >= 0,
               "contact destination did not open its dialog")
    }

    // ---------------------------------------------------------- mobile drawer

    function test_mobile_drawer_open_close_geometry_and_scrim() {
        const drawer = createTemporaryObject(drawerComp, root, {
            width: 390,
            height: 844,
            mobile: true
        })
        waitForRendering(drawer)
        compare(drawer.children.length >= 2, true, "drawer needs a scrim and a panel")
        const scrim = drawer.children[0]
        const panel = drawer.children[1]

        compare(drawer.open, false)
        compare(drawer.enabled, false, "closed drawer must not accept input")
        compare(scrim.visible, false, "closed drawer must not paint a scrim")
        compare(panel.x, -panel.width, "closed panel must sit off-canvas")

        drawer.open = true
        waitForRendering(drawer)
        compare(drawer.enabled, true)
        compare(scrim.visible, true)
        compare(scrim.width, 390, "scrim must cover the drawer width")
        compare(scrim.height, 844, "scrim must cover the drawer height")
        compare(panel.x, 0, "open panel must sit at the safe-area origin")
        compare(panel.width, 288, "drawer panel width")

        App.mobileSidebarOpen = true
        const closeArea = findByAccessibleName(scrim, "Close navigation")
        verify(closeArea !== null, "scrim close control missing")
        waitForRendering(closeArea)
        // Tap outside the panel, where only the scrim receives the press.
        mouseClick(closeArea, panel.width + Metrics.spacingMd, drawer.height / 2)
        compare(App.mobileSidebarOpen, false, "scrim tap must close the drawer")
    }

    function test_mobile_drawer_respects_safe_area_insets() {
        const insets = ({ top: 47, right: 12, bottom: 34, left: 10 })
        Platform.safeAreaInsets = insets
        const drawer = createTemporaryObject(drawerComp, root, {
            width: 390,
            height: 844,
            mobile: true,
            open: true
        })
        waitForRendering(drawer)
        const panel = drawer.children[1]
        compare(panel.x, insets.left, "panel must honour the left safe-area inset")
        compare(panel.y, insets.top, "panel must honour the top safe-area inset")
        compare(panel.width, Math.min(288, 390 - insets.left - insets.right),
                "panel must clamp to the drawer width inside the safe area")
        compare(panel.height, 844 - insets.top - insets.bottom,
                "panel height must exclude the vertical safe-area insets")
        const scrim = drawer.children[0]
        compare(scrim.width, 390, "scrim must still cover the full drawer")
        verifyContained(panel, drawer, "safe-area drawer panel")
    }

    function findSidebar(item) {
        if (item === null || item === undefined)
            return null
        if (typeof item.isActive === "function")
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const found = findSidebar(item.children[index])
            if (found !== null)
                return found
        }
        return null
    }

    function verifyContained(item, bounds, context) {
        const point = item.mapToItem(bounds, 0, 0)
        verify(point.x >= -1 && point.y >= -1,
               context + ": escapes top/left: " + JSON.stringify(point))
        verify(point.x + item.width <= bounds.width + 1
               && point.y + item.height <= bounds.height + 1,
               context + ": escapes bottom/right")
    }

    function test_mobile_drawer_captures_and_restores_focus() {
        const invoker = createTemporaryObject(invokerComp, root, { text: "Open navigation" })
        waitForRendering(invoker)
        invoker.forceActiveFocus(Qt.OtherFocusReason)
        compare(invoker.activeFocus, true)

        const drawer = createTemporaryObject(drawerComp, root, {
            width: 390,
            height: 844,
            mobile: true
        })
        App.mobileSidebarOpen = true
        tryVerify(function() { return drawer.open && drawer.previousFocusItem === invoker }, 2000)
        waitForRendering(drawer)
        const sidebar = findSidebar(drawer)
        verify(sidebar !== null, "drawer has no navigation surface")
        tryVerify(function() { return drawer.Window.window.activeFocusItem !== null
                                   && drawer.Window.window.activeFocusItem !== invoker }, 2000,
                  "opening the drawer must move focus into it")

        const brand = findByAccessibleName(drawer, "OmegaMorph")
        verify(brand !== null)
        compare(brand.activeFocus, true, "drawer must focus the rail's first control")

        keyClick(Qt.Key_Escape)
        tryVerify(function() { return !drawer.open }, 2000, "Escape must close the drawer")
        tryVerify(function() { return invoker.activeFocus }, 2000,
                  "closing the drawer must restore the invoking control")
    }

    function test_mobile_drawer_escape_closes_from_the_drawer_itself() {
        const drawer = createTemporaryObject(drawerComp, root, {
            width: 390,
            height: 844,
            mobile: true
        })
        App.mobileSidebarOpen = true
        tryVerify(function() { return drawer.open }, 2000)
        waitForRendering(drawer)
        const sidebar = findSidebar(drawer)
        verify(sidebar !== null)
        sidebar.forceActiveFocus(Qt.OtherFocusReason)
        keyClick(Qt.Key_Escape)
        compare(App.mobileSidebarOpen, false, "Escape inside the drawer must close it")
        compare(drawer.open, false)
        compare(drawer.Accessible.ignored, true, "closed drawer must leave the a11y tree")
    }

    function test_mobile_drawer_traps_tab_inside_the_nav() {
        const drawer = createTemporaryObject(drawerComp, root, {
            width: 390,
            height: 844,
            mobile: true,
            open: true
        })
        waitForRendering(drawer)
        const items = collectNavItems(drawer, [])
        verify(items.length >= 3, "drawer nav has too few destinations")
        const last = items[items.length - 1]
        last.forceActiveFocus(Qt.OtherFocusReason)
        compare(last.activeFocus, true)
        keyClick(Qt.Key_Tab)
        const focused = drawer.Window.window.activeFocusItem
        verify(focused !== null, "focus was lost on Tab")
        let insideDrawer = false
        let host = focused
        while (host !== null) {
            if (host === drawer)
                insideDrawer = true
            host = host.parent
        }
        verify(insideDrawer, "Tab escaped the drawer's focus trap")
    }

    function test_mobile_drawer_does_not_take_focus_while_a_dialog_is_open() {
        const drawer = createTemporaryObject(drawerComp, root, {
            width: 390,
            height: 844,
            mobile: true
        })
        App.activeDialog = "contact"
        App.mobileSidebarOpen = true
        waitForRendering(drawer)
        compare(drawer.previousFocusItem, null,
                "a dialog owns focus return; the drawer must not capture it")
        App.activeDialog = ""
    }

    function test_mobile_drawer_sits_above_the_desktop_rail() {
        const drawer = createTemporaryObject(drawerComp, root, {
            width: 1280,
            height: 800,
            mobile: true,
            open: true
        })
        const ladder = [Theme.zBase, Theme.zRaised, Theme.zSticky, Theme.zHeader,
                        Theme.zSidebar, Theme.zDrawer, Theme.zScrim, Theme.zPopover,
                        Theme.zDialog, Theme.zToast, Theme.zTooltip, Theme.zLock]
        for (let index = 1; index < ladder.length; ++index)
            verify(ladder[index] > ladder[index - 1], "z ladder not ascending at index " + index)
        // The drawer paints its own scrim as the first child, below the panel.
        verify(drawer.children.length >= 2, "drawer needs a scrim and a panel")
        compare(drawer.children[0].visible, true, "drawer scrim must be its first child")
    }

    // ---------------------------------------------------------- header chrome

    function test_header_history_actions_follow_the_route_stack() {
        const header = createTemporaryObject(headerComp, root, { width: 1280 })
        waitForRendering(header)
        const back = findByObjectName(header, "headerBackButton")
        const forward = findByObjectName(header, "headerForwardButton")
        verify(back !== null && forward !== null, "history controls missing")
        compare(back.enabled, false, "back must start disabled")
        compare(forward.enabled, false, "forward must start disabled")

        App.canGoBack = true
        compare(back.enabled, true, "back must enable when history allows it")
        App.canGoForward = true
        compare(forward.enabled, true, "forward must enable when history allows it")

        App.stubbedNavigations = 0
        click(back)
        compare(App.stubbedNavigations, 1, "back must drive App.goBack()")
        click(forward)
        compare(App.stubbedNavigations, 2, "forward must drive App.goForward()")

        compare(back.Accessible.name.length > 0, true, "back needs an accessible name")
        compare(forward.Accessible.name.length > 0, true, "forward needs an accessible name")
        verify(back.Accessible.name !== forward.Accessible.name, "history names must differ")
    }

    function test_header_mobile_sidebar_trigger_toggles_the_drawer() {
        const desktop = createTemporaryObject(headerComp, root, { width: 1280 })
        waitForRendering(desktop)
        const desktopTrigger = findByObjectName(desktop, "mobileSidebarButton")
        verify(desktopTrigger !== null, "sidebar trigger missing")
        compare(desktopTrigger.visible, false, "desktop layout must not show the drawer trigger")

        const mobile = createTemporaryObject(headerComp, root, { width: 390 })
        mobile.mobileLayout = true
        waitForRendering(mobile)
        const trigger = findByObjectName(mobile, "mobileSidebarButton")
        verify(trigger !== null)
        compare(trigger.visible, true, "mobile layout must show the drawer trigger")
        verify(trigger.width >= Metrics.minimumTouchTarget
               && trigger.height >= Metrics.minimumTouchTarget,
               "drawer trigger below the mobile touch minimum")

        App.mobileSidebarOpen = false
        click(trigger)
        compare(App.mobileSidebarOpen, true, "trigger must open the drawer")
        click(trigger)
        compare(App.mobileSidebarOpen, false, "trigger must close the drawer")
    }

    function test_header_breadcrumb_titles_and_navigation() {
        const header = createTemporaryObject(headerComp, root, { width: 1280 })
        waitForRendering(header)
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
        compare(routes.length, 9, "the documented route universe is nine routes")
        for (let index = 0; index < routes.length; ++index) {
            const route = routes[index]
            header.route = route
            const items = header.breadcrumbItems
            verify(items.length > 0, route + ": no breadcrumb")
            const last = items[items.length - 1]
            compare(last.label, expected[route], route + ": breadcrumb title")
            compare(last.isLast, true, route + ": final crumb must be marked last")
            verify(last.href.length > 0, route + ": final crumb needs a destination")
        }

        header.route = "/models/lucy-vton"
        const crumbs = header.breadcrumbItems
        compare(crumbs.length, 2, "/models/lucy-vton must have a parent crumb")
        const parentLink = findByAccessibleName(header, "Models")
        verify(parentLink !== null, "parent crumb link missing")
        App.navigatedRoutes = []
        click(parentLink)
        verify(App.navigatedRoutes.indexOf("/") >= 0,
               "parent crumb must navigate back to its hub route")
    }

    function test_header_account_cluster_gating() {
        const header = createTemporaryObject(headerComp, root, { width: 1280 })
        waitForRendering(header)
        const signIn = findByObjectName(header, "signInButton")
        const account = findByObjectName(header, "accountMenu")
        const credits = findByObjectName(header, "headerCreditBalance")
        verify(signIn !== null && account !== null && credits !== null,
               "account cluster controls missing")

        Auth.authenticated = false
        compare(signIn.visible, true, "anonymous sessions must offer sign-in")
        compare(account.visible, false, "anonymous sessions must not show the account menu")
        compare(credits.visible, false, "anonymous sessions must not show credits")

        Auth.authenticated = true
        Auth.profile = { display_name: "Ada Lovelace" }
        compare(signIn.visible, false, "authenticated sessions must hide sign-in")
        compare(account.visible, true, "authenticated sessions must show the account menu")
        compare(credits.visible, true, "authenticated sessions must show credits")

        App.navigatedRoutes = []
        compare(signIn.visible, false)
        Auth.authenticated = false
        click(signIn)
        verify(App.navigatedRoutes.indexOf("/auth") >= 0,
               "sign-in must open the account route")
    }

    function test_header_chrome_uses_the_obsidian_hex_language() {
        const header = createTemporaryObject(headerComp, root, { width: 1280 })
        waitForRendering(header)
        compare(header.color, Colors.background, "header must sit on the pure black canvas")
        compare(header.height, Metrics.headerHeight, "header height token")
        compare(header.Accessible.role, Accessible.ToolBar, "header role")
        verify(header.Accessible.name.length > 0, "header needs an accessible name")
        const separator = findByObjectName(header, "headerSeparator")
        verify(separator !== null, "header must draw its hairline bottom edge")
        compare(separator.color, Colors.border, "hairline must use the border token")
        compare(separator.height, Metrics.dividerHeight, "hairline must use the divider token")
    }

    // ------------------------------------------------------- token discipline

    readonly property var laneSources: [
        "components/Sidebar.qml",
        "components/MobileDrawer.qml",
        "components/AppHeader.qml",
        "components/NavigationItem.qml",
        "pages/PageRouter.qml"
    ]

    function readSource(relativePath) {
        const editor = createTemporaryObject(documentComponent, root)
        editor.textDocument.source = Qt.resolvedUrl("../../qml/" + relativePath)
        tryVerify(function() { return editor.textDocument.status === 2 }, 2000)
        const text = editor.text
        editor.destroy()
        return text
    }

    // Comments are stripped so a directive quoted in prose cannot satisfy or
    // break a check; line numbering is preserved for failure messages.
    function withoutComments(text) {
        let result = text.replace(/\/\*[\s\S]*?\*\//g, function(match) {
            return match.replace(/[^\n]/g, "")
        })
        return result.replace(/\/\/[^\n]*/g, "")
    }

    // Dimension values the token catalogs do not cover yet. Each entry is a
    // reported gap: the lane keeps the documented pixel value (the existing
    // suites assert it) until the parent adds the token to Metrics.qml.
    readonly property var tokenGaps: []

    function hasNoUndeclaredDimensionLiterals(path, line) {
        if (!/(?:^|[^\w.])(?:width|height|implicitWidth|implicitHeight|x|y|spacing|Padding|Margin)\s*:/.test(line))
            return true
        // Quoted art (SVG paths) and centering halving are not dimensions.
        const expression = line.replace(/"[^"]*"/g, "").replace(/\/\s*2\b/g, "")
        const numbers = expression.match(/(?<![\w.$])\d+(?:\.\d+)?(?![\w.])/g)
        if (numbers === null)
            return true
        for (let index = 0; index < numbers.length; ++index) {
            const value = numbers[index]
            if (value === "0")
                continue
            let declared = false
            for (let gap = 0; gap < tokenGaps.length; ++gap) {
                if (tokenGaps[gap].path === path && tokenGaps[gap].value === value)
                    declared = true
            }
            if (!declared)
                return false
        }
        return true
    }

    function test_lane_sources_use_design_tokens_and_translations() {
        for (let index = 0; index < laneSources.length; ++index) {
            const path = laneSources[index]
            const lines = withoutComments(readSource(path)).split(/\r?\n/)
            verify(lines.length > 5, path + ": unreadable source")
            for (let lineIndex = 0; lineIndex < lines.length; ++lineIndex) {
                const line = lines[lineIndex]
                const at = path + ":" + (lineIndex + 1)
                verify(!/#[0-9a-fA-F]{3,8}\b/.test(line), at + ": hex color literal")
                verify(!/"transparent"/.test(line), at + ": literal transparent color")
                verify(!/Qt\.(rgba|hsla|hsb)\s*\(\s*[0-9.]/.test(line),
                       at + ": numeric Qt color function")
                verify(!/\b(?:radius|cornerRadius|topLeftRadius|topRightRadius|bottomLeftRadius|bottomRightRadius)\s*:\s*-?[0-9]/.test(line),
                       at + ": numeric radius literal")
                verify(!/(?:^|[^\w.])z\s*:\s*-?[0-9]/.test(line), at + ": numeric z literal")
                verify(!/Accessible\.name:\s*"/.test(line),
                       at + ": accessible name must be a translated string")
                verify(!/(?:^|[^\w.])text:\s*"(?![^"]*(?:qsTr|tr)\()/.test(line)
                       || /text:\s*"[→←↑↓·—–×✓]"\s*$/.test(line),
                       at + ": visible text must be a translated string")
                verify(!/(?:^|[^\w.])(?:width|height|leftPadding|rightPadding|topPadding|bottomPadding|leftMargin|rightMargin|topMargin|bottomMargin|spacing|x|y)\s*:\s*[0-9]+(?:\.[0-9]+)?\s*(?:$|[;,])/.test(line),
                       at + ": layout metrics must come from Metrics/Theme tokens")
                verify(hasNoUndeclaredDimensionLiterals(path, line),
                       at + ": dimension literals must be declared token gaps")
            }
        }
    }

    Component {
        id: documentComponent
        TextEdit { visible: false }
    }

    // ------------------------------------------------------- shell integration

    function test_shell_router_reaches_every_documented_route() {
        const component = Qt.createComponent("../../qml/main.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        if (component.status !== Component.Ready)
            return
        const win = createTemporaryObject(component, null, {
            minimumWidth: 0,
            minimumHeight: 0,
            width: 1280,
            height: 800
        })
        verify(win !== null)
        if (win === null)
            return
        waitForRendering(win.contentItem)
        for (let index = 0; index < documentedRoutes.length; ++index) {
            const spec = documentedRoutes[index]
            if (spec.id === "global-dialogs")
                continue
            App.currentRoute = spec.route
            let settled = false
            for (let attempt = 0; attempt < 40; ++attempt) {
                waitForRendering(win.contentItem)
                if (win.routerItem !== null && win.routerItem.pageStatus === Component.Ready
                        && win.pageItem !== null) {
                    settled = true
                    break
                }
            }
            verify(settled, spec.id + ": shell route did not settle")
            compare(win.routerItem.loadedPageSource, spec.pageFile,
                    spec.id + ": shell loaded the wrong page")
            // The rail must show exactly one active destination for a route the
            // rail owns; /auth is carried by the header's account cluster, so it
            // must not light up any rail destination by mistake.
            const items = collectNavItems(win.sidebarItem, [])
            let activeCount = 0
            for (let itemIndex = 0; itemIndex < items.length; ++itemIndex) {
                if (items[itemIndex].active)
                    ++activeCount
            }
            if (spec.route === "/auth") {
                compare(activeCount, 0, "/auth must not activate a rail destination")
                const crumbs = win.headerItem.breadcrumbItems
                verify(crumbs.length > 0, "/auth: header breadcrumb missing")
                compare(crumbs[crumbs.length - 1].label, "Account",
                        "/auth: header must carry the account title")
            } else {
                compare(activeCount, 1,
                        spec.route + ": shell rail shows " + activeCount + " active destinations")
            }
        }
        win.destroy()
        wait(50)
    }

    function test_shell_collapse_follows_the_persisted_state() {
        const component = Qt.createComponent("../../qml/main.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        if (component.status !== Component.Ready)
            return
        const win = createTemporaryObject(component, null, {
            minimumWidth: 0,
            minimumHeight: 0,
            width: 1280,
            height: 800
        })
        verify(win !== null)
        if (win === null)
            return
        waitForRendering(win.contentItem)
        compare(win.sidebarItem.collapsed, App.sidebarCollapsed,
                "shell must bind the rail to App.sidebarCollapsed")
        compare(win.sidebarItem.implicitWidth, Metrics.sidebarWidth)
        App.toggleSidebar()
        waitForRendering(win.contentItem)
        compare(win.sidebarItem.collapsed, true, "shell collapse must follow App state")
        compare(win.sidebarItem.implicitWidth, Metrics.sidebarCollapsedWidth,
                "collapsed rail width token")
        App.toggleSidebar()
        waitForRendering(win.contentItem)
        compare(win.sidebarItem.collapsed, false, "shell must re-expand with App state")
        win.destroy()
        wait(50)
    }

    function test_shell_mobile_layout_owns_the_drawer() {
        const component = Qt.createComponent("../../qml/main.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        if (component.status !== Component.Ready)
            return
        const win = createTemporaryObject(component, null, {
            minimumWidth: 0,
            minimumHeight: 0,
            width: 390,
            height: 844
        })
        verify(win !== null)
        if (win === null)
            return
        waitForRendering(win.contentItem)
        compare(win.mobileLayout, true, "390px window must use the mobile layout")
        compare(win.sidebarItem.visible, false, "mobile layout must hide the desktop rail")

        let drawer = null
        for (let index = 0; index < win.contentItem.children.length; ++index) {
            const child = win.contentItem.children[index]
            if (child.mobile === true && child.open !== undefined)
                drawer = child
        }
        verify(drawer !== null, "mobile layout must own the drawer")
        compare(drawer.mobile, true, "drawer must be told it is on mobile")

        App.mobileSidebarOpen = true
        tryVerify(function() { return drawer.open }, 2000)
        waitForRendering(win.contentItem)
        const panel = drawer.children[1]
        compare(panel.x, 0, "shell drawer panel origin")
        compare(panel.width, 288, "shell drawer panel width")
        App.mobileSidebarOpen = false
        tryVerify(function() { return !drawer.open }, 2000)
        win.destroy()
        wait(50)
    }
}