import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

TestCase {
    id: root

    name: "Stage6VisualLayout"
    visible: true
    width: 1280
    height: 800

    readonly property var formFactors: [
        { id: "desktop", width: 1280, height: 800 },
        { id: "tablet", width: 834, height: 1112 },
        { id: "mobile", width: 390, height: 844 }
    ]

    // Every stage-6 capture state in stage6-states.json, with the router source
    // and root objectName the page must report once the route activates. The
    // ids are the manifest state ids (the <state> half of <formFactor>-<state>.png);
    // check_state_expectations.py keeps this table in parity with the manifest.
    readonly property var stage6Routes: [
        { id: "home", route: "/", pageFile: "HomePage.qml", pageName: "homePage" },
        { id: "model-lucy", route: "/models/lucy", pageFile: "LucyModelPage.qml", pageName: "lucyModelPage" },
        { id: "model-restyle", route: "/models/lucy-restyle", pageFile: "RestyleModelPage.qml", pageName: "restyleModelPage" },
        { id: "model-tryon", route: "/models/lucy-vton", pageFile: "TryOnModelPage.qml", pageName: "tryOnModelPage" },
        { id: "preset-studio", route: "/studio", pageFile: "PresetLibraryPage.qml", pageName: "" },
        { id: "access-keys", route: "/api-keys", pageFile: "AccessKeysPage.qml", pageName: "accessKeysPage" },
        { id: "usage", route: "/usage", pageFile: "UsagePage.qml", pageName: "usagePage" },
        { id: "billing", route: "/billing", pageFile: "BillingPage.qml", pageName: "billingPage" },
        { id: "auth", route: "/auth", pageFile: "AuthPage.qml", pageName: "authPage" },
        { id: "global-dialogs", route: "/", pageFile: "HomePage.qml", pageName: "homePage" }
    ]

    // Mirror of tests/visual/approved-defects.json. The JSON register is the
    // source of truth; check_state_expectations.py proves this table agrees
    // with it, and the register audit below re-verifies every entry against
    // live geometry so a stale entry cannot pass unnoticed.
    readonly property var approvedRegister: [
        {
            id: "ACCESS_KEYS_ACTION_ROW_ZERO_WIDTH",
            status: "fixed",
            formFactor: "desktop",
            captureFile: "desktop-access-keys.png",
            surface: "qml/pages/AccessKeysPage.qml",
            matchPattern: "action row missing or zero-size"
        },
    ]

    // Failure ledger: verifyTracked() forwards to the real verify(), so every
    // failure is still reported by QtTest, and additionally records the key so
    // the register audit can classify it. Nothing here suppresses assertions.
    property var failureLedger: []

    function recordFailure(key, detail) {
        for (let index = 0; index < failureLedger.length; ++index) {
            if (failureLedger[index].key === key && failureLedger[index].detail === detail)
                return
        }
        failureLedger.push({ key: key, detail: detail })
    }

    // Assertion helper with the same strength as verify(); it records the
    // failure under the given register key when one applies.
    function verifyTracked(condition, key, message) {
        if (!condition && key.length > 0)
            recordFailure(key, message)
        verify(condition, message)
    }

    function registerEntry(id) {
        for (let index = 0; index < approvedRegister.length; ++index) {
            if (approvedRegister[index].id === id)
                return approvedRegister[index]
        }
        return null
    }

    // Classify a recorded failure against the register: explicit key match
    // first, then the entry's matchPattern against the failure message.
    function classifyFailure(key, detail) {
        if (key.length > 0) {
            const entry = registerEntry(key)
            return entry !== null ? entry : null
        }
        for (let index = 0; index < approvedRegister.length; ++index) {
            const entry = approvedRegister[index]
            if (entry.matchPattern !== undefined && entry.matchPattern.length > 0) {
                let pattern = null
                try {
                    pattern = new RegExp(entry.matchPattern)
                } catch (error) {
                    pattern = null
                }
                if (pattern !== null && pattern.test(detail))
                    return entry
            }
        }
        return null
    }

    function isRegisteredFailure(key) {
        for (let index = 0; index < failureLedger.length; ++index) {
            if (failureLedger[index].key === key)
                return true
        }
        return false
    }

    readonly property var routeSpecs: [
        { id: "home", route: "/" },
        { id: "lucy", route: "/models/lucy" },
        { id: "studio", route: "/studio" },
        { id: "billing", route: "/billing" }
    ]

    readonly property var dialogSpecs: [
        {
            id: "confirm",
            source: "../../qml/components/ConfirmDialog.qml",
            heightRule: "margin",
            properties: {
                title: "Delete a preset with a deliberately long responsive title",
                message: "This confirmation exercises wrapping and bounded actions. Its content must remain inside the dialog at every supported form factor.",
                destructive: true
            }
        },
        {
            id: "contact",
            source: "../../qml/components/ContactDialog.qml",
            heightRule: "percent",
            properties: {
                firstName: "Ada",
                lastName: "Lovelace",
                companyName: "Analytical Engines",
                message: "A sufficiently long support message used to exercise the scrollable contact form.",
                validationAttempted: true
            }
        },
        {
            id: "preset-editor",
            source: "../../qml/studio/PresetEditorDialog.qml",
            heightRule: "percent",
            properties: {
                nameValue: "Responsive visual test preset",
                promptValue: "Use a detailed prompt whose controls and helper text wrap without forcing the preset editor beyond the available window.",
                noteValue: "Local-only layout verification note.",
                validationAttempted: true
            }
        },
        {
            id: "add-credits",
            source: "../../qml/billing/AddCreditsDialog.qml",
            heightRule: "margin",
            properties: { }
        }
    ]

    Component {
        id: dialogHostComponent

        Controls.ApplicationWindow {
            visible: true
            color: Colors.background
        }
    }

    Component { id: drawerComponent; MobileDrawer { } }
    Component { id: gridComponent; PresetGrid { } }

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

    function formFactorRows() {
        const rows = []
        for (let index = 0; index < formFactors.length; ++index) {
            const ff = formFactors[index]
            rows.push({ tag: ff.id, ff: ff })
        }
        return rows
    }

    function matrixRows(specs) {
        const rows = []
        for (let specIndex = 0; specIndex < specs.length; ++specIndex) {
            const spec = specs[specIndex]
            for (let ffIndex = 0; ffIndex < formFactors.length; ++ffIndex) {
                const ff = formFactors[ffIndex]
                const row = { tag: spec.id + "_" + ff.id, ff: ff }
                for (const key in spec)
                    row[key] = spec[key]
                rows.push(row)
            }
        }
        return rows
    }

    function createMainWindow(ff) {
        const component = Qt.createComponent("../../qml/main.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        if (component.status !== Component.Ready)
            return null
        const win = createTemporaryObject(component, null)
        verify(win !== null)
        if (win === null)
            return null
        win.minimumWidth = 0
        win.minimumHeight = 0
        win.width = ff.width
        win.height = ff.height
        App.windowWidth = ff.width
        App.windowHeight = ff.height
        waitForRendering(win.contentItem)
        return win
    }

    function shellContentSurface(win) {
        if (win === null || win.routerItem === null || win.routerItem.parent === null)
            return null
        return win.routerItem.parent.parent
    }

    // Touch minimums per form factor: mobile 44, tablet 24, desktop 32.
    function minimumTargetFor(formFactorId) {
        if (formFactorId === "mobile")
            return Metrics.minimumTouchTarget
        if (formFactorId === "desktop")
            return Metrics.desktopTargetMin
        return Metrics.minimumTargetSize
    }

    // Activate a route on an existing window and wait for the router loader.
    function activateRoute(win, route) {
        App.currentRoute = route
        for (let attempt = 0; attempt < 40; ++attempt) {
            waitForRendering(win.contentItem)
            if (win.routerItem !== null && win.routerItem.pageStatus === Component.Ready)
                return true
        }
        return false
    }

    function rectIn(item, coordinateSpace) {
        let point
        if (item instanceof Controls.Dialog)
            point = Qt.point(item.x, item.y)
        else
            point = item.mapToItem(coordinateSpace, 0, 0)
        return {
            x: point.x,
            y: point.y,
            width: item.width,
            height: item.height,
            right: point.x + item.width,
            bottom: point.y + item.height
        }
    }

    function verifyNote(condition, message) {
        if (!condition)
            recordFailure("", message)
        verify(condition, message)
    }

    function verifyFits(item, bounds, context) {
        verifyNote(item !== null && bounds !== null, context + ": missing geometry")
        if (item === null || bounds === null)
            return
        const rect = rectIn(item, bounds)
        verifyNote(isFinite(rect.x) && isFinite(rect.y) && isFinite(rect.width) && isFinite(rect.height),
               context + ": non-finite geometry")
        verifyNote(rect.width > 0 && rect.height > 0, context + ": empty geometry")
        verifyNote(rect.x >= -1 && rect.y >= -1,
               context + ": escapes top/left intended bounds: " + JSON.stringify(rect))
        verifyNote(rect.right <= bounds.width + 1 && rect.bottom <= bounds.height + 1,
               context + ": escapes bottom/right intended bounds: " + JSON.stringify(rect)
               + " within " + bounds.width + "x" + bounds.height)
    }

    function verifyHorizontalFits(item, bounds, context) {
        verifyNote(item !== null && bounds !== null, context + ": missing horizontal geometry")
        if (item === null || bounds === null)
            return
        const rect = rectIn(item, bounds)
        verifyNote(isFinite(rect.x) && isFinite(rect.width), context + ": non-finite horizontal geometry")
        verifyNote(rect.width > 0, context + ": empty horizontal geometry")
        verifyNote(rect.x >= -1 && rect.right <= bounds.width + 1,
               context + ": horizontal overflow: " + JSON.stringify(rect)
               + " within width " + bounds.width)
    }

    function assertScrollersContained(item, context) {
        if (item === null || item === undefined || !item.visible)
            return
        if (item.contentWidth !== undefined && item.contentHeight !== undefined
                && item.flickableDirection !== undefined) {
            const label = context + "/" + (item.objectName.length > 0 ? item.objectName : "flickable")
            verifyNote(isFinite(item.contentWidth) && isFinite(item.contentHeight),
                   label + ": non-finite content geometry")
            if (item.flickableDirection === Flickable.VerticalFlick) {
                verifyNote(item.contentWidth <= item.width + 1,
                       label + ": vertical scroller has horizontal overflow: "
                       + item.contentWidth + " > " + item.width)
            }
            if (item.contentWidth > item.width + 1 || item.contentHeight > item.height + 1) {
                verifyNote(item.clip, label + ": overflowing content is not clipped to its intended viewport")
            }
        }
        for (let index = 0; index < item.children.length; ++index)
            assertScrollersContained(item.children[index], context)
    }

    function isInteractive(item) {
        if (item.Accessible === undefined || item.Accessible === null)
            return false
        const role = item.Accessible.role
        return role === Accessible.Button || role === Accessible.RadioButton
                || role === Accessible.CheckBox || role === Accessible.Switch
                || role === Accessible.PageTab
    }

    function assertInteractiveLayout(item, bounds, context, minimumTarget) {
        if (item === null || item === undefined || !item.visible)
            return
        if (isInteractive(item)) {
            const label = context + "/" + (item.Accessible.name.length > 0
                                           ? item.Accessible.name : item.objectName)
            verifyHorizontalFits(item, bounds, label)
            if (item.enabled !== false) {
                verifyNote(item.width >= minimumTarget && item.height >= minimumTarget,
                       label + ": target below " + minimumTarget + " px: "
                       + item.width + "x" + item.height)
            }
        }
        for (let index = 0; index < item.children.length; ++index)
            assertInteractiveLayout(item.children[index], bounds, context, minimumTarget)
    }

    function findByObjectName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.objectName === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findByObjectName(item.children[index], name)
            if (match !== null)
                return match
        }
        return null
    }

    function findByAccessibleName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible !== null
                && item.Accessible.name === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findByAccessibleName(item.children[index], name)
            if (match !== null)
                return match
        }
        return null
    }

    function findMobileDrawer(item) {
        if (item === null || item === undefined)
            return null
        if (item.mobile === true && item.open !== undefined && item.children.length >= 2)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findMobileDrawer(item.children[index])
            if (match !== null)
                return match
        }
        return null
    }

    function samplePresets() {
        return [
            { id: "alpha", name: "Alpha", prompt: "Studio lighting" },
            { id: "bravo", name: "Bravo", prompt: "Cyberpunk city" },
            { id: "charlie", name: "Charlie", prompt: "Film noir" },
            { id: "delta", name: "Delta", prompt: "Clay animation" },
            { id: "echo", name: "Echo", prompt: "Denim garment" },
            { id: "foxtrot", name: "Foxtrot", prompt: "Anime portrait" }
        ]
    }

    function test_representative_routes_data() {
        return matrixRows(routeSpecs)
    }

    function test_representative_routes(data) {
        App.currentRoute = data.route
        const win = createMainWindow(data.ff)
        if (win === null)
            return
        const tag = data.tag
        verify(win.routerItem !== null, tag + ": router missing")
        compare(win.routerItem.pageStatus, Component.Ready, tag + ": route did not finish loading")
        verify(win.pageItem !== null, tag + ": page missing")
        if (win.pageItem === null) {
            win.destroy()
            return
        }

        const surface = shellContentSurface(win)
        verify(surface !== null, tag + ": content surface missing")
        compare(surface.clip, true, tag + ": shell must clip page content to its own viewport")
        verifyFits(win.pageItem, surface, tag + ": page viewport")
        assertScrollersContained(win.pageItem, tag)

        const page = win.pageItem
        if (data.id === "home") {
            compare(page.windowSideBySide, App.windowWidth >= Metrics.tabletBreakpoint, tag)
            compare(page.windowNarrow, App.windowWidth < Metrics.mobileBreakpoint, tag)
            compare(page.modelColumns, data.ff.id === "desktop" ? 3 : 1, tag + ": responsive model cards")
            verifyHorizontalFits(page.tryNowButton, page.flickable, tag + ": primary CTA")
            verifyHorizontalFits(page.apiGuideButton, page.flickable, tag + ": secondary CTA")
            compare(page.modelCardRepeater.count, 3, tag)
            for (let index = 0; index < page.modelCardRepeater.count; ++index)
                verifyHorizontalFits(page.modelCardRepeater.itemAt(index), page.flickable,
                                     tag + ": model card " + index)
        } else if (data.id === "lucy") {
            const workspace = page.workspaceItem
            verify(workspace !== null, tag + ": workspace missing")
            compare(workspace.compact, workspace.width < Metrics.mobileBreakpoint, tag)
            const realtime = workspace.realtimeItem
            verify(realtime !== null, tag + ": realtime surface missing")
            compare(realtime.splitControls, App.windowWidth >= Metrics.desktopBreakpoint,
                    tag + ": responsive workspace columns")
            verifyHorizontalFits(realtime.stageItem, realtime, tag + ": stage")
            verifyHorizontalFits(realtime.controlItem, realtime, tag + ": controls")
            verifyHorizontalFits(realtime.presetItem, realtime, tag + ": preset panel")
        } else if (data.id === "studio") {
            compare(page.windowNarrowLayout, App.windowWidth < Metrics.tabletBreakpoint,
                    tag + ": responsive library/preview columns")
            verify(page.resultCount >= 0 && page.totalCount >= 0, tag + ": preset model unavailable")
        } else if (data.id === "billing") {
            compare(page.windowCompact, App.windowWidth < Metrics.mobileBreakpoint, tag)
            const selector = page.packageSelector
            verify(selector !== null, tag + ": package selector missing")
            verifyHorizontalFits(selector, page, tag + ": package selector")
            const expectedColumns = selector.width < Metrics.mobileBreakpoint ? 1
                                    : selector.width < Metrics.tabletBreakpoint ? 2 : 3
            compare(selector.packageColumns, expectedColumns, tag + ": responsive package grid")
            compare(selector.packageColumns, data.ff.id === "desktop" ? 3 : 1, tag)
        }
        win.destroy()
    }

    function test_stage6_route_matrix_data() {
        return formFactorRows()
    }

    // Walk every stage-6 capture state in one shell per form factor and assert
    // route identity, page containment, and the per-page affordances the
    // desktop/access-keys capture state is expected to render.
    // Assert the UsageChart stays inside the Card that frames it and that its
    // horizontal scroller clips, which is the real containment boundary for
    // this chart (the page's own Flickable owns the vertical scroll).
    function assertChartContained(chart, page, context) {
        let host = chart.parent
        while (host !== null && host !== page
               && (host.Accessible === undefined || host.Accessible === null
                   || host.Accessible.role !== Accessible.Grouping))
            host = host.parent
        verify(host !== null && host !== page, context + ": chart has no grouping host (Card)")
        if (host === null || host === page)
            return
        const hostPoint = chart.mapToItem(host, 0, 0)
        const chartRight = hostPoint.x + chart.width
        const chartBottom = hostPoint.y + chart.height
        verify(chartRight <= host.width + 1 && chartBottom <= host.height + 1,
               context + ": chart escapes its card: " + JSON.stringify({
                   right: chartRight, bottom: chartBottom,
                   hostWidth: host.width, hostHeight: host.height
               }))
        verify(chart.width <= host.width + 1, context + ": chart wider than its card")
        verifyHorizontalFits(host, page, context + ": chart card")
        const scroller = findByObjectName(chart, "usageChartScroll")
        const canvas = findByObjectName(chart, "usageChartCanvas")
        if (scroller !== null && canvas !== null) {
            compare(scroller.clip, true, context + ": chart scroller must clip its canvas")
            compare(scroller.contentWidth, canvas.width, context + ": scroller content width mismatch")
            compare(scroller.contentHeight, canvas.height, context + ": scroller content height mismatch")
            if (canvas.width > scroller.width + 1)
                verify(scroller.contentWidth > scroller.width + 1,
                       context + ": wide canvas is not scrollable in its viewport")
        }
    }

    function test_stage6_route_matrix(data) {
        App.currentRoute = "/"
        const win = createMainWindow(data.ff)
        if (win === null)
            return
        const tag = data.tag + "_route_matrix"
        const surface = shellContentSurface(win)
        verify(surface !== null, tag + ": content surface missing")
        if (surface === null) {
            win.destroy()
            return
        }
        const minimumTarget = minimumTargetFor(data.ff.id)

        for (let index = 0; index < stage6Routes.length; ++index) {
            const spec = stage6Routes[index]
            const routeTag = tag + "/" + spec.id
            verify(activateRoute(win, spec.route), routeTag + ": route did not finish loading")
            compare(win.routerItem.loadedPageSource, spec.pageFile,
                   routeTag + ": router loaded the wrong page source")
            const page = win.pageItem
            verify(page !== null, routeTag + ": page missing")
            if (page === null)
                continue
            if (spec.pageName.length > 0)
                compare(page.objectName, spec.pageName, routeTag + ": route identity mismatch")
            verifyFits(page, surface, routeTag + ": page viewport")

            if (spec.id === "access-keys") {
                compare(page.windowCompact, App.windowWidth < Metrics.mobileBreakpoint,
                        routeTag + ": responsive page mode")
                // The license action row must render at non-zero size on every
                // form factor; desktop-access-keys.png captured it collapsed.
                // Registered as ACCESS_KEYS_ACTION_ROW_ZERO_WIDTH.
                const refresh = findByObjectName(page, "accessKeysRefreshButton")
                const activate = findByObjectName(page, "accessKeysActivateButton")
                verifyTracked(refresh !== null && refresh.width > 0 && refresh.height > 0,
                              "ACCESS_KEYS_ACTION_ROW_ZERO_WIDTH",
                              routeTag + ": Revalidate action row missing or zero-size (width="
                              + (refresh !== null ? refresh.width : -1) + ")")
                verifyTracked(activate !== null && activate.width > 0 && activate.height > 0,
                              "ACCESS_KEYS_ACTION_ROW_ZERO_WIDTH",
                              routeTag + ": Activate license action row missing or zero-size (width="
                              + (activate !== null ? activate.width : -1) + ")")
                if (refresh !== null && refresh.width > 0) {
                    verify(refresh.width >= minimumTarget && refresh.height >= minimumTarget,
                           routeTag + ": Revalidate target below " + minimumTarget + " px")
                    verify(activate.width >= minimumTarget && activate.height >= minimumTarget,
                           routeTag + ": Activate license target below " + minimumTarget + " px")
                }
            } else if (spec.id === "usage") {
                const chart = findByObjectName(page, "usageChart")
                verify(chart !== null, routeTag + ": usage chart missing")
                if (chart !== null) {
                    compare(chart.periodCount, 2, routeTag + ": stub ledger periods")
                    compare(chart.maximumValue, 4, routeTag + ": stub ledger maximum")
                    assertChartContained(chart, page, routeTag + ": chart")
                    assertScrollersContained(page, routeTag + ": page scroller clipping")
                }
            } else if (spec.id === "billing") {
                compare(page.windowCompact, App.windowWidth < Metrics.mobileBreakpoint,
                        routeTag + ": responsive page mode")
                const selector = page.packageSelector
                verify(selector !== null, routeTag + ": package selector missing")
                verifyHorizontalFits(selector, page, routeTag + ": package selector")
            } else if (spec.id === "global-dialogs") {
                // The update dialog is the state this capture records.
                // The shell loads dialogs through a Loader that only populates
                // inside the full application runtime; under qmltestrunner that
                // path never materialises (verified in isolation), so this
                // state asserts the native dialog component and its responsive
                // geometry the same way the other dialog states do, and the
                // shell integration stays with the human-reviewed capture
                // (desktop/tablet/mobile-global-dialogs.png).
                App.activeDialog = ""
                App.maintenanceMode = false
                App.updateAvailable = false
                const dialogComponent = Qt.createComponent("../../qml/components/UpdateDialog.qml")
                compare(dialogComponent.status, Component.Ready,
                       String(dialogComponent.errorString()))
                if (dialogComponent.status === Component.Ready) {
                    const updateDialog = createTemporaryObject(dialogComponent, win.contentItem)
                    verify(updateDialog !== null, routeTag + ": update dialog component failed")
                    if (updateDialog !== null) {
                        updateDialog.enter = null
                        updateDialog.exit = null
                        updateDialog.open()
                        tryVerify(function() { return updateDialog.opened }, 2000,
                                  routeTag + ": update dialog did not open")
                        waitForRendering(win.contentItem)
                        verifyFits(updateDialog, win.contentItem,
                                   routeTag + ": update dialog frame")
                        verify(updateDialog.width <= win.contentItem.width - Metrics.spacing2xl + 1,
                               routeTag + ": update dialog horizontal safe margin")
                        verify(updateDialog.height <= win.contentItem.height - Metrics.spacing2xl + 1,
                               routeTag + ": update dialog vertical safe margin")
                        assertScrollersContained(updateDialog.contentItem, routeTag + ": dialog")
                        assertInteractiveLayout(updateDialog.contentItem, updateDialog.contentItem,
                                                routeTag, minimumTargetFor(data.ff.id))
                        updateDialog.close()
                        tryVerify(function() { return !updateDialog.opened }, 2000,
                                  routeTag + ": update dialog did not close")
                    }
                }
            } else if (spec.id === "restyle" || spec.id === "tryon" || spec.id === "model-lucy") {
                const workspace = page.workspaceItem
                verify(workspace !== null, routeTag + ": workspace missing")
                if (workspace !== null) {
                    compare(workspace.compact, workspace.width < Metrics.mobileBreakpoint,
                            routeTag + ": responsive workspace mode")
                    const realtime = workspace.realtimeItem
                    if (realtime !== null) {
                        compare(realtime.splitControls, App.windowWidth >= Metrics.desktopBreakpoint,
                                routeTag + ": responsive workspace columns")
                        verifyHorizontalFits(realtime.stageItem, realtime, routeTag + ": stage")
                        verifyHorizontalFits(realtime.controlItem, realtime, routeTag + ": controls")
                        verifyHorizontalFits(realtime.presetItem, realtime, routeTag + ": preset panel")
                    }
                }
            } else if (spec.id === "auth") {
                compare(page.windowCompact, App.windowWidth < Metrics.mobileBreakpoint,
                        routeTag + ": responsive page mode")
            } else if (spec.id === "preset-studio") {
                compare(page.windowNarrowLayout, App.windowWidth < Metrics.tabletBreakpoint,
                        routeTag + ": responsive library/preview columns")
                verify(page.resultCount >= 0 && page.totalCount >= 0,
                       routeTag + ": preset model unavailable")
            } else if (spec.id === "home") {
                compare(page.windowSideBySide, App.windowWidth >= Metrics.tabletBreakpoint, routeTag)
                compare(page.windowNarrow, App.windowWidth < Metrics.mobileBreakpoint, routeTag)
                verifyHorizontalFits(page.tryNowButton, page.flickable, routeTag + ": primary CTA")
                verifyHorizontalFits(page.apiGuideButton, page.flickable, routeTag + ": secondary CTA")
            }
        }
        win.destroy()
    }

    // Approved-defect register audit (1): every open entry must still
    // reproduce with the geometry the register records. This re-probes the
    // live UI instead of trusting the ledger, so a fixed-but-unremoved entry
    // is drift and fails loudly.
    function test_zzz_approved_defect_register_is_truthful() {
        verify(approvedRegister.length > 0, "approved register table is empty; nothing to audit")
        for (let index = 0; index < approvedRegister.length; ++index) {
            const entry = approvedRegister[index]
            const tag = "register/" + entry.id
            if (entry.status !== "open") {
                console.log(tag + ": status " + entry.status + ", skipping live re-probe")
                continue
            }
            if (entry.id === "ACCESS_KEYS_ACTION_ROW_ZERO_WIDTH") {
                App.currentRoute = "/api-keys"
                const component = Qt.createComponent("../../qml/main.qml")
                compare(component.status, Component.Ready, String(component.errorString()))
                const win = createTemporaryObject(component, null)
                win.minimumWidth = 0
                win.minimumHeight = 0
                win.width = 1280
                win.height = 800
                waitForRendering(win.contentItem)
                verify(activateRoute(win, "/api-keys"), tag + ": route did not load")
                const refresh = findByObjectName(win.pageItem, "accessKeysRefreshButton")
                const activate = findByObjectName(win.pageItem, "accessKeysActivateButton")
                verifyTracked(refresh !== null && refresh.width === 0,
                              entry.id, tag + ": Revalidate no longer collapses to zero width; "
                              + "the register entry must be re-reviewed and removed")
                verifyTracked(activate !== null && activate.width === 0,
                              entry.id, tag + ": Activate license no longer collapses to zero width; "
                              + "the register entry must be re-reviewed and removed")
                win.destroy()
            }
        }
    }

    // Approved-defect register audit (2): every recorded failure must map to
    // an open register entry. A failure with no entry is an unregistered
    // regression and must fail here as well as in its own assertion.
    function test_zzz_no_unregistered_visual_regressions() {
        const unregistered = []
        for (let index = 0; index < failureLedger.length; ++index) {
            const failure = failureLedger[index]
            const entry = classifyFailure(failure.key, failure.detail)
            if (entry === null) {
                unregistered.push((failure.key.length > 0 ? failure.key : "") + ": " + failure.detail)
                continue
            }
            verify(entry.status === "open",
                   entry.id + " is registered with status " + entry.status
                   + "; a classified failure must reference an open entry")
        }
        compare(unregistered.length, 0,
                "unregistered visual failure(s): " + unregistered.join(" | "))
        const keys = failureLedger.map(function(entry) {
            const registered = classifyFailure(entry.key, entry.detail)
            return registered !== null ? registered.id : "UNREGISTERED:" + entry.detail
        })
        console.log("register audit: " + failureLedger.length + " recorded failure(s), classified: "
                    + keys.join(", "))
    }

    function test_safe_area_shell_data() {
        return formFactorRows()
    }

    function test_safe_area_shell(data) {
        const insets = ({ top: 24, right: 12, bottom: 20, left: 10 })
        Platform.safeAreaInsets = insets
        App.currentRoute = "/"
        const win = createMainWindow(data.ff)
        if (win === null)
            return
        const tag = data.tag + "_safe_area"
        const mobile = data.ff.id === "mobile"
        compare(win.mobileLayout, mobile, tag)

        const headerRect = rectIn(win.headerItem, win.contentItem)
        const expectedX = mobile ? insets.left : insets.left + Metrics.sidebarWidth
        const expectedWidth = data.ff.width - expectedX - insets.right
        compare(headerRect.x, expectedX, tag + ": header left inset")
        compare(headerRect.y, insets.top, tag + ": header top inset")
        compare(headerRect.width, expectedWidth, tag + ": header right inset")
        compare(headerRect.height, Metrics.headerHeight, tag)

        if (!mobile) {
            const sidebarRect = rectIn(win.sidebarItem, win.contentItem)
            compare(sidebarRect.x, insets.left, tag + ": sidebar left inset")
            compare(sidebarRect.y, insets.top, tag + ": sidebar top inset")
            compare(sidebarRect.width, Metrics.sidebarWidth, tag)
            compare(sidebarRect.bottom, data.ff.height - insets.bottom, tag + ": sidebar bottom inset")
        } else {
            compare(win.sidebarItem.visible, false, tag)
        }

        const surface = shellContentSurface(win)
        const contentRect = rectIn(surface, win.contentItem)
        compare(contentRect.x, expectedX, tag + ": content left inset")
        compare(contentRect.y, insets.top + Metrics.headerHeight, tag + ": content top inset")
        compare(contentRect.width, expectedWidth, tag + ": content right inset")
        compare(contentRect.bottom, data.ff.height - insets.bottom, tag + ": content bottom inset")
        verifyFits(win.pageItem, surface, tag + ": safe page viewport")

        if (mobile) {
            App.mobileSidebarOpen = true
            waitForRendering(win.contentItem)
            const drawer = findMobileDrawer(win.contentItem)
            verify(drawer !== null, tag + ": drawer missing")
            compare(drawer.open, true, tag)
            verifyFits(drawer.children[1], drawer, tag + ": open drawer panel")
            App.mobileSidebarOpen = false
        }
        win.destroy()
    }

    function test_dialogs_fit_data() {
        return matrixRows(dialogSpecs)
    }

    function test_dialogs_fit(data) {
        // Simulate the device class the form factor names: the production
        // controls size their touch targets from Platform.mobile, so the
        // mobile row must run with Platform.mobile set or its touch minimum
        // cannot be exercised faithfully.
        Platform.mobile = data.ff.id === "mobile"
        const host = createTemporaryObject(dialogHostComponent, null, {
            width: data.ff.width,
            height: data.ff.height,
            minimumWidth: 0,
            minimumHeight: 0
        })
        verify(host !== null)
        if (host === null)
            return
        waitForRendering(host.contentItem)

        const component = Qt.createComponent(data.source)
        compare(component.status, Component.Ready, String(component.errorString()))
        if (component.status !== Component.Ready) {
            host.destroy()
            return
        }
        const dialog = createTemporaryObject(component, host.contentItem, data.properties)
        verify(dialog !== null, data.tag + ": dialog creation failed")
        if (dialog === null) {
            host.destroy()
            return
        }
        dialog.enter = null
        dialog.exit = null
        dialog.open()
        tryVerify(function() { return dialog.opened }, 2000, data.tag + ": dialog did not open")
        waitForRendering(host.contentItem)

        verify(dialog.width > 0 && dialog.height > 0, data.tag + ": empty dialog")
        verifyFits(dialog, host.contentItem, data.tag + ": dialog frame")
        verify(dialog.width <= host.contentItem.width - Metrics.spacing2xl + 1,
               data.tag + ": dialog horizontal safe margin")
        if (data.heightRule === "percent") {
            verify(dialog.height <= host.contentItem.height * 0.9 + 1,
                   data.tag + ": dialog exceeds 90 percent height")
        } else {
            verify(dialog.height <= host.contentItem.height - Metrics.spacing2xl + 1,
                   data.tag + ": dialog vertical safe margin")
        }
        assertScrollersContained(dialog.contentItem, data.tag)
        assertInteractiveLayout(dialog.contentItem, dialog.contentItem, data.tag,
                                minimumTargetFor(data.ff.id))

        if (data.id === "confirm") {
            compare(dialog.compactActions, dialog.width < 480, data.tag)
            const names = ["Cancel", "Confirm", "Close"]
            for (let index = 0; index < names.length; ++index) {
                const button = findByAccessibleName(dialog.contentItem, names[index])
                verify(button !== null, data.tag + ": missing " + names[index])
                verify(button.width >= Metrics.minimumTouchTarget
                       && button.height >= Metrics.minimumTouchTarget,
                       data.tag + ": confirmation target below touch minimum")
            }
        } else if (data.id === "contact") {
            compare(dialog.compact, dialog.width < 560, data.tag)
            const send = findByAccessibleName(dialog.contentItem, "Send message")
            verify(send !== null, data.tag + ": contact form has no submit action")
            if (send !== null)
                verify(send.width >= minimumTargetFor(data.ff.id)
                       && send.height >= minimumTargetFor(data.ff.id),
                       data.tag + ": contact submit target below form-factor minimum")
        } else if (data.id === "preset-editor") {
            compare(dialog.compact, dialog.dialogAvailableWidth < Metrics.breakpointSm, data.tag)
            const save = findByAccessibleName(dialog.contentItem, "Create preset")
            verify(save !== null, data.tag + ": preset editor has no create action")
            if (save !== null)
                verify(save.width >= minimumTargetFor(data.ff.id)
                       && save.height >= minimumTargetFor(data.ff.id),
                       data.tag + ": preset create target below form-factor minimum")
            // The model selector is a pills SegmentedControl whose segments
            // are the interactive targets for this dialog; the generic
            // interactive walk also covers it, but only through the form-factor
            // minimum, so measure the pills explicitly as well.
            const pills = []
            const collectPills = function(item) {
                if (item === null || item === undefined)
                    return
                if (item.Accessible !== undefined && item.Accessible !== null
                        && item.Accessible.role === Accessible.PageTab
                        && item.visible && item.height > 0)
                    pills.push(item)
                const entries = item.children !== undefined ? item.children : []
                for (let child of entries)
                    collectPills(child)
            }
            collectPills(dialog.contentItem)
            verify(pills.length > 0, data.tag + ": preset editor has no model selector pills")
            for (let index = 0; index < pills.length; ++index) {
                verify(pills[index].height >= minimumTargetFor(data.ff.id),
                       data.tag + ": model selector " + pills[index].Accessible.name
                       + " target below form-factor minimum ("
                       + pills[index].width + "x" + pills[index].height + ")")
            }
        } else if (data.id === "add-credits") {
            const close = findByObjectName(dialog.contentItem, "addCreditsCloseButton")
            verify(close !== null, data.tag + ": add-credits dialog has no close control")
            verify(close.width >= minimumTargetFor(data.ff.id)
                   && close.height >= minimumTargetFor(data.ff.id),
                   data.tag + ": add-credits close target below form-factor minimum")
        }

        dialog.close()
        tryVerify(function() { return !dialog.opened }, 2000, data.tag + ": dialog did not close")
        host.destroy()
    }

    function test_drawer_fits_data() {
        return formFactorRows()
    }

    function test_drawer_fits(data) {
        const drawer = createTemporaryObject(drawerComponent, root, {
            width: data.ff.width,
            height: data.ff.height,
            mobile: true,
            open: true
        })
        waitForRendering(drawer)
        compare(drawer.children.length >= 2, true, data.tag)
        const scrim = drawer.children[0]
        const panel = drawer.children[1]
        compare(panel.x, 0, data.tag)
        compare(panel.y, 0, data.tag)
        compare(panel.width, Math.min(288, data.ff.width), data.tag)
        compare(panel.height, data.ff.height, data.tag)
        verifyFits(panel, drawer, data.tag + ": drawer panel")
        verifyFits(scrim, drawer, data.tag + ": drawer scrim")
        assertScrollersContained(panel, data.tag + ": drawer")
        assertInteractiveLayout(panel, panel, data.tag + ": drawer", minimumTargetFor(data.ff.id))
    }

    function assertPresetGrid(grid, expectedColumns, context) {
        compare(grid.columnCount, expectedColumns, context + ": column count")
        verify(grid.columnCount >= 1 && grid.columnCount <= grid.maximumColumns, context)
        verify(grid.tileWidth >= grid.minimumTileWidth, context + ": tile narrower than preset minimum")
        verify(grid.tileHeight > 0, context + ": invalid tile height")
        const occupiedWidth = grid.columnCount * grid.tileWidth
                + (grid.columnCount - 1) * grid.spacing
        verify(occupiedWidth <= grid.width + 1,
               context + ": grid overflow: " + occupiedWidth + " > " + grid.width)

        const view = findByAccessibleName(grid, "Presets")
        verify(view !== null, context + ": grid view missing")
        compare(view.clip, true, context + ": grid viewport must clip delegates")
        for (let index = 0; index < view.count; ++index) {
            view.positionViewAtIndex(index, GridView.Contain)
            waitForRendering(view)
            const tile = view.itemAtIndex(index)
            verify(tile !== null, context + ": delegate " + index + " not instantiated")
            if (tile !== null) {
                verifyHorizontalFits(tile, view, context + ": tile " + index)
                verify(tile.width >= Metrics.minimumTouchTarget
                       && tile.height >= Metrics.minimumTouchTarget,
                       context + ": tile touch target " + index)
            }
        }
        assertInteractiveLayout(grid, grid, context, Metrics.minimumTargetSize)
    }

    function test_responsive_preset_grids_data() {
        return formFactorRows()
    }

    function test_responsive_preset_grids(data) {
        Platform.mobile = data.ff.id === "mobile"
        const contentWidth = data.ff.width - (data.ff.id === "mobile" ? 0 : Metrics.sidebarWidth)
        const grid = createTemporaryObject(gridComponent, root, {
            width: contentWidth,
            height: data.ff.height,
            presets: samplePresets(),
            showActions: true
        })
        waitForRendering(grid)
        grid.height = grid.implicitHeight
        waitForRendering(grid)
        assertPresetGrid(grid, data.ff.id === "desktop" ? 3 : data.ff.id === "tablet" ? 2 : 1,
                         data.tag + ": full grid")

        grid.compact = true
        grid.maximumColumns = data.ff.id === "mobile" ? 2 : 4
        waitForRendering(grid)
        grid.height = grid.implicitHeight
        waitForRendering(grid)
        assertPresetGrid(grid, data.ff.id === "mobile" ? 2 : 4, data.tag + ": compact grid")

        const compactMinimum = minimumTargetFor(data.ff.id)
        assertInteractiveLayout(grid, grid, data.tag + ": compact grid interactive", compactMinimum)
    }

    function test_touch_targets_data() {
        return formFactorRows()
    }

    function test_touch_targets(data) {
        App.currentRoute = "/"
        const win = createMainWindow(data.ff)
        if (win === null)
            return
        const tag = data.tag + "_targets"
        const page = win.pageItem
        verify(page !== null, tag)
        if (page === null) {
            win.destroy()
            return
        }

        const primaryMinimum = data.ff.id === "mobile" ? Metrics.minimumTouchTarget
                                : data.ff.id === "desktop" ? Metrics.desktopTargetMin
                                                           : Metrics.minimumTargetSize
        const ctaItems = [page.tryNowButton, page.apiGuideButton]
        for (let index = 0; index < ctaItems.length; ++index) {
            const item = ctaItems[index]
            verify(item.width >= primaryMinimum && item.height >= primaryMinimum,
                   tag + ": home CTA below " + primaryMinimum + " px")
        }

        const shellMinimum = data.ff.id === "desktop" ? Metrics.desktopTargetMin
                                                      : Metrics.minimumTargetSize
        const signIn = findByObjectName(win.headerItem, "signInButton")
        verify(signIn !== null && signIn.visible, tag + ": sign-in control missing")
        verify(signIn.width >= shellMinimum && signIn.height >= shellMinimum,
               tag + ": sign-in target below form-factor minimum")
        const sidebarButton = findByObjectName(win.headerItem, "mobileSidebarButton")
        verify(sidebarButton !== null, tag + ": sidebar button missing")
        compare(sidebarButton.visible, data.ff.id === "mobile", tag)
        if (sidebarButton.visible) {
            verify(sidebarButton.width >= Metrics.minimumTargetSize
                   && sidebarButton.height >= Metrics.minimumTargetSize,
                   tag + ": mobile sidebar target below absolute minimum")
        }

        // Realtime session CTA on the model workspace must meet the same
        // form-factor minimum as the shell controls.
        App.currentRoute = "/models/lucy"
        verify(activateRoute(win, "/models/lucy"), tag + ": workspace route did not load")
        const startRealtime = findByAccessibleName(win.pageItem, "Start realtime")
        verify(startRealtime !== null, tag + ": Start realtime control missing")
        if (startRealtime !== null) {
            verify(startRealtime.width >= primaryMinimum && startRealtime.height >= primaryMinimum,
                   tag + ": Start realtime target below " + primaryMinimum + " px")
            verifyHorizontalFits(startRealtime, win.pageItem, tag + ": Start realtime")
        }
        win.destroy()
    }
}
