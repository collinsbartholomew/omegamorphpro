import QtQuick
import QtTest
import OmegaMorph

// Responsive parity contracts for the page/workspace/home surfaces. Every
// owned screen is instantiated inside the real shell at the three documented
// form factors (tests/visual/stage6-states.json) and checked for the layout
// invariants the form-factor gate depends on: per-form-factor page gutters,
// responsive column counts, no horizontal overflow of layout-driven content,
// vertical scrollers that never scroll sideways, and the workspace padding
// ladder matching the page padding tokens.
TestCase {
    id: root

    name: "ParityResponsive"
    visible: true
    width: 1280
    height: 800

    readonly property var formFactors: [
        { id: "desktop", width: 1280, height: 800 },
        { id: "tablet", width: 834, height: 1112 },
        { id: "mobile", width: 390, height: 844 }
    ]

    readonly property var routes: [
        { id: "home", route: "/", pageFile: "HomePage.qml" },
        { id: "lucy", route: "/models/lucy", pageFile: "LucyModelPage.qml" },
        { id: "restyle", route: "/models/lucy-restyle", pageFile: "RestyleModelPage.qml" },
        { id: "tryon", route: "/models/lucy-vton", pageFile: "TryOnModelPage.qml" },
        { id: "studio", route: "/studio", pageFile: "PresetLibraryPage.qml" },
        { id: "keys", route: "/api-keys", pageFile: "AccessKeysPage.qml" },
        { id: "usage", route: "/usage", pageFile: "UsagePage.qml" },
        { id: "billing", route: "/billing", pageFile: "BillingPage.qml" },
        { id: "auth", route: "/auth", pageFile: "AuthPage.qml" }
    ]

    function init() {
        App.currentRoute = "/"
        App.sidebarCollapsed = false
        App.mobileSidebarOpen = false
        App.activeDialog = ""
        App.dialogData = null
        App.lastDialogData = null
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-2.6"
        App.maintenanceMode = false
        App.updateAvailable = false
        App.windowWidth = 1280
        App.windowHeight = 800
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
        Auth.authenticated = false
        Auth.profile = null
        Auth.ready = true
        Session.active = false
        Session.stateName = "idle"
        Session.prompt = ""
        Session.referenceImage = ""
        Session.fastHd = false
        Media.sourceActive = false
        Media.sourceType = "none"
        Media.lastError = ""
    }

    function cleanup() {
        App.activeDialog = ""
        App.dialogData = null
        App.mobileSidebarOpen = false
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
        Session.active = false
    }

    function createMainWindow(ff) {
        const component = Qt.createComponent("../../qml/main.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        if (component.status !== Component.Ready)
            return null
        const win = createTemporaryObject(component, null)
        if (win === null)
            return null
        win.minimumWidth = 0
        win.minimumHeight = 0
        win.width = ff.width
        win.height = ff.height
        App.windowWidth = ff.width
        App.windowHeight = ff.height
        Platform.mobile = ff.id === "mobile"
        waitForRendering(win.contentItem)
        return win
    }

    function activateRoute(win, route) {
        App.currentRoute = route
        for (let attempt = 0; attempt < 40; ++attempt) {
            waitForRendering(win.contentItem)
            if (win.routerItem !== null && win.routerItem.pageStatus === Component.Ready)
                return true
        }
        return false
    }

    function shellContentSurface(win) {
        if (win === null || win.routerItem === null || win.routerItem.parent === null)
            return null
        return win.routerItem.parent.parent
    }

    function isScrollBar(item) {
        return item !== null && item !== undefined
                && String(item.toString()).indexOf("ScrollBar") >= 0
    }

    function isFlickable(item) {
        return item !== null && item !== undefined
                && item.contentWidth !== undefined
                && item.flickableDirection !== undefined
    }

    function childrenOf(item) {
        if (item === null || item === undefined || item.children === undefined)
            return []
        return item.children
    }

    function firstFlickable(item) {
        const children = root.childrenOf(item)
        for (let index = 0; index < children.length; ++index) {
            const child = children[index]
            if (root.isFlickable(child) && !root.isScrollBar(child))
                return child
            const nested = root.firstFlickable(child)
            if (nested !== null)
                return nested
        }
        return null
    }

    function firstContentChild(item) {
        const children = root.childrenOf(item)
        for (let index = 0; index < children.length; ++index) {
            if (!root.isScrollBar(children[index]))
                return children[index]
        }
        return null
    }

    function scrollViewOf(item) {
        const children = root.childrenOf(item)
        for (let index = 0; index < children.length; ++index) {
            const child = children[index]
            if (child.contentWidth !== undefined && child.padding !== undefined
                    && String(child.toString()).indexOf("ScrollView") >= 0)
                return child
            const nested = root.scrollViewOf(child)
            if (nested !== null)
                return nested
        }
        return null
    }

    // The page-level ColumnLayout that carries the gutters. Flickables wrap their
// content in a plain QQuickItem (and the home page adds one more wrapper), so
// descend through plain items until the layout appears. Grid-based surfaces
// (the model workspace) carry their gutter on the ScrollView padding instead
// and deliberately return null here.
    function contentColumnOf(page) {
        let node = root.firstContentChild(root.firstFlickable(page))
        for (let depth = 0; node !== null && depth < 4; ++depth) {
            const className = String(node.toString())
            if (className.indexOf("QQuickItem(") !== 0)
                return className.indexOf("ColumnLayout") >= 0 ? node : null
            node = root.firstContentChild(node)
        }
        return null
    }

    function expectedPagePadding() {
        if (App.windowWidth < Metrics.mobileBreakpoint)
            return Metrics.pagePaddingMobile
        if (App.windowWidth >= Metrics.wideBreakpoint)
            return Metrics.pagePaddingWide
        return Metrics.pagePadding
    }

    function rectIn(item, space) {
        const point = item.mapToItem(space, 0, 0)
        return {
            x: point.x, y: point.y, width: item.width, height: item.height,
            right: point.x + item.width, bottom: point.y + item.height
        }
    }

    function hasFlickableAncestor(item, page) {
        let parent = item.parent
        while (parent !== null && parent !== page) {
            if (root.isFlickable(parent))
                return true
            parent = parent.parent
        }
        return false
    }

    // Layout-driven content must stay inside the page viewport; scrolled
    // content is exempt because its own Flickable owns the overflow.
    function assertNoHorizontalOverflow(item, page, context) {
        if (item === null || item === undefined || !item.visible)
            return
        const children = root.childrenOf(item)
        if (children.length === 0)
            return
        if (!root.isScrollBar(item) && !root.hasFlickableAncestor(item, page)) {
            const rect = root.rectIn(item, page)
            verify(rect.x >= -1 && rect.right <= page.width + 1,
                   context + ": layout content overflows horizontally: "
                   + JSON.stringify({ left: Math.round(rect.x), right: Math.round(rect.right) })
                   + " in width " + Math.round(page.width))
        }
        for (let index = 0; index < children.length; ++index)
            root.assertNoHorizontalOverflow(children[index], page, context)
    }

    function assertScrollersHorizontal(item, context) {
        if (item === null || item === undefined)
            return
        const children = root.childrenOf(item)
        if (root.isFlickable(item) && !root.isScrollBar(item)
                && item.flickableDirection === Flickable.VerticalFlick) {
            verify(item.contentWidth <= item.width + 1,
                   context + ": vertical scroller scrolls horizontally: "
                   + item.contentWidth + " > " + item.width)
        }
        for (let index = 0; index < children.length; ++index)
            root.assertScrollersHorizontal(children[index], context)
    }

    // Every column-based page keeps its content column on the form-factor
    // gutter and inside the page viewport, matching the pagePadding ladder the
    // pages declare. Grid-based surfaces assert their ScrollView padding in
    // their route branch instead.
    function assertPageGutter(page, context) {
        const column = root.contentColumnOf(page)
        if (column === null)
            return
        const padding = root.expectedPagePadding()
        verify(column.x >= padding - 1,
               context + ": gutter " + Math.round(column.x) + " below the "
               + padding + " px form-factor padding")
        verify(column.x + column.width <= page.width - padding + 1,
               context + ": content column escapes the right gutter: "
               + Math.round(column.x + column.width) + " in " + Math.round(page.width))
    }

    function assertRouteLayout(ff, page, routeTag) {
        const context = ff.id + "/" + routeTag
        root.assertPageGutter(page, context)
        root.assertNoHorizontalOverflow(page, page, context)
        root.assertScrollersHorizontal(page, context)

        const padding = root.expectedPagePadding()
        const compact = App.windowWidth < Metrics.mobileBreakpoint

        if (routeTag === "home") {
            compare(page.windowCompact, App.windowWidth < Metrics.breakpointSm, context)
            compare(page.windowNarrow, compact, context)
            compare(page.windowSideBySide, App.windowWidth >= Metrics.tabletBreakpoint, context)
            compare(page.pagePadding, padding, context + ": page padding token")
            const expectedModelColumns = App.windowWidth < Metrics.mobileBreakpoint ? 1
                                  : App.windowWidth < Metrics.tabletBreakpoint ? 2 : 3
            compare(page.modelColumns, expectedModelColumns, context + ": model columns")
            compare(page.modelCardRepeater.count, 3, context + ": model card count")
            for (let index = 0; index < page.modelCardRepeater.count; ++index) {
                const card = page.modelCardRepeater.itemAt(index)
                verify(card !== null && card.width > 0, context + ": card " + index)
                if (card !== null) {
                    const rect = root.rectIn(card, page.flickable)
                    verify(rect.x >= -1 && rect.right <= page.flickable.width + 1,
                           context + ": card " + index + " overflows the viewport")
                }
            }
            compare(page.footer.compact, page.footer.width < Metrics.breakpointSm,
                    context + ": footer compaction")
            const heroGrid = page.showcase.parent
            compare(heroGrid.columns, App.windowWidth >= Metrics.tabletBreakpoint ? 2 : 1,
                    context + ": hero columns")
        } else if (routeTag === "lucy" || routeTag === "restyle" || routeTag === "tryon") {
            const workspace = page.workspaceItem
            verify(workspace !== null, context + ": workspace missing")
            if (workspace === null)
                return
            compare(workspace.compact, workspace.width < Metrics.mobileBreakpoint,
                    context + ": workspace compaction")
            const realtime = workspace.realtimeItem
            verify(realtime !== null, context + ": realtime surface missing")
            if (realtime === null)
                return
            compare(realtime.splitControls, App.windowWidth >= Metrics.desktopBreakpoint,
                    context + ": workspace column split")
            const scroll = root.scrollViewOf(realtime)
            verify(scroll !== null, context + ": workspace scroller missing")
            if (scroll !== null)
                compare(scroll.padding, padding, context + ": workspace padding ladder")
            const stage = realtime.stageItem
            const controls = realtime.controlItem
            const presets = realtime.presetItem
            verify(stage !== null && controls !== null && presets !== null,
                   context + ": workspace surfaces missing")
            for (const surface of [stage, controls, presets]) {
                const rect = root.rectIn(surface, realtime)
                verify(rect.x >= -1 && rect.right <= realtime.width + 1,
                       context + ": workspace surface overflows: " + JSON.stringify({
                           left: Math.round(rect.x), right: Math.round(rect.right),
                           width: Math.round(realtime.width)
                       }))
            }
            compare(stage.compact, stage.width < Metrics.mobileBreakpoint,
                    context + ": stage compaction")
        } else if (routeTag === "studio") {
            compare(page.windowNarrowLayout, App.windowWidth < Metrics.tabletBreakpoint,
                    context + ": library/preview columns")
            compare(page.windowCompact, compact, context + ": page compaction")
            compare(page.pagePadding, padding, context + ": page padding token")
        } else if (routeTag === "billing") {
            compare(page.windowCompact, compact, context + ": page compaction")
            compare(page.pagePadding, padding, context + ": page padding token")
            const selector = page.packageSelector
            verify(selector !== null, context + ": package selector missing")
            if (selector !== null) {
                const expected = selector.width < Metrics.mobileBreakpoint ? 1
                              : selector.width < Metrics.tabletBreakpoint ? 2 : 3
                compare(selector.packageColumns, expected, context + ": package columns")
            }
        } else if (routeTag === "keys" || routeTag === "usage" || routeTag === "auth") {
            compare(page.windowCompact, compact, context + ": page compaction")
            compare(page.pagePadding, padding, context + ": page padding token")
        }
    }

    function test_owned_routes_at_every_form_factor_data() {
        const rows = []
        for (let index = 0; index < routes.length; ++index) {
            for (let ffIndex = 0; ffIndex < formFactors.length; ++ffIndex)
                rows.push({ tag: routes[index].id + "_" + formFactors[ffIndex].id,
                            route: routes[index], ff: formFactors[ffIndex] })
        }
        return rows
    }

    function test_owned_routes_at_every_form_factor(data) {
        App.currentRoute = "/"
        const win = root.createMainWindow(data.ff)
        if (win === null)
            return
        const tag = data.tag
        verify(root.activateRoute(win, data.route.route), tag + ": route did not finish loading")
        const page = win.pageItem
        verify(page !== null, tag + ": page missing")
        if (page === null) {
            win.destroy()
            return
        }
        compare(win.routerItem.loadedPageSource, data.route.pageFile,
               tag + ": router loaded the wrong page source")
        const surface = root.shellContentSurface(win)
        verify(surface !== null, tag + ": content surface missing")
        if (surface !== null) {
            const rect = root.rectIn(page, surface)
            verify(rect.x >= -1 && rect.y >= -1 && rect.right <= surface.width + 1
                   && rect.bottom <= surface.height + 1,
                   tag + ": page escapes its viewport: " + JSON.stringify({
                       left: Math.round(rect.x), top: Math.round(rect.y),
                       right: Math.round(rect.right), bottom: Math.round(rect.bottom),
                       width: Math.round(surface.width), height: Math.round(surface.height)
                   }))
        }
        root.assertRouteLayout(data.ff, page, data.route.id)
        win.destroy()
    }
}