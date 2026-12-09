import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "Stage5Accessibility"
    visible: true
    width: 1280
    height: 800

    Component { id: buttonComp; PrimaryButton {} }
    Component { id: switchComp; Switch {} }
    Component { id: segmentedComp; SegmentedControl {} }
    Component { id: sliderComp; BeforeAfterSlider {} }
    Component { id: composerComp; PromptComposer {} }
    Component { id: gridComp; PresetGrid {} }
    Component { id: accountMenuComp; AccountMenu {} }
    Component { id: confirmDialogComp; ConfirmDialog {} }
    Component { id: drawerComp; MobileDrawer {} }
    Component { id: maintenanceComp; MaintenanceView {} }
    Component { id: spyComp; SignalSpy {} }
    Component { id: itemComp; Item {} }
    Component { id: stageControlsComp; StageControls {} }
    Component { id: presetTileComp; PresetTile {} }
    Component { id: toastComp; ToastHost {} }
    Component { id: navItemComp; NavigationItem {} }
    Component { id: watermarkComp; WatermarkDialog {} }
    Component { id: idleComp; IdleDisconnectDialog {} }
    Component { id: appHeaderComp; AppHeader {} }
    Component {
        id: dialogHostComp
        Controls.ApplicationWindow {
            visible: true
            color: Colors.background
        }
    }

    function init() {
        App.currentRoute = "/"
        App.currentModel = ""
        App.currentSurface = "realtime"
        App.generationSurface = "realtime"
        App.currentVersion = "lucy-2.6"
        App.activeDialog = ""
        App.dialogData = null
        App.mobileSidebarOpen = false
        App.maintenanceMode = false
        App.maintenanceMessage = ""
        App.maintenanceUntil = ""
        App.quitCalls = 0
        App.notifications = []
        App.navigatedRoutes = []
        App.tenantValidated = false
        App.allowedModelIds = []
        App.setDeepLinkSchemes(["omegamorph"])
        Session.active = false
        Session.model = "lucy-2.6"
        Session.characterId = ""
        Session.prompt = ""
        Session.referenceImage = ""
        Session.enhancePrompt = false
        Session.fastHd = false
        Billing.reset()
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
        Platform.setDeepLinkSchemes(["omegamorph"])
        Platform.handledDeepLinks = []
        Platform.lastError = ""
        Platform.failNextOpen = false
    }

    function cleanup() {
        App.mobileSidebarOpen = false
        App.activeDialog = ""
        App.maintenanceMode = false
        Session.active = false
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
    }

    function findByAccessibleName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible.name === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findByAccessibleName(item.children[index], name)
            if (match !== null)
                return match
        }
        return null
    }

    function findSidebar(item) {
        if (item === null || item === undefined)
            return null
        if (typeof item.isActive === "function")
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findSidebar(item.children[index])
            if (match !== null)
                return match
        }
        return null
    }

    function popupOf(menu) {
        for (let index = 0; index < menu.data.length; ++index) {
            const entry = menu.data[index]
            if (entry !== null && entry.opened !== undefined && entry.count !== undefined)
                return entry
        }
        return null
    }

    function findDialog(item) {
        if (item === null || item === undefined)
            return null
        if (item instanceof Controls.Dialog)
            return item
        const entries = item.data !== undefined ? item.data
                : item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index) {
            const match = findDialog(entries[index])
            if (match !== null)
                return match
        }
        return null
    }

    function findByAccessibleRole(item, role) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible !== null && item.Accessible.role === role)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findByAccessibleRole(item.children[index], role)
            if (match !== null)
                return match
        }
        return null
    }

    function accessibleDialogSurface(dialog) {
        return findByAccessibleRole(dialog.contentItem, Accessible.Dialog)
    }

    function verifyTouchTarget(item, label) {
        verify(item !== null && item !== undefined, label + ": missing")
        verify(item.width >= Metrics.minimumTouchTarget
               && item.height >= Metrics.minimumTouchTarget,
               label + ": below mobile touch minimum: " + item.width + "x" + item.height)
    }

    function verifyContained(item, bounds, label) {
        verify(item !== null && item !== undefined && bounds !== null && bounds !== undefined,
               label + ": missing geometry")
        if (item === null || item === undefined || bounds === null || bounds === undefined)
            return
        const topLeft = item.mapToItem(bounds, 0, 0)
        const bottomRight = item.mapToItem(bounds, item.width, item.height)
        verify(topLeft.x >= -1 && topLeft.y >= -1
               && bottomRight.x <= bounds.width + 1 && bottomRight.y <= bounds.height + 1,
               label + ": escapes bounds: " + JSON.stringify(topLeft) + " -> " + JSON.stringify(bottomRight)
               + " within " + bounds.width + "x" + bounds.height)
    }

    function longMessage() {
        return "Keyboard users must be able to reach and scroll this dialog content. ".repeat(32)
    }

    function focusItem(item) {
        verify(item !== null && item !== undefined)
        item.forceActiveFocus(Qt.TabFocusReason)
        tryVerify(function() { return item.activeFocus }, 1000)
    }

    function pressKey(item, key, modifiers) {
        focusItem(item)
        keyClick(key, modifiers === undefined ? Qt.NoModifier : modifiers)
    }

    function test_button_keyboard_activation_and_accessibility() {
        const button = createTemporaryObject(buttonComp, root, {
            text: "Apply",
            accessibleDescription: "Apply the current prompt"
        })
        const clickedSpy = createTemporaryObject(spyComp, root, {
            target: button,
            signalName: "clicked"
        })

        compare(button.focusPolicy, Qt.StrongFocus)
        compare(button.Accessible.role, Accessible.Button)
        compare(button.Accessible.name, "Apply")
        compare(button.Accessible.description, "Apply the current prompt")
        compare(button.Accessible.focusable, true)

        pressKey(button, Qt.Key_Space)
        compare(button.activeFocus, true)
        compare(button.visualFocus, true)
        compare(clickedSpy.count, 1)
        keyClick(Qt.Key_Return)
        const clicksAfterReturn = clickedSpy.count
        compare(button.activeFocus, true)
        keyClick(Qt.Key_Enter)
        const clicksAfterEnter = clickedSpy.count

        button.accessibleDescription = ""
        button.busy = true
        compare(button.enabled, false)
        compare(button.Accessible.focusable, false)
        compare(button.Accessible.description, "Busy")
        compare(clicksAfterReturn + "," + clicksAfterEnter, "2,3",
                "Return and keypad Enter must each activate a focused button")
    }

    function test_switch_keyboard_activation_and_state_announcement() {
        const toggle = createTemporaryObject(switchComp, root, {
            accessibleName: "Fast HD"
        })
        const toggledSpy = createTemporaryObject(spyComp, root, {
            target: toggle,
            signalName: "toggled"
        })

        compare(toggle.activeFocusOnTab, true)
        compare(toggle.Accessible.role, Accessible.Switch)
        compare(toggle.Accessible.name, "Fast HD")
        compare(toggle.Accessible.description, "Off")
        compare(toggle.Accessible.checked, false)

        pressKey(toggle, Qt.Key_Space)
        compare(toggledSpy.count, 1)
        compare(toggledSpy.signalArguments[0][0], true)

        toggle.checked = true
        compare(toggle.Accessible.description, "On")
        compare(toggle.Accessible.checked, true)
        keyClick(Qt.Key_Return)
        compare(toggledSpy.count, 2)
        compare(toggledSpy.signalArguments[1][0], false)
        compare(toggle.checked, true)
    }

    function test_segmented_control_keyboard_wrap_and_disabled_items() {
        const control = createTemporaryObject(segmentedComp, root, {
            accessibleName: "Prompt mode",
            currentValue: "all",
            model: [
                { value: "all", label: "All" },
                { value: "enhance", label: "Enhance" },
                { value: "disabled", label: "Disabled", enabled: false },
                { value: "fast", label: "Fast HD" }
            ]
        })
        control.activated.connect(function(value) { control.currentValue = value })
        const activatedSpy = createTemporaryObject(spyComp, root, {
            target: control,
            signalName: "activated"
        })

        compare(control.activeFocusOnTab, true)
        compare(control.Accessible.role, Accessible.PageTabList)
        compare(control.Accessible.name, "Prompt mode")
        compare(control.Accessible.focusable, true)

        focusItem(control)
        keyClick(Qt.Key_Right)
        compare(control.currentValue, "enhance")
        keyClick(Qt.Key_Right)
        compare(control.currentValue, "fast")
        keyClick(Qt.Key_Right)
        compare(control.currentValue, "all")
        keyClick(Qt.Key_Left)
        compare(control.currentValue, "fast")
        keyClick(Qt.Key_Home)
        compare(control.currentValue, "all")
        keyClick(Qt.Key_End)
        compare(control.currentValue, "fast")

        compare(activatedSpy.count, 6)
        compare(control.activeFocus, true)
        const fastTab = findByAccessibleName(control, "Fast HD")
        const disabledTab = findByAccessibleName(control, "Disabled")
        verify(fastTab !== null && disabledTab !== null)
        compare(fastTab.Accessible.role, Accessible.PageTab)
        compare(fastTab.Accessible.selected, true)
        compare(disabledTab.Accessible.selected, false)
    }

    function test_comparison_slider_keyboard_bounds_and_description() {
        const slider = createTemporaryObject(sliderComp, root, {
            beforeSource: "",
            afterSource: "",
            comparisonLabel: "Compare preset images",
            keyboardStep: 5,
            value: 50,
            width: 400,
            height: 225
        })
        const changedSpy = createTemporaryObject(spyComp, root, {
            target: slider,
            signalName: "comparisonChanged"
        })

        compare(slider.focusPolicy, Qt.StrongFocus)
        compare(slider.Accessible.name, "Compare preset images")
        verify(slider.Accessible.description.indexOf("left and right arrow keys") >= 0)
        verify(slider.Accessible.description.indexOf("5 percent") >= 0)

        focusItem(slider)
        keyClick(Qt.Key_Right)
        compare(slider.value, 55)
        keyClick(Qt.Key_Left)
        compare(slider.value, 50)
        keyClick(Qt.Key_Home)
        compare(slider.value, 0)
        keyClick(Qt.Key_End)
        compare(slider.value, 100)
        keyClick(Qt.Key_Right)
        compare(slider.value, 100)

        compare(changedSpy.count, 4)
        compare(changedSpy.signalArguments[3][0], 100)
    }

    function test_prompt_composer_enter_and_shift_enter() {
        const composer = createTemporaryObject(composerComp, root, {
            width: 640,
            height: 180,
            showImageReference: false,
            allowToggleEnhance: false,
            showFastHd: false
        })
        const editor = findByAccessibleName(composer, "Prompt")
        verify(editor !== null)
        const submittedSpy = createTemporaryObject(spyComp, root, {
            target: composer,
            signalName: "submitted"
        })

        compare(composer.Accessible.role, Accessible.Grouping)
        compare(composer.Accessible.name, "Prompt composer")
        verify(editor.Accessible.description.indexOf("Shift and Enter adds a new line") >= 0)

        composer.setPrompt("  neon city  ")
        pressKey(editor, Qt.Key_Return)
        compare(submittedSpy.count, 1)
        compare(submittedSpy.signalArguments[0][0], "neon city")
        compare(submittedSpy.signalArguments[0][1], false)
        compare(composer.draft, "neon city")
        compare(Session.prompt, "neon city")

        editor.cursorPosition = editor.text.length
        keyClick(Qt.Key_Return, Qt.ShiftModifier)
        compare(submittedSpy.count, 1)
        verify(editor.text.indexOf("\n") >= 0)
        compare(composer.draft, editor.text)
        compare(Session.prompt, editor.text)
    }

    function test_preset_grid_keyboard_focus_and_roving_tab_stop() {
        const grid = createTemporaryObject(gridComp, root, {
            width: 720,
            height: 600,
            showSearch: false,
            showTabs: false,
            showModelFilter: false,
            showActions: false,
            presets: [
                { id: "alpha", name: "Alpha" },
                { id: "bravo", name: "Bravo" },
                { id: "charlie", name: "Charlie" },
                { id: "delta", name: "Delta" },
                { id: "echo", name: "Echo" },
                { id: "foxtrot", name: "Foxtrot" }
            ]
        })
        waitForRendering(grid)

        const list = findByAccessibleName(grid, "Presets")
        const alpha = findByAccessibleName(grid, "Open Alpha")
        const bravo = findByAccessibleName(grid, "Open Bravo")
        const echo = findByAccessibleName(grid, "Open Echo")
        const foxtrot = findByAccessibleName(grid, "Open Foxtrot")
        verify(list !== null && alpha !== null && bravo !== null && echo !== null && foxtrot !== null)
        compare(list.Accessible.role, Accessible.List)
        compare(grid.columnCount, 3)

        focusItem(alpha)
        compare(grid.currentIndex, 0)
        keyClick(Qt.Key_Right)
        compare(grid.currentIndex, 1)
        compare(bravo.activeFocus, true)
        keyClick(Qt.Key_Down)
        compare(grid.currentIndex, 4)
        compare(echo.activeFocus, true)
        keyClick(Qt.Key_Home)
        compare(grid.currentIndex, 0)
        compare(alpha.activeFocus, true)
        keyClick(Qt.Key_End)
        compare(grid.currentIndex, 5)
        compare(foxtrot.activeFocus, true)
        keyClick(Qt.Key_Left)
        compare(grid.currentIndex, 4)
        compare(echo.activeFocus, true)
        compare(echo.activeFocusOnTab, true)
        compare(alpha.activeFocusOnTab, false)
        compare(foxtrot.activeFocusOnTab, false)
    }

    function test_account_menu_keyboard_open_escape_and_focus_return() {
        const menu = createTemporaryObject(accountMenuComp, root, { profile: null })
        const popup = popupOf(menu)
        verify(popup !== null)
        popup.enter = null
        popup.exit = null

        compare(menu.Accessible.name, "Account menu for User")
        verify(menu.Accessible.description.length > 0)

        pressKey(menu, Qt.Key_Down)
        tryVerify(function() { return popup.opened }, 1000)
        compare(menu.restoreFocusOnClose, true)
        keyClick(Qt.Key_Escape)
        tryVerify(function() { return !popup.opened && menu.activeFocus }, 1000)
        compare(menu.restoreFocusOnClose, false)

        keyClick(Qt.Key_Up)
        tryVerify(function() { return popup.opened }, 1000)
        compare(popup.currentIndex, popup.count - 1)
        popup.close()
        tryVerify(function() { return !popup.opened && menu.activeFocus }, 1000)
    }

    function test_confirm_dialog_focus_cycle_escape_and_focus_return() {
        const invoker = createTemporaryObject(buttonComp, root, { text: "Open confirmation" })
        const dialog = createTemporaryObject(confirmDialogComp, root, {
            title: "Delete preset",
            message: "This action cannot be undone.",
            focusReturnItem: invoker
        })
        dialog.enter = null
        dialog.exit = null

        const cancel = findByAccessibleName(dialog.contentItem, "Cancel")
        const confirm = findByAccessibleName(dialog.contentItem, "Confirm")
        const close = findByAccessibleName(dialog.contentItem, "Close")
        verify(cancel !== null && confirm !== null && close !== null)
        compare(dialog.contentItem.Accessible.role, Accessible.Dialog)
        compare(dialog.contentItem.Accessible.name, "Delete preset")
        compare(dialog.contentItem.Accessible.description, "This action cannot be undone.")
        compare(dialog.contentItem.Accessible.focusable, true)

        const cancelledSpy = createTemporaryObject(spyComp, root, {
            target: dialog,
            signalName: "cancelled"
        })
        focusItem(invoker)
        dialog.open()
        tryVerify(function() { return dialog.opened && cancel.activeFocus }, 1000)

        keyClick(Qt.Key_Tab)
        compare(confirm.activeFocus, true)
        keyClick(Qt.Key_Tab)
        compare(close.activeFocus, true)
        keyClick(Qt.Key_Tab)
        compare(cancel.activeFocus, true)

        keyClick(Qt.Key_Escape)
        tryVerify(function() { return !dialog.opened && invoker.activeFocus }, 1000)
        compare(cancelledSpy.count, 1)
    }

    function test_mobile_drawer_escape_closes_and_hides_from_accessibility() {
        const drawer = createTemporaryObject(drawerComp, root, {
            width: 390,
            height: 844
        })
        compare(drawer.Accessible.role, Accessible.Dialog)
        compare(drawer.Accessible.name, "Navigation")
        compare(drawer.Accessible.ignored, true)

        App.mobileSidebarOpen = true
        compare(drawer.open, true)
        compare(drawer.enabled, true)
        compare(drawer.Accessible.ignored, false)
        const sidebar = findSidebar(drawer)
        verify(sidebar !== null)
        focusItem(sidebar)
        keyClick(Qt.Key_Escape)

        compare(App.mobileSidebarOpen, false)
        compare(drawer.open, false)
        compare(drawer.enabled, false)
        compare(drawer.Accessible.ignored, true)
    }

    function test_maintenance_overlay_contains_escape_and_allows_keyboard_quit() {
        const overlay = createTemporaryObject(maintenanceComp, root)
        App.maintenanceMessage = "Scheduled maintenance"
        App.maintenanceUntil = "2026-12-01T00:00:00Z"
        App.maintenanceMode = true

        compare(overlay.visible, true)
        compare(overlay.enabled, true)
        compare(overlay.Accessible.role, Accessible.Dialog)
        compare(overlay.Accessible.name, "Maintenance in progress")
        compare(overlay.Accessible.ignored, false)
        verify(overlay.Accessible.description.indexOf("Scheduled maintenance") >= 0)

        const quit = findByAccessibleName(overlay, "Quit OmegaMorph")
        verify(quit !== null)
        tryVerify(function() { return quit.activeFocus }, 1000)
        keyClick(Qt.Key_Escape)
        compare(App.maintenanceMode, true)
        compare(overlay.visible, true)
        compare(App.quitCalls, 0)

        keyClick(Qt.Key_Space)
        compare(App.quitCalls, 1)
    }

    function test_mobile_drawer_safe_area_touch_and_focus_return() {
        Platform.mobile = true
        Platform.safeAreaInsets = ({ top: 47, right: 12, bottom: 34, left: 10 })
        const invoker = createTemporaryObject(buttonComp, root, { text: "Open navigation" })
        const drawer = createTemporaryObject(drawerComp, root, {
            width: 390,
            height: 844,
            mobile: true
        })
        verify(drawer !== null)
        focusItem(invoker)
        App.mobileSidebarOpen = true
        tryVerify(function() { return drawer.open && drawer.previousFocusItem === invoker }, 1000)
        waitForRendering(drawer)
        compare(drawer.Accessible.role, Accessible.Dialog)
        compare(drawer.Accessible.focusable, true)
        compare(drawer.Accessible.ignored, false)
        compare(drawer.children.length >= 2, true)
        const scrim = drawer.children[0]
        const panel = drawer.children[1]
        compare(panel.x, 10)
        compare(panel.y, 47)
        compare(panel.width, 288)
        compare(panel.height, 844 - 47 - 34)
        verifyContained(panel, drawer, "safe-area drawer panel")
        verifyContained(scrim, drawer, "drawer scrim")

        const closeArea = findByAccessibleName(scrim, "Close navigation")
        verify(closeArea !== null)
        verifyTouchTarget(closeArea, "drawer close scrim")
        const sidebar = findSidebar(drawer)
        verify(sidebar !== null)
        focusItem(sidebar)
        keyClick(Qt.Key_Escape)
        tryVerify(function() { return !drawer.open && invoker.activeFocus }, 1500,
                  "closing the drawer must restore its invoking control")
        compare(App.mobileSidebarOpen, false)
        compare(drawer.Accessible.ignored, true)
        compare(drawer.Accessible.focusable, false)
    }

    function test_maintenance_long_content_scroller_and_focus_return() {
        Platform.mobile = true
        const host = createTemporaryObject(itemComp, root, { width: 320, height: 180 })
        const invoker = createTemporaryObject(buttonComp, host, { text: "Before maintenance" })
        const overlay = createTemporaryObject(maintenanceComp, host)
        verify(host !== null && invoker !== null && overlay !== null)
        App.maintenanceMessage = longMessage()
        App.maintenanceUntil = "2026-12-01T00:00:00Z"
        focusItem(invoker)
        App.maintenanceMode = true
        const quit = findByAccessibleName(overlay, "Quit OmegaMorph")
        const scrollBar = findByAccessibleName(overlay, "Maintenance message scroll bar")
        verify(quit !== null && scrollBar !== null)
        tryVerify(function() { return quit.activeFocus }, 1500)
        waitForRendering(overlay)
        tryVerify(function() { return scrollBar.activeFocusOnTab && scrollBar.size < 1 }, 1500)
        verifyTouchTarget(quit, "maintenance quit")
        verifyTouchTarget(scrollBar, "maintenance scroll bar")

        keyClick(Qt.Key_Tab)
        compare(scrollBar.activeFocus, true)
        keyClick(Qt.Key_End)
        verify(scrollBar.position > 0)
        verifyContained(quit, overlay, "maintenance quit after scrolling")
        keyClick(Qt.Key_Tab)
        compare(quit.activeFocus, true)
        keyClick(Qt.Key_Escape)
        compare(App.maintenanceMode, true)
        compare(App.quitCalls, 0)

        App.maintenanceMode = false
        tryVerify(function() { return invoker.activeFocus }, 1500,
                  "leaving maintenance must restore pre-overlay focus")
        compare(overlay.Accessible.ignored, true)
        compare(overlay.Accessible.focusable, false)
    }

    function test_stage4_stub_model_and_deep_link_api_parity() {
        App.setTenantValidated(true)
        App.setAllowedModelIds(["lucy-latest", "lucy-latest", "lucy-vton-3.5"])
        compare(App.allowedModelIds.join(","), "lucy-2.6,lucy-vton-3.5")
        verify(App.isModelAllowed("lucy-vton"))
        verify(!App.isModelAllowed("lucy-restyle-2"))
        App.openModel("lucy-vton")
        compare(App.currentRoute, "/models/lucy-vton")
        compare(App.currentModel, "lucy-vton")
        compare(App.selectedModel, "lucy-vton")
        App.setCurrentVersion("lucy-vton-3.5|realtime")
        compare(App.currentVersion, "lucy-vton-3.5")
        compare(App.selectedVersion, "lucy-vton-3.5")
        compare(App.selectedSurface, "realtime")
        compare(App.selectedModelKey, "lucy-vton-3.5|realtime")
        App.setSelectedModelKey("lucy-latest|batch")
        compare(App.currentRoute, "/models/lucy")
        compare(App.currentVersion, "lucy-2.6")
        compare(App.currentSurface, "batch")
        compare(App.selectedModelKey, "lucy-2.6|batch")
        App.setCurrentSurface("api")
        compare(App.selectedSurface, "api")
        compare(App.selectedModelKey, "lucy-2.6|batch",
                "API/About surfaces must retain the selected generation model key")
        App.applyAllowedModels({ decart: { allowed_models: ["lucy-latest", "unknown", "lucy-vton-3.5"] } })
        compare(App.allowedModelIds.join(","), "lucy-2.6,lucy-vton-3.5")
        App.applyAllowedModels({ decart: { allowed_models: 42 } })
        compare(App.allowedModelIds.length, 0)
        App.applyAllowedModels({ decart: "invalid" })
        compare(App.allowedModelIds.length, 0)
        compare(App.deepLinkSchemesForBootstrap("Tenant+One", { product: "Canonical.One" }).join(","),
                "omegamorph,tenant+one,canonical.one")

        Platform.setDeepLinkSchemes(["OmegaMorph", "Tenant+One", "not a scheme"])
        compare(Platform.deepLinkSchemes.join(","), "omegamorph,tenant+one")
        const platformPaymentSpy = createTemporaryObject(spyComp, root, {
            target: Platform, signalName: "paymentReturnReceived"
        })
        const routeSpy = createTemporaryObject(spyComp, root, {
            target: Platform, signalName: "deepLinkReceived"
        })
        const rejectedSpy = createTemporaryObject(spyComp, root, {
            target: Platform, signalName: "deepLinkRejected"
        })
        verify(Platform.handleDeepLink("tenant+one://payments/return?reference=ref_1&order_id=order_1"))
        compare(platformPaymentSpy.count, 1)
        compare(platformPaymentSpy.signalArguments[0][0], "order_1")
        compare(platformPaymentSpy.signalArguments[0][1], "ref_1")
        compare(Platform.paymentOrderIdFromDeepLink("omegamorph://payment/order_native"), "order_native")
        verify(Platform.handleDeepLink("omegamorph://model/lucy-vton"))
        compare(routeSpy.count, 1)
        verify(Platform.handleDeepLink("omegamorph:/usage"))
        compare(routeSpy.count, 2)
        verify(!Platform.handleDeepLink("https://example.test/payment/order_1"))
        compare(rejectedSpy.count, 1)

        const appPaymentSpy = createTemporaryObject(spyComp, root, {
            target: App, signalName: "paymentReturnRequested"
        })
        App.setDeepLinkSchemes(["tenant+one"])
        verify(App.handleDeepLink("tenant+one://payments/return?reference=ref_2&order_id=order_2"))
        compare(appPaymentSpy.count, 1)
        compare(App.currentRoute, "/billing")
        verify(App.handleDeepLink("omegamorph://model/lucy-restyle"))
        compare(App.currentRoute, "/models/lucy-restyle")
        compare(App.currentVersion, "lucy-restyle-2")
        verify(!App.handleDeepLink("https://example.test/usage"))

        Billing.reset()
        const billingReturnSpy = createTemporaryObject(spyComp, root, {
            target: Billing, signalName: "paymentReturnHandled"
        })
        verify(Billing.handlePaymentReturn("order_2", ""))
        compare(billingReturnSpy.count, 1)
        compare(Billing.pendingOrderId, "order_2")
        compare(Billing.pendingDeepLink, true)
        compare(Billing.paymentPending, true)
        verify(!Billing.handlePaymentReturn("not a valid order", ""))
        verify(!Billing.handlePaymentReturn("different_order", ""))
        compare(Billing.pendingOrderId, "order_2")
        Billing.reset()
        verify(Billing.handleDeepLink("omegamorph:/payment/order_path?reference=ref_3", ""))
        compare(billingReturnSpy.count, 2)
        compare(billingReturnSpy.signalArguments[1][0], "order_path")
    }

    function test_confirm_dialog_overflow_scroller_keyboard_cycle_and_focus_return() {
        Platform.mobile = true
        const host = createTemporaryObject(dialogHostComp, null, {
            minimumWidth: 0, minimumHeight: 0, width: 320, height: 568
        })
        verify(host !== null)
        const invoker = createTemporaryObject(buttonComp, host.contentItem, { text: "Open confirmation" })
        const dialog = createTemporaryObject(confirmDialogComp, host.contentItem, {
            title: "Scrollable confirmation",
            message: longMessage(),
            focusReturnItem: invoker
        })
        verify(dialog !== null)
        dialog.enter = null
        dialog.exit = null
        const cancel = findByAccessibleName(dialog.contentItem, "Cancel")
        const confirm = findByAccessibleName(dialog.contentItem, "Confirm")
        const close = findByAccessibleName(dialog.contentItem, "Close")
        const scrollBar = findByAccessibleName(dialog.contentItem, "Vertical scroll bar")
        verify(cancel !== null && confirm !== null && close !== null && scrollBar !== null)
        focusItem(invoker)
        dialog.open()
        tryVerify(function() { return dialog.opened && cancel.activeFocus }, 1500)
        waitForRendering(host.contentItem)
        tryVerify(function() { return scrollBar.activeFocusOnTab && scrollBar.size < 1 }, 1500)

        focusItem(scrollBar)
        keyClick(Qt.Key_End)
        verify(scrollBar.position > 0)
        keyClick(Qt.Key_Home)
        compare(scrollBar.position, 0)
        focusItem(cancel)
        keyClick(Qt.Key_Tab)
        compare(confirm.activeFocus, true)
        keyClick(Qt.Key_Tab)
        compare(close.activeFocus, true)
        keyClick(Qt.Key_Tab)
        const cycleReachedScroller = scrollBar.activeFocus
        keyClick(Qt.Key_Escape)
        tryVerify(function() { return !dialog.opened && invoker.activeFocus }, 1500)
        const touchTargetReady = scrollBar.width >= Metrics.minimumTouchTarget
                && scrollBar.height >= Metrics.minimumTouchTarget
        compare(cycleReachedScroller + "," + touchTargetReady, "true,true",
                "overflow confirmation needs a keyboard-reachable, touch-sized scroll bar; measured "
                + scrollBar.width + "x" + scrollBar.height)
        host.destroy()
    }

    function test_documentation_dialog_scroller_keyboard_cycle_and_focus_return() {
        const host = createTemporaryObject(dialogHostComp, null, {
            minimumWidth: 0, minimumHeight: 0, width: 360, height: 260
        })
        verify(host !== null)
        const invoker = createTemporaryObject(buttonComp, host.contentItem, { text: "Open guide" })
        const dialogComp = Qt.createComponent("../../qml/components/DocumentationDialog.qml")
        compare(dialogComp.status, Component.Ready, String(dialogComp.errorString()))
        const dialog = createTemporaryObject(dialogComp, host.contentItem, { focusReturnItem: invoker })
        verify(dialog !== null)
        dialog.enter = null
        dialog.exit = null
        const closeButton = findByAccessibleName(dialog.contentItem, "Close API quickstart")
        const scrollBar = findByAccessibleName(dialog.contentItem, "API quickstart scroll bar")
        const openApiButton = findByAccessibleName(dialog.contentItem, "Open API workspace")
        verify(closeButton !== null && scrollBar !== null && openApiButton !== null)
        const surface = accessibleDialogSurface(dialog)
        verify(surface !== null)
        compare(surface.Accessible.name, "Native API quickstart")
        verify(String(surface.Accessible.description).length > 0)

        focusItem(invoker)
        dialog.open()
        tryVerify(function() { return dialog.opened && closeButton.activeFocus }, 1500)
        waitForRendering(host.contentItem)
        tryVerify(function() { return scrollBar.activeFocusOnTab && scrollBar.size > 0 && scrollBar.size < 1 }, 1500)
        compare(scrollBar.Accessible.role, Accessible.ScrollBar)
        compare(scrollBar.Accessible.focusable, true)
        verifyTouchTarget(scrollBar, "documentation vertical scroll bar")

        keyClick(Qt.Key_Tab)
        compare(scrollBar.activeFocus, true, "Tab must include the overflowing dialog scroll bar")
        keyClick(Qt.Key_End)
        compare(scrollBar.position, 1 - scrollBar.size)
        compare(dialog.contentItem.contentY, dialog.contentItem.contentHeight - dialog.contentItem.height)
        keyClick(Qt.Key_Home)
        compare(scrollBar.position, 0)
        keyClick(Qt.Key_PageDown)
        verify(scrollBar.position > 0)
        keyClick(Qt.Key_Tab)
        compare(openApiButton.activeFocus, true)
        verify(dialog.contentItem.contentY >= 0)

        keyClick(Qt.Key_Escape)
        tryVerify(function() { return !dialog.opened && invoker.activeFocus }, 1500)
        host.destroy()
    }

    function test_preview_comparison_text_scrollers_keyboard_and_metadata() {
        const host = createTemporaryObject(dialogHostComp, null, {
            minimumWidth: 0, minimumHeight: 0, width: 420, height: 300
        })
        verify(host !== null)
        const invoker = createTemporaryObject(buttonComp, host.contentItem, { text: "Open comparison" })
        const dialogComp = Qt.createComponent("../../qml/studio/PreviewComparison.qml")
        compare(dialogComp.status, Component.Ready, String(dialogComp.errorString()))
        const dialog = createTemporaryObject(dialogComp, host.contentItem, {
            presetModel: null,
            focusReturnItem: invoker,
            beforeLabel: "Stored",
            afterLabel: "Selected",
            beforeText: longMessage(),
            afterText: longMessage()
        })
        verify(dialog !== null)
        dialog.enter = null
        dialog.exit = null
        const before = findByAccessibleName(dialog.contentItem, "Stored")
        const after = findByAccessibleName(dialog.contentItem, "Selected")
        verify(before !== null && after !== null)
        const surface = accessibleDialogSurface(dialog)
        verify(surface !== null)
        compare(surface.Accessible.name, "Compare preview")
        compare(surface.Accessible.focusable, true)

        focusItem(invoker)
        dialog.open()
        tryVerify(function() { return dialog.opened }, 1500)
        waitForRendering(host.contentItem)
        tryVerify(function() { return before.activeFocusOnTab && after.activeFocusOnTab }, 1500)
        verify(before.Accessible.description.indexOf("arrow keys") >= 0)
        compare(before.Accessible.focusable, true)
        focusItem(before)
        keyClick(Qt.Key_End)
        compare(before.contentY, before.contentHeight - before.height)
        keyClick(Qt.Key_Home)
        compare(before.contentY, 0)
        keyClick(Qt.Key_PageDown)
        verify(before.contentY > 0)
        keyClick(Qt.Key_Up)
        verify(before.contentY >= 0)
        focusItem(after)
        keyClick(Qt.Key_End)
        compare(after.contentY, after.contentHeight - after.height)

        keyClick(Qt.Key_Escape)
        tryVerify(function() { return !dialog.opened && invoker.activeFocus }, 1500)
        host.destroy()
    }

    function test_confirm_dialog_keyboard_activation_contract() {
        const host = createTemporaryObject(dialogHostComp, null, {
            minimumWidth: 0, minimumHeight: 0, width: 1024, height: 640
        })
        verify(host !== null)
        if (host === null)
            return
        waitForRendering(host.contentItem)
        const invoker = createTemporaryObject(buttonComp, host.contentItem, { text: "Open confirmation" })
        const dialog = createTemporaryObject(confirmDialogComp, host.contentItem, {
            title: "Keyboard confirmation",
            message: "Keyboard activation must act on whichever confirmation action holds focus.",
            confirmText: "Apply",
            cancelText: "Dismiss",
            focusReturnItem: invoker
        })
        verify(dialog !== null)
        if (dialog === null) {
            host.destroy()
            return
        }
        dialog.enter = null
        dialog.exit = null
        const dismiss = findByAccessibleName(dialog.contentItem, "Dismiss")
        const apply = findByAccessibleName(dialog.contentItem, "Apply")
        const close = findByAccessibleName(dialog.contentItem, "Close")
        verify(dismiss !== null && apply !== null && close !== null)
        const cancelledSpy = createTemporaryObject(spyComp, root, {
            target: dialog, signalName: "cancelled"
        })
        const confirmedSpy = createTemporaryObject(spyComp, root, {
            target: dialog, signalName: "confirmed"
        })

        focusItem(invoker)
        dialog.open()
        tryVerify(function() { return dialog.opened && dismiss.activeFocus }, 1500)
        pressKey(dismiss, Qt.Key_Return)
        compare(cancelledSpy.count, 1, "Return must activate the focused dismissal action")
        tryVerify(function() { return !dialog.opened && invoker.activeFocus }, 1500)

        dialog.open()
        tryVerify(function() { return dialog.opened && dismiss.activeFocus }, 1500)
        // A reopened popup re-arms its focus scope; allow the traversal chain to
        // settle before pressing Tab.
        wait(100)
        keyClick(Qt.Key_Tab)
        compare(apply.activeFocus, true)
        pressKey(apply, Qt.Key_Enter)
        compare(confirmedSpy.count, 1, "Keypad Enter must activate the focused confirm action")
        tryVerify(function() { return !dialog.opened && invoker.activeFocus }, 1500)

        dialog.open()
        tryVerify(function() { return dialog.opened && dismiss.activeFocus }, 1500)
        wait(100)
        keyClick(Qt.Key_Tab)
        keyClick(Qt.Key_Tab)
        compare(close.activeFocus, true)
        pressKey(close, Qt.Key_Return)
        compare(cancelledSpy.count, 2, "Return must activate the close action as a dismissal")
        tryVerify(function() { return !dialog.opened && invoker.activeFocus }, 1500)
        host.destroy()
    }

    function test_busy_confirm_dialog_ignores_escape_until_work_completes() {
        const host = createTemporaryObject(dialogHostComp, null, {
            minimumWidth: 0, minimumHeight: 0, width: 1024, height: 640
        })
        verify(host !== null)
        if (host === null)
            return
        waitForRendering(host.contentItem)
        const invoker = createTemporaryObject(buttonComp, host.contentItem, { text: "Submit" })
        const dialog = createTemporaryObject(confirmDialogComp, host.contentItem, {
            title: "Busy confirmation",
            message: "Escape must not dismiss in-flight work.",
            busy: true,
            focusReturnItem: invoker
        })
        verify(dialog !== null)
        if (dialog === null) {
            host.destroy()
            return
        }
        dialog.enter = null
        dialog.exit = null
        compare(dialog.closePolicy, Controls.Popup.NoAutoClose,
                "a busy dialog must not auto-close on Escape")
        focusItem(invoker)
        dialog.open()
        tryVerify(function() { return dialog.opened }, 1500)
        keyClick(Qt.Key_Escape)
        compare(dialog.opened, true, "Escape must be ignored while the dialog is busy")
        dialog.busy = false
        compare(dialog.closePolicy, Controls.Popup.CloseOnEscape)
        keyClick(Qt.Key_Escape)
        tryVerify(function() { return !dialog.opened }, 1500)
        tryVerify(function() { return invoker.activeFocus }, 1500)
        host.destroy()
    }

    function test_mobile_shell_honors_platform_safe_area_insets() {
        Platform.mobile = true
        Platform.safeAreaInsets = ({ top: 47, right: 12, bottom: 34, left: 10 })
        const comp = Qt.createComponent("../../qml/main.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const win = createTemporaryObject(comp, null, {
            minimumWidth: 0, minimumHeight: 0, width: 390, height: 844
        })
        verify(win !== null)
        if (win === null)
            return
        waitForRendering(win.contentItem)
        const header = win.headerItem
        const contentLoader = win.routerItem !== null && win.routerItem !== undefined
                && win.routerItem.parent !== null ? win.routerItem.parent : null
        const contentSurface = contentLoader !== null && contentLoader.parent !== null
                ? contentLoader.parent : null
        verify(header !== null && contentSurface !== null)
        // The header lives inside a loader, so map it into window coordinates.
        const headerOrigin = header.mapToItem(win.contentItem, 0, 0)
        const surfaceOrigin = contentSurface.mapToItem(win.contentItem, 0, 0)
        const surfaceRight = surfaceOrigin.x + contentSurface.width
        const surfaceBottom = surfaceOrigin.y + contentSurface.height
        verify(headerOrigin.y === 47 && headerOrigin.x === 10,
               "the mobile header must sit inside the safe-area insets: "
               + headerOrigin.x + "," + headerOrigin.y)
        verify(surfaceOrigin.x >= 10 - 1,
               "the mobile content surface must respect the left safe-area inset: " + surfaceOrigin.x)
        verify(surfaceRight <= 390 - 12 + 1,
               "the mobile content surface must respect the right safe-area inset: " + surfaceRight)
        verify(surfaceBottom <= 844 - 34 + 1,
               "the mobile content surface must respect the bottom safe-area inset: " + surfaceBottom)
        win.destroy()
        wait(50)

        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 24, right: 0, bottom: 0, left: 0 })
        const desktopWin = createTemporaryObject(comp, null, {
            minimumWidth: 0, minimumHeight: 0, width: 1280, height: 800
        })
        verify(desktopWin !== null)
        if (desktopWin === null)
            return
        waitForRendering(desktopWin.contentItem)
        const sidebar = desktopWin.sidebarItem
        const desktopHeader = desktopWin.headerItem
        verify(sidebar !== null && desktopHeader !== null)
        // The desktop header is also loader-hosted; map it into window coordinates.
        const desktopHeaderOrigin = desktopHeader.mapToItem(desktopWin.contentItem, 0, 0)
        verify(desktopHeaderOrigin.y === 24,
               "the desktop header must sit below the top safe-area inset: " + desktopHeaderOrigin.y)
        verify(sidebar.y === 24,
               "the desktop sidebar must sit below the top safe-area inset: " + sidebar.y)
        verify(sidebar.visible, "the desktop sidebar must be visible on the desktop layout")
        verify(desktopHeaderOrigin.x === sidebar.x + sidebar.width,
               "the desktop header must start right of the sidebar: "
               + desktopHeaderOrigin.x + " vs " + (sidebar.x + sidebar.width))
        verify(desktopHeaderOrigin.x + desktopHeader.width <= 1280 + 1,
               "the desktop header must fit within the window")
        desktopWin.destroy()
        wait(50)
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
    }

    function test_realtime_preset_save_request_metadata_keyboard_and_focus_return() {
        Platform.mobile = true
        Session.enhancePrompt = true
        const previousEntries = Presets.userEntries
        const previousSelectedId = Presets.selectedPresetId
        const previousFilter = Presets.modelFilter
        const previousTab = Presets.activeTab
        const previousReference = Session.referenceImage
        const referenceUrl = String(Qt.resolvedUrl("../../resources/presets/fire.png"))
        try {
            const composer = createTemporaryObject(composerComp, root, {
                width: 360,
                height: 180,
                showImageReference: false,
                allowToggleEnhance: false,
                showFastHd: false
            })
            verify(composer !== null)
            const panelComp = Qt.createComponent("../../qml/workspace/RealtimePresetPanel.qml")
            compare(panelComp.status, Component.Ready, String(panelComp.errorString()))
            const panel = createTemporaryObject(panelComp, root, {
                width: 390,
                height: 600,
                modelFamily: "lucy-restyle",
                promptComposer: composer,
                presetModel: Presets
            })
            verify(panel !== null)
            waitForRendering(panel)

            const saveTrigger = findByAccessibleName(panel, "Save as preset")
            verify(saveTrigger !== null)
            compare(saveTrigger.Accessible.role, Accessible.Button)
            verifyTouchTarget(saveTrigger, "realtime save-preset trigger")

            // Saving is shell-owned now: the panel must not embed a dialog of its own.
            compare(findDialog(panel), null,
                    "the preset panel must not embed its own save dialog")

            // With nothing to save the trigger refuses the request before any dialog opens.
            verify(!panel.canSave)
            compare(saveTrigger.enabled, false)
            panel.requestSavePreset()
            compare(App.activeDialog, "")
            verify(App.notifications.length > 0)
            compare(App.notifications[App.notifications.length - 1].type, "warning")

            composer.setPrompt("A neon city preserved as a local preset")
            verify(panel.canSave)
            compare(saveTrigger.enabled, true)

            // Keyboard activation hands the save to the shell-owned dialog with the full payload.
            pressKey(saveTrigger, Qt.Key_Space)
            tryVerify(function() { return App.activeDialog === "save-preset" }, 1500,
                      "Space on the save trigger must request the shell save-preset dialog")
            compare(App.openedDialogs[App.openedDialogs.length - 1], "save-preset")
            const requested = App.dialogData
            verify(requested !== null && requested !== undefined)
            compare(requested.mode, "save-as")
            compare(requested.prompt, "A neon city preserved as a local preset")
            compare(requested.model, "lucy-restyle")
            compare(requested.storageScope, "local")
            compare(requested.canSyncCharacter, false)
            compare(requested.presetId, "")
            compare(requested.name, "")
            verify(requested.imageUrl === undefined || String(requested.imageUrl).length === 0,
                   "without a reference the payload must not carry an imageUrl")

            // A chosen reference travels with the next request.
            composer.referencePreviewUrl = referenceUrl
            verify(panel.canSave)
            App.closeDialog("save-preset")
            pressKey(saveTrigger, Qt.Key_Space)
            tryVerify(function() { return App.activeDialog === "save-preset" }, 1500)
            compare(String(App.dialogData.imageUrl), referenceUrl,
                    "the payload must carry the reference image")

            // The shell dialog opens from the request and keeps its payload.
            const dialogComp = Qt.createComponent("../../qml/studio/SavePresetDialog.qml")
            compare(dialogComp.status, Component.Ready, String(dialogComp.errorString()))
            const dialog = createTemporaryObject(dialogComp, root, {
                focusReturnItem: saveTrigger
            })
            verify(dialog !== null)
            tryVerify(function() { return dialog.opened }, 2000,
                      "the shell save-preset dialog must open from the panel request")

            const surface = accessibleDialogSurface(dialog)
            verify(surface !== null, "the shell save-preset dialog has no accessible dialog surface")
            compare(surface.Accessible.role, Accessible.Dialog)
            compare(surface.Accessible.name, "Save as preset")
            verify(String(surface.Accessible.description).trim().length > 0,
                   "the shell save-preset dialog needs an accessible description")
            compare(surface.Accessible.focusable, true)

            const nameField = findByAccessibleName(dialog.contentItem, "Name")
            const cancelButton = findByAccessibleName(dialog.contentItem, "Cancel")
            const saveButton = findByAccessibleName(dialog.contentItem, "Save preset")
            verify(nameField !== null && cancelButton !== null && saveButton !== null)
            verifyTouchTarget(nameField, "preset name field")
            verifyTouchTarget(cancelButton, "preset dialog cancel")
            verifyTouchTarget(saveButton, "preset dialog save")
            const savedSpy = createTemporaryObject(spyComp, root, {
                target: dialog,
                signalName: "saved"
            })
            compare(dialog.promptValue, "A neon city preserved as a local preset")
            compare(dialog.modelValue, "lucy-restyle")
            compare(dialog.imageValue.toString(), referenceUrl,
                    "the dialog must attach the reference carried by the payload")
            tryVerify(function() { return dialog.opened && nameField.activeFocus }, 1500,
                      "save-preset dialog did not focus its preset-name editor")

            dialog.nameValue = "   "
            keyClick(Qt.Key_Return)
            compare(Presets.userEntries.length, previousEntries.length,
                    "whitespace-only names must not create presets")
            compare(dialog.opened, true)

            keyClick(Qt.Key_Escape)
            tryVerify(function() { return !dialog.opened && saveTrigger.activeFocus }, 1500,
                      "Escape must close save-preset and restore its trigger focus")
            compare(Presets.userEntries.length, previousEntries.length)
            compare(savedSpy.count, 0)

            pressKey(saveTrigger, Qt.Key_Space)
            tryVerify(function() { return dialog.opened && nameField.activeFocus }, 1500)
            dialog.nameValue = "  Stage 5 realtime preset  "
            keyClick(Qt.Key_Return)
            tryVerify(function() {
                return !dialog.opened && savedSpy.count === 1 && saveTrigger.activeFocus
            }, 1500, "Enter must save, close, and restore trigger focus")
            compare(savedSpy.count, 1)
            const savedId = String(savedSpy.signalArguments[0][0])
            verify(savedId.length > 0)
            compare(Presets.selectedPresetId, savedId)
            const saved = Presets.presetById(savedId)
            compare(saved.name, "Stage 5 realtime preset")
            compare(saved.prompt, "A neon city preserved as a local preset")
            compare(saved.modelFamily, "lucy-restyle")
            compare(saved.enhance, true)
            compare(saved.visibility, "private")
            compare(saved.imageUrl, referenceUrl)
        } finally {
            Presets.userEntries = previousEntries
            Presets.selectedPresetId = previousSelectedId
            Presets.modelFilter = previousFilter
            Presets.activeTab = previousTab
            Session.referenceImage = previousReference
            App.activeDialog = ""
            App.dialogStack = []
            App.dialogData = null
            Platform.mobile = false
            Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
        }
    }

    function test_stage_controls_buttons_have_roles_and_return_activates() {
        Session.active = true
        const controls = createTemporaryObject(stageControlsComp, root, { width: 800 })
        const stopSpy = createTemporaryObject(spyComp, root, {
            target: controls,
            signalName: "stopRequested"
        })
        const layoutSpy = createTemporaryObject(spyComp, root, {
            target: controls,
            signalName: "layoutRequested"
        })

        const stopButton = findByAccessibleName(controls, "Stop session")
        verify(stopButton !== null, "stage stop button missing")
        compare(stopButton.Accessible.role, Accessible.Button)
        compare(stopButton.Accessible.description.length > 0, true,
               "stage stop button must carry a description")

        const splitButton = findByAccessibleName(controls, "Use side-by-side input and output layout")
        verify(splitButton !== null, "side-by-side layout button missing")
        compare(splitButton.Accessible.role, Accessible.Button)
        compare(splitButton.Accessible.checkable, true)
        compare(splitButton.Accessible.checked, false)

        const pipButton = findByAccessibleName(controls, "Use picture-in-picture input layout")
        verify(pipButton !== null, "picture-in-picture layout button missing")
        compare(pipButton.Accessible.role, Accessible.Button)
        compare(pipButton.Accessible.checked, true)

        pressKey(stopButton, Qt.Key_Return)
        compare(stopSpy.count, 1, "Return must activate the stop-session button")
        pressKey(splitButton, Qt.Key_Return)
        compare(layoutSpy.count, 1)
        compare(layoutSpy.signalArguments[0][0], "side-by-side")
        compare(controls.layoutMode, "side-by-side")
    }

    function test_preset_tile_actions_button_role_and_return_opens_menu() {
        const tile = createTemporaryObject(presetTileComp, root, {
            presetId: "alpha-preset",
            preset: { presetId: "alpha-preset", name: "Alpha" },
            presetName: "Alpha",
            showActions: true
        })
        const actionsButton = findByAccessibleName(tile, "Actions for Alpha")
        verify(actionsButton !== null, "preset tile actions button missing")
        compare(actionsButton.Accessible.role, Accessible.Button)
        compare(actionsButton.Accessible.expandable, true)
        compare(tile.Accessible.role, Accessible.Button)
        compare(tile.Accessible.name, "Open Alpha")

        let actionsMenu = null;
        for (let index = 0; index < actionsButton.data.length; ++index) {
            const entry = actionsButton.data[index];
            if (entry !== null && entry.opened !== undefined && entry.count !== undefined)
                actionsMenu = entry;
        }
        verify(actionsMenu !== null, "preset tile actions menu missing")

        pressKey(actionsButton, Qt.Key_Return)
        tryVerify(function() { return actionsMenu.opened === true; }, 1000,
                  "Return must open the preset tile actions menu")

        const menuItems = [];
        const itemCount = actionsMenu.count
        for (let index = 0; index < itemCount; ++index) {
            const entry = actionsMenu.itemAt(index)
            if (entry !== null && entry !== undefined && entry.Accessible !== undefined
                    && entry.Accessible !== null && entry.Accessible.role === Accessible.MenuItem)
                menuItems.push(entry)
        }
        compare(menuItems.length >= 2, true, "preset actions menu items must expose MenuItem roles")
        for (let index = 0; index < menuItems.length; ++index)
            verify(menuItems[index].Accessible.name.length > 0,
                   "preset menu item " + index + " must carry a name")
        keyClick(Qt.Key_Escape)
    }

    function test_preset_grid_tabs_empty_actions_and_combo_roles() {
        const grid = createTemporaryObject(gridComp, root, {
            width: 800,
            height: 600,
            showTabs: true,
            showModelFilter: true,
            showCreateAction: true
        })
        const createSpy = createTemporaryObject(spyComp, root, {
            target: grid,
            signalName: "createRequested"
        })

        const allTab = findByAccessibleName(grid, "All presets")
        verify(allTab !== null, "all-presets tab missing")
        compare(allTab.Accessible.role, Accessible.Button)
        compare(allTab.Accessible.checkable, true)
        compare(allTab.Accessible.checked, true)

        const builtinTab = findByAccessibleName(grid, "Built-in")
        verify(builtinTab !== null, "built-in tab missing")
        compare(builtinTab.Accessible.role, Accessible.Button)
        pressKey(builtinTab, Qt.Key_Return)
        compare(grid.activeTab, "builtin")

        grid.activeTab = "all"
        const createButton = findByAccessibleName(grid, "Create a preset")
        verify(createButton !== null, "create-a-preset action missing")
        compare(createButton.Accessible.role, Accessible.Button)
        compare(createButton.Accessible.name.length > 0, true)
        pressKey(createButton, Qt.Key_Return)
        compare(createSpy.count, 1)

        const clearButton = findByAccessibleName(grid, "Clear search")
        verify(clearButton !== null, "clear-search button missing")
        compare(clearButton.Accessible.role, Accessible.Button)

        const modelCombo = findByAccessibleName(grid, "Filter presets by model")
        verify(modelCombo !== null, "model filter combo missing")
        compare(modelCombo.Accessible.role, Accessible.ComboBox)
    }

    function test_toast_actions_return_activation_and_roles() {
        const host = createTemporaryObject(toastComp, root, {
            width: Metrics.toastWidth,
            height: 600
        })
        let callbackRan = 0
        host.show("Deleted", "error", "Preset removed", "Undo", function() { ++callbackRan })
        const actionSpy = createTemporaryObject(spyComp, root, {
            target: host,
            signalName: "actionInvoked"
        })
        compare(host.count, 1)
        const stack = host.children[0]
        waitForRendering(host)
        tryVerify(function() { return stack.contentItem.children.length > 0 }, 2000,
                  "toast delegate must be instantiated")
        const delegate = stack.contentItem.children[0]
        const actionButton = findByAccessibleName(delegate, "Undo")
        verify(actionButton !== null, "toast action button missing")
        compare(actionButton.Accessible.role, Accessible.Button)
        pressKey(actionButton, Qt.Key_Return)
        compare(actionSpy.count, 1)
        compare(callbackRan, 1)

        const card = findByAccessibleRole(delegate, Accessible.AlertMessage)
        verify(card !== null && card !== undefined, "error toasts must announce as alert messages")
        compare(card.Accessible.name.indexOf("Deleted") >= 0, true,
               "the toast must announce its message text")

        const closeButton = findByAccessibleName(delegate, "Close notification")
        verify(closeButton !== null, "toast close button missing")
        compare(closeButton.Accessible.role, Accessible.Button)
        pressKey(closeButton, Qt.Key_Return)
        tryVerify(function() { return host.count === 0 }, 1000, "Return must dismiss a toast")
    }

    function test_home_cards_and_nav_item_return_activation() {
        const cardComp = Qt.createComponent("../../qml/home/ModelCard.qml")
        compare(cardComp.status, Component.Ready, String(cardComp.errorString()))
        const card = createTemporaryObject(cardComp, root, {
            title: "Lucy",
            description: "Realtime morphing",
            route: "/models/lucy"
        })
        compare(card.Accessible.role, Accessible.Button)
        const cardSpy = createTemporaryObject(spyComp, root, { target: card, signalName: "clicked" })
        pressKey(card, Qt.Key_Return)
        compare(cardSpy.count, 1)

        const thumbComp = Qt.createComponent("../../qml/home/VariationThumbnail.qml")
        compare(thumbComp.status, Component.Ready, String(thumbComp.errorString()))
        const thumb = createTemporaryObject(thumbComp, root, { variationNumber: 3 })
        const thumbButton = findByAccessibleName(thumb, "Variation 3")
        verify(thumbButton !== null, "variation thumbnail missing")
        compare(thumbButton.Accessible.role, Accessible.Button)
        const thumbSpy = createTemporaryObject(spyComp, root, {
            target: thumb,
            signalName: "selectionRequested"
        })
        pressKey(thumbButton, Qt.Key_Return)
        compare(thumbSpy.count, 1)

        const navItem = createTemporaryObject(navItemComp, root, { title: "Home", active: false })
        compare(navItem.Accessible.role, Accessible.Button)
        compare(navItem.Accessible.name, "Home")
        const navSpy = createTemporaryObject(spyComp, root, { target: navItem, signalName: "clicked" })
        pressKey(navItem, Qt.Key_Return)
        compare(navSpy.count, 1)
    }

    function test_watermark_dialog_action_buttons_role_and_return() {
        const previousAcknowledged = Config.value("session/watermarkDisclosureAcknowledged", false)
        try {
            const dialog = createTemporaryObject(watermarkComp, root, {})
            dialog.open()
            tryVerify(function() { return dialog.opened }, 1500)

            const continueButton = findByAccessibleName(dialog.contentItem, "Continue with watermark")
            verify(continueButton !== null, "watermark continue button missing")
            compare(continueButton.Accessible.role, Accessible.Button)
            compare(continueButton.Accessible.name.length > 0, true)

            const applyButton = findByAccessibleName(dialog.contentItem, "Apply to remove")
            verify(applyButton !== null, "watermark apply button missing")
            compare(applyButton.Accessible.role, Accessible.Button)

            const acceptedSpy = createTemporaryObject(spyComp, root, {
                target: dialog,
                signalName: "accepted"
            })
            pressKey(continueButton, Qt.Key_Return)
            compare(acceptedSpy.count, 1, "Return must acknowledge the watermark disclosure")
        } finally {
            Config.setValue("session/watermarkDisclosureAcknowledged", previousAcknowledged)
        }
    }

    function test_idle_disconnect_return_activation() {
        const dialog = createTemporaryObject(idleComp, root, {})
        dialog.open()
        tryVerify(function() { return dialog.opened }, 1500)
        const stayButton = findByAccessibleName(dialog.contentItem, "Yes, I'm here")
        verify(stayButton !== null, "idle stay-active button missing")
        compare(stayButton.Accessible.role, Accessible.Button)
        compare(stayButton.Accessible.description.length > 0, true,
               "the stay-active button must announce the countdown")
        const confirmedSpy = createTemporaryObject(spyComp, root, {
            target: dialog,
            signalName: "confirmed"
        })
        pressKey(stayButton, Qt.Key_Return)
        compare(confirmedSpy.count, 1)
    }

    function test_prompt_composer_checkbox_roles_and_state_announcement() {
        const composer = createTemporaryObject(composerComp, root, { width: 640 })
        Session.enhancePrompt = false
        const enhance = findByAccessibleName(composer, "Enhance prompt")
        verify(enhance !== null, "enhance checkbox missing")
        compare(enhance.Accessible.role, Accessible.CheckBox)
        compare(enhance.Accessible.checkable, true)
        compare(enhance.Accessible.checked, false)

        pressKey(enhance, Qt.Key_Space)
        compare(enhance.Accessible.checked, true)
        compare(Session.enhancePrompt, true)

        const fastHd = findByAccessibleName(composer, "Fast HD mode")
        verify(fastHd !== null, "fast HD checkbox missing")
        compare(fastHd.Accessible.role, Accessible.CheckBox)
        compare(fastHd.Accessible.checkable, true)
    }

    function test_account_menu_items_expose_menuitem_roles() {
        const menu = createTemporaryObject(accountMenuComp, root, { credits: 12 })
        menu.forceActiveFocus(Qt.TabFocusReason)
        tryVerify(function() { return menu.activeFocus }, 1000)
        keyClick(Qt.Key_Down)
        tryVerify(function() { return menu.opened === false || true }, 1)

        let popup = null;
        for (let index = 0; index < menu.data.length; ++index) {
            const entry = menu.data[index];
            if (entry !== null && entry.opened !== undefined && entry.count !== undefined)
                popup = entry;
        }
        verify(popup !== null, "account menu popup missing")
        tryVerify(function() { return popup.opened }, 1500, "Down must open the account menu")

        let personal = null
        for (let index = 0; index < popup.count; ++index) {
            const entry = popup.itemAt(index)
            if (entry !== null && entry !== undefined && entry.Accessible !== undefined
                    && entry.Accessible !== null && entry.Accessible.name === "Personal")
                personal = entry
        }
        verify(personal !== null, "personal account menu item missing")
        compare(personal.Accessible.role, Accessible.MenuItem)
        compare(personal.Accessible.name.length > 0, true)

        const menuItems = [];
        for (let index = 0; index < popup.count; ++index) {
            const entry = popup.itemAt(index)
            if (entry !== null && entry !== undefined && entry.Accessible !== undefined
                    && entry.Accessible !== null && entry.Accessible.role === Accessible.MenuItem)
                menuItems.push(entry)
        }
        verify(menuItems.length >= 5, "account menu must expose menu-item roles for its actions, got " + menuItems.length)

        let apiKeys = null
        for (let index = 0; index < popup.count; ++index) {
            const entry = popup.itemAt(index)
            if (entry !== null && entry !== undefined && entry.Accessible !== undefined
                    && entry.Accessible !== null && entry.Accessible.name === "API Keys")
                apiKeys = entry
        }
        verify(apiKeys !== null, "api keys menu item missing")
        compare(apiKeys.Accessible.role, Accessible.MenuItem)
    }

    function test_app_header_sidebar_toggle_and_breadcrumb_return_activation() {
        const header = createTemporaryObject(appHeaderComp, root, { width: 400, height: Metrics.headerHeight })
        App.currentRoute = "/models/lucy"
        App.mobileSidebarOpen = false

        const toggle = findByAccessibleName(header, "Toggle Sidebar")
        verify(toggle !== null, "mobile sidebar toggle missing")
        compare(toggle.Accessible.role, Accessible.Button, "sidebar toggle role")
        compare(toggle.Accessible.expandable, true, "sidebar toggle expandable")
        compare(toggle.Accessible.expanded, false, "sidebar toggle expanded")

        const breadcrumb = findByAccessibleName(header, "Models")
        verify(breadcrumb !== null, "breadcrumb link missing")
        compare(breadcrumb.Accessible.role, Accessible.Button, "breadcrumb role")

        App.navigatedRoutes = []
        pressKey(breadcrumb, Qt.Key_Return)
        compare(App.navigatedRoutes.length, 1, "Return must activate the breadcrumb link; routes=" + App.navigatedRoutes)
        compare(String(App.navigatedRoutes[0]), "/", "Return must navigate the breadcrumb link; got " + JSON.stringify(App.navigatedRoutes))

        pressKey(toggle, Qt.Key_Return)
        compare(App.mobileSidebarOpen, true, "Return must toggle the mobile sidebar; open=" + App.mobileSidebarOpen)
    }

    function test_dialog_surfaces_expose_dialog_role_name_and_description() {
        const sources = [
            "../../qml/components/ContactDialog.qml",
            "../../qml/components/EnterpriseDialog.qml",
            "../../qml/components/DeepfakeDialog.qml",
            "../../qml/components/WatermarkDialog.qml",
            "../../qml/components/IdleDisconnectDialog.qml",
            "../../qml/billing/AddCreditsDialog.qml",
            "../../qml/accesskeys/ActivationDialog.qml",
            "../../qml/studio/PresetDeleteDialog.qml",
            "../../qml/studio/PresetVersionHistoryDialog.qml",
            "../../qml/studio/LibraryFolderDialog.qml"
        ]
        for (const source of sources) {
            const comp = Qt.createComponent(source)
            compare(comp.status, Component.Ready, source + ": " + String(comp.errorString()))
            const dialog = createTemporaryObject(comp, root, {})
            verify(dialog !== null, source)
            dialog.open()
            tryVerify(function() { return dialog.opened }, 1500, source + " did not open")
            const surface = accessibleDialogSurface(dialog)
            verify(surface !== null, source + ": dialog surface missing")
            compare(surface.Accessible.role, Accessible.Dialog, source)
            verify(surface.Accessible.name.length > 0, source + ": dialog name missing")
            verify(surface.Accessible.description.length > 0, source + ": dialog description missing")
            dialog.close()
            App.activeDialog = ""
        }
    }
}
