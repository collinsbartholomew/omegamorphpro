import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

TestCase {
    id: root

    name: "Stage7Regression"
    visible: true
    width: 1280
    height: 800

    Component { id: iconButtonComponent; IconButton { } }
    Component { id: primaryButtonComponent; PrimaryButton { } }
    Component { id: appHeaderComponent; AppHeader { } }
    Component { id: confirmDialogComponent; ConfirmDialog { } }
    Component { id: comparisonComponent; BeforeAfterSlider { } }
    Component { id: spyComponent; SignalSpy { } }
    Component {
        id: dialogHostComponent
        Controls.ApplicationWindow {
            visible: true
            color: Colors.background
        }
    }

    readonly property var lazyDialogRegistry: [
        { id: "add-credits", context: ({ message: "Stage 7 registry context" }) },
        { id: "update-available", context: ({}) },
        { id: "documentation", context: ({}) },
        { id: "insufficient-credits", context: ({}) },
        { id: "preset-editor", context: ({ nameValue: "Stage 7 registry preset", promptValue: "Layout note" }) },
        { id: "save-preset", context: ({ nameValue: "Stage 7 registry preset" }) },
        { id: "preset-delete", context: ({ presetId: "user-local-preset", preset: ({ name: "Stage 7 registry preset" }), storageScope: "local", canDeleteLocal: true, canRequestServerDelete: false, serverId: "" }) },
        { id: "preset-version-history", context: ({ presetId: "user-local-preset", preset: ({ name: "Stage 7 registry preset" }), storageScope: "local" }) },
        { id: "preview-comparison", context: ({ presetId: "user-local-preset" }) },
        { id: "deepfake-disclosure", context: ({}) },
        { id: "watermark-disclosure", context: ({}) },
        { id: "idle-disconnect", context: ({}) }
    ]

    function init() {
        App.currentRoute = "/"
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-2.6"
        App.activeDialog = ""
        App.dialogData = null
        App.lastDialogData = null
        App.openedDialogs = []
        App.navigatedRoutes = []
        App.mobileSidebarOpen = false
        App.sidebarCollapsed = false
        App.maintenanceMode = false
        App.updateAvailable = false
        Auth.ready = true
        Auth.authenticated = false
        Auth.profile = null
        Session.active = false
        Session.stateName = "idle"
        Session.prompt = ""
        Session.referenceImage = ""
        Session.fastHd = false
        Media.sourceActive = false
        Media.sourceType = "none"
        Media.lastError = ""
        Media.recordingPath = ""
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
    }

    function cleanup() {
        App.activeDialog = ""
        App.dialogData = null
        App.mobileSidebarOpen = false
        Session.active = false
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
    }

    function visit(item, callback, seen) {
        if (item === null || item === undefined || seen.indexOf(item) >= 0)
            return
        seen.push(item)
        callback(item)
        const entries = item.data !== undefined && item.data !== null ? item.data : item.children
        if (entries !== undefined && entries !== null) {
            for (let index = 0; index < entries.length; ++index)
                visit(entries[index], callback, seen)
        }
        if (item.item !== undefined && item.item !== null)
            visit(item.item, callback, seen)
    }

    function createMainWindow(width, height) {
        const mainComponent = Qt.createComponent("../../qml/main.qml")
        compare(mainComponent.status, Component.Ready, String(mainComponent.errorString()))
        const win = createTemporaryObject(mainComponent, null, {
            minimumWidth: 0,
            minimumHeight: 0,
            width: width,
            height: height
        })
        verify(win !== null)
        if (win !== null)
            waitForRendering(win.contentItem)
        return win
    }

    function dialogCount(win) {
        let count = 0
        visit(win, function(item) {
            if (item instanceof Controls.Dialog)
                ++count
        }, [])
        return count
    }

    function openDialogCount(win) {
        let count = 0
        visit(win, function(item) {
            if (item instanceof Controls.Dialog && item.opened)
                ++count
        }, [])
        return count
    }

    function findDialogById(win, dialogId) {
        let match = null
        visit(win, function(item) {
            if (match === null && item instanceof Controls.Dialog
                    && item.dialogId !== undefined && item.dialogId === dialogId)
                match = item
        }, [])
        return match
    }

    function findByObjectName(item, name) {
        let match = null
        visit(item, function(candidate) {
            if (match === null && candidate.objectName === name)
                match = candidate
        }, [])
        return match
    }

    function findByAccessibleName(item, name) {
        let match = null
        visit(item, function(candidate) {
            // Only Item-derived objects carry a meaningful Accessible attachment;
            // touching it on data-scope objects (e.g. Connections) emits engine
            // warnings that have nothing to do with the component under test.
            if (match === null && candidate instanceof Item && candidate.Accessible !== undefined
                    && candidate.Accessible !== null && candidate.Accessible.name === name)
                match = candidate
        }, [])
        return match
    }

    function findText(item, value) {
        let match = null
        visit(item, function(candidate) {
            if (match === null && candidate instanceof Text && candidate.text === value)
                match = candidate
        }, [])
        return match
    }

    function horizontalRect(item, coordinateSpace) {
        const point = item.mapToItem(coordinateSpace, 0, 0)
        return { left: point.x, right: point.x + item.width }
    }

    function verifyHorizontalFits(item, bounds, context) {
        verify(item !== null && item !== undefined, context + ": missing item")
        if (item === null || item === undefined)
            return
        const rect = horizontalRect(item, bounds)
        verify(isFinite(rect.left) && isFinite(rect.right), context + ": non-finite geometry")
        verify(rect.left >= -1 && rect.right <= bounds.width + 1,
               context + ": horizontal overflow " + JSON.stringify(rect)
               + " within width " + bounds.width)
    }

    function verifyContained(item, bounds, context) {
        verify(item !== null && item !== undefined, context + ": missing item")
        verify(bounds !== null && bounds !== undefined, context + ": missing bounds")
        if (item === null || item === undefined || bounds === null || bounds === undefined)
            return
        const coordinateSpace = bounds.background !== undefined && bounds.background !== null
                              ? bounds.background : bounds
        const topLeft = item.mapToItem(coordinateSpace, 0, 0)
        const bottomRight = item.mapToItem(coordinateSpace, item.width, item.height)
        verify(isFinite(topLeft.x) && isFinite(topLeft.y)
               && isFinite(bottomRight.x) && isFinite(bottomRight.y),
               context + ": non-finite geometry")
        verify(topLeft.x >= -1, context + ": left overflow: " + topLeft.x)
        verify(topLeft.y >= -1, context + ": top overflow: " + topLeft.y)
        verify(bottomRight.x <= coordinateSpace.width + 1,
               context + ": right overflow: " + bottomRight.x + " within width " + coordinateSpace.width)
        verify(bottomRight.y <= coordinateSpace.height + 1,
               context + ": bottom overflow: " + bottomRight.y + " within height " + coordinateSpace.height)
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

    function isInteractive(item) {
        if (item.Accessible === undefined || item.Accessible === null)
            return false
        const role = item.Accessible.role
        return role === Accessible.Button || role === Accessible.RadioButton
                || role === Accessible.CheckBox || role === Accessible.Switch
                || role === Accessible.PageTab
    }

    function expandedMouseTarget(item, dimension) {
        let result = item[dimension]
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index) {
            const child = entries[index]
            if (child instanceof MouseArea)
                result = Math.max(result, child[dimension])
        }
        return result
    }

    function assertTouchTargets(item, context, bounds) {
        if (item === null || item === undefined || !item.visible)
            return
        if (isInteractive(item) && item.enabled !== false) {
            const targetWidth = expandedMouseTarget(item, "width")
            const targetHeight = expandedMouseTarget(item, "height")
            const label = context + "/" + (item.Accessible.name.length > 0
                                           ? item.Accessible.name : item.objectName)
            verify(targetWidth >= Metrics.minimumTouchTarget
                   && targetHeight >= Metrics.minimumTouchTarget,
                   label + ": target below touch minimum: " + targetWidth + "x" + targetHeight)
            if (bounds !== undefined)
                verifyContained(item, bounds, label)
        }
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index) {
            const child = entries[index]
            if (bounds !== undefined && child instanceof MouseArea && child.width > 0 && child.height > 0)
                verifyContained(child, bounds, context + "/touch area")
            assertTouchTargets(child, context, bounds)
        }
    }

    function assertTextOverflowIsBounded(item, context) {
        if (item === null || item === undefined || !item.visible)
            return
        if (item instanceof Text && item.width > 0 && item.contentWidth > item.width + 1
                && !item.clip) {
            verify(item.wrapMode !== Text.NoWrap || item.elide !== Text.ElideNone,
                   context + ": unbounded single-line text: " + item.text)
        }
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index)
            assertTextOverflowIsBounded(entries[index], context)
    }

    function assertVerticalScrollersHaveNoHorizontalOverflow(item, context) {
        if (item === null || item === undefined || !item.visible)
            return
        if (item.contentWidth !== undefined && item.flickableDirection !== undefined
                && item.flickableDirection === Flickable.VerticalFlick) {
            verify(item.contentWidth <= item.width + 1,
                   context + ": vertical scroller has horizontal overflow: "
                   + item.contentWidth + " > " + item.width)
            if (item.contentHeight > item.height + 1)
                verify(item.clip, context + ": overflowing scroller is not clipped")
        }
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index)
            assertVerticalScrollersHaveNoHorizontalOverflow(entries[index], context)
    }

    function test_dialogs_are_lazy_and_receive_current_context() {
        const win = createMainWindow(1024, 640)
        verify(win !== null)
        if (win === null)
            return

        compare(dialogCount(win), 0, "inactive dialogs must not be instantiated at shell startup")

        App.openDialog("add-credits", { message: "Stage 7 dialog context" })
        const creditsDialog = findDialogById(win, "add-credits")
        verify(creditsDialog !== null, "the requested dialog must be created on demand")
        if (creditsDialog !== null) {
            tryVerify(function() { return creditsDialog.opened })
            compare(creditsDialog.contextMessage, "Stage 7 dialog context")
            compare(openDialogCount(win), 1)
        }

        App.closeDialog("add-credits")
        compare(creditsDialog.opened, false)
        verify(findDialogById(win, "add-credits") === creditsDialog,
               "closing a dialog must retain its loaded component for reuse")
        App.openDialog("documentation")
        const documentation = findDialogById(win, "documentation")
        verify(documentation !== null, "a different dialog route must load independently")
        if (documentation !== null) {
            tryVerify(function() { return documentation.opened })
            compare(openDialogCount(win), 1)
        }
        App.closeDialog("documentation")
        compare(openDialogCount(win), 0)
        win.destroy()
    }

    function test_routes_and_workspace_surfaces_dispose_inactive_items() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        const win = createMainWindow(1024, 640)
        verify(win !== null)
        if (win === null)
            return
        verify(win.pageItem !== null)
        compare(win.pageItem.objectName, "homePage")

        let homeDestroyed = false
        win.pageItem.Component.destruction.connect(function() { homeDestroyed = true })
        App.navigateTo("/models/lucy")
        compare(homeDestroyed, true, "the inactive route must not remain alive")
        verify(win.pageItem !== null)
        compare(win.pageItem.objectName, "lucyModelPage")

        const workspace = win.pageItem.workspaceItem
        verify(workspace !== null)
        verify(workspace.realtimeItem !== null)
        compare(workspace.batchItem, null)
        compare(workspace.documentationItem, null)
        compare(workspace.aboutItem, null)

        const firstRealtime = workspace.realtimeItem
        let realtimeDestroyed = false
        workspace.realtimeItem.Component.destruction.connect(function() { realtimeDestroyed = true })
        workspace.selectSurface("about")
        compare(realtimeDestroyed, false, "an inactive workspace surface must be retained for coherent tab state")
        compare(workspace.realtimeItem, firstRealtime)
        compare(workspace.batchItem, null)
        compare(workspace.documentationItem, null)
        verify(workspace.aboutItem !== null)

        App.navigateTo("/usage")
        verify(win.pageItem !== null)
        compare(win.pageItem.objectName, "usagePage")
        compare(realtimeDestroyed, true, "leaving the model route must dispose retained surfaces")
        win.destroy()
        wait(50)
    }

    function test_shared_compact_controls_keep_touch_targets_and_elide() {
        Platform.mobile = true
        const icon = createTemporaryObject(iconButtonComponent, root, {
            iconText: "×",
            accessibleName: "Close"
        })
        verify(icon !== null)
        verify(icon.width >= Metrics.minimumTouchTarget
               && icon.height >= Metrics.minimumTouchTarget,
               "icon-only controls must retain a touch-sized hit target")

        const longText = "Apply the deliberately verbose Stage 7 responsive action label"
        const button = createTemporaryObject(primaryButtonComponent, root, {
            compact: true,
            text: longText,
            width: 160
        })
        verify(button !== null)
        verify(button.height >= Metrics.minimumTouchTarget,
               "compact presentation must not shrink the mobile hit target")
        waitForRendering(button)
        const label = findText(button.contentItem, longText)
        verify(label !== null)
        if (label !== null) {
            compare(label.elide, Text.ElideRight)
            verifyHorizontalFits(label, button, "compact button label")
        }
        assertTextOverflowIsBounded(button, "compact button")
    }

    function test_mobile_header_targets_are_not_visual_glyph_sizes() {
        Platform.mobile = true
        const header = createTemporaryObject(appHeaderComponent, root, {
            width: 390,
            route: "/"
        })
        verify(header !== null)
        waitForRendering(header)

        const sidebar = findByObjectName(header, "mobileSidebarButton")
        const signIn = findByObjectName(header, "signInButton")
        verify(sidebar !== null && signIn !== null)
        verifyHorizontalFits(sidebar, header, "mobile sidebar action")
        verifyHorizontalFits(signIn, header, "mobile sign-in action")
        verifyContained(sidebar, header, "mobile sidebar action")
        verifyContained(signIn, header, "mobile sign-in action")
        assertTouchTargets(header, "mobile header", header)
    }

    function test_comparison_decode_and_usage_axis_are_bounded() {
        const comparison = createTemporaryObject(comparisonComponent, root, {
            width: 2400,
            height: 1400,
            beforeSource: "",
            afterSource: ""
        })
        verify(comparison !== null)
        waitForRendering(comparison)
        let imageCount = 0
        visit(comparison, function(item) {
            if (item instanceof Image) {
                ++imageCount
                compare(item.sourceSize.width, 1920)
                compare(item.sourceSize.height, 1080)
            }
        }, [])
        compare(imageCount, 2)

        const chart = createTemporaryObject(Qt.createComponent("../../qml/usage/UsageChart.qml"), root, {
            width: 360,
            chartData: [{ label: "2026-11", spend: 123456789012345 }],
            chartSeries: []
        })
        verify(chart !== null)
        waitForRendering(chart)
        const axis = findByObjectName(chart, "usageYAxis")
        verify(axis !== null)
        verify(axis.width > 0 && axis.width <= chart.width / 3 + 1)
        let labelCount = 0
        visit(axis, function(item) {
            if (item instanceof Text) {
                ++labelCount
                compare(item.width, axis.width)
                compare(item.elide, Text.ElideLeft)
            }
        }, [])
        compare(labelCount, 5)
        const scroller = findByObjectName(chart, "usageChartScroll")
        verify(scroller !== null && scroller.width > 0)
    }

    function test_confirm_dialog_narrow_overflow_contract() {
        Platform.mobile = true
        const host = createTemporaryObject(dialogHostComponent, null, {
            minimumWidth: 0,
            minimumHeight: 0,
            width: 320,
            height: 568
        })
        verify(host !== null)
        if (host === null)
            return
        waitForRendering(host.contentItem)

        const confirmText = "Confirm the deliberately verbose responsive action"
        const cancelText = "Cancel this deliberately verbose responsive action"
        const dialog = createTemporaryObject(confirmDialogComponent, host.contentItem, {
            title: "A responsive confirmation with an intentionally long title and Supercalifragilisticexpialidocious",
            message: "This message exercises wrapping at the smallest supported mobile window. "
                     + "It must remain inside the scrollable viewport rather than widening the dialog. "
                     + "AnUnbrokenTokenThatMustNotForceHorizontalGrowthEither"
                     + "AnUnbrokenTokenThatMustNotForceHorizontalGrowthEither"
                     + "AnUnbrokenTokenThatMustNotForceHorizontalGrowthEither",
            confirmText: confirmText,
            cancelText: cancelText,
            destructive: true
        })
        verify(dialog !== null)
        if (dialog === null) {
            host.destroy()
            return
        }
        dialog.enter = null
        dialog.exit = null
        dialog.open()
        tryVerify(function() { return dialog.opened })
        waitForRendering(host.contentItem)

        verify(dialog.width > 0 && dialog.height > 0)
        verify(dialog.width <= host.contentItem.width - Metrics.spacing2xl + 1,
               "dialog exceeds its mobile horizontal safe margin")
        verify(dialog.height <= host.contentItem.height - Metrics.spacing2xl + 1,
               "dialog exceeds its mobile vertical safe margin")
        assertVerticalScrollersHaveNoHorizontalOverflow(dialog.contentItem, "confirmation")
        assertTextOverflowIsBounded(dialog.contentItem, "confirmation")

        const names = [cancelText, confirmText, "Close"]
        for (let index = 0; index < names.length; ++index) {
            const action = findByAccessibleName(dialog.contentItem, names[index])
            verify(action !== null, "missing confirmation action: " + names[index])
            if (action !== null) {
                verify(action.width >= Metrics.minimumTouchTarget
                       && action.height >= Metrics.minimumTouchTarget,
                       names[index] + ": target below touch minimum")
                verifyHorizontalFits(action, dialog.contentItem, names[index])
                verifyContained(action, dialog, names[index])
            }
        }

        dialog.close()
        tryVerify(function() { return !dialog.opened })
        host.destroy()
    }

    function test_lazy_dialog_registry_loads_each_dialog_on_demand_and_retains_it() {
        Config.setValue("session/deepfakeDisclosureAcknowledged", false)
        Config.setValue("session/watermarkDisclosureAcknowledged", false)
        const win = createMainWindow(1024, 640)
        verify(win !== null)
        if (win === null)
            return

        compare(dialogCount(win), 0, "no registry dialog may be instantiated at shell startup")
        let expectedLoaded = 0
        for (const entry of lazyDialogRegistry) {
            App.openDialog(entry.id, entry.context)
            const dialog = findDialogById(win, entry.id)
            verify(dialog !== null, "the " + entry.id + " dialog must be created on demand")
            if (dialog !== null) {
                tryVerify(function() { return dialog.opened }, 2000)
                compare(openDialogCount(win), 1, entry.id + ": exactly one dialog may be open at a time")
            }
            App.closeDialog(entry.id)
            if (dialog !== null) {
                compare(dialog.opened, false, entry.id + ": closing must close the loaded dialog")
                verify(findDialogById(win, entry.id) === dialog,
                       entry.id + ": a closed dialog must retain its loaded component for reuse")
            }
            compare(openDialogCount(win), 0, entry.id + ": no dialog may remain open after closing")
            compare(dialogCount(win), ++expectedLoaded,
                    entry.id + ": each dialog id must load exactly one instance")
        }
        compare(dialogCount(win), lazyDialogRegistry.length,
                "the shell must retain one instance per registry dialog id")
        win.destroy()
    }

    function test_retained_dialog_refreshes_context_on_reuse() {
        const win = createMainWindow(1024, 640)
        verify(win !== null)
        if (win === null)
            return

        App.openDialog("add-credits", { message: "First registry context" })
        const dialog = findDialogById(win, "add-credits")
        verify(dialog !== null, "the add-credits dialog must be created on demand")
        if (dialog === null) {
            win.destroy()
            return
        }
        tryVerify(function() { return dialog.opened }, 2000)
        compare(dialog.contextMessage, "First registry context")
        App.closeDialog("add-credits")
        compare(dialog.opened, false)
        verify(findDialogById(win, "add-credits") === dialog,
               "closing must retain the loaded dialog component for reuse")

        App.openDialog("add-credits", { message: "Second registry context" })
        tryVerify(function() { return dialog.opened }, 2000)
        compare(dialog.contextMessage, "Second registry context",
                "a retained dialog must refresh its context when reopened with new data")
        App.openDialog("add-credits", {})
        compare(dialog.contextMessage, "",
                "reopening without a message must clear the stale context")
        App.closeDialog("add-credits")
        compare(openDialogCount(win), 0)
        win.destroy()
    }

    function test_add_credits_dialog_narrow_overflow_contract() {
        Platform.mobile = true
        const host = createTemporaryObject(dialogHostComponent, null, {
            minimumWidth: 0, minimumHeight: 0, width: 320, height: 568
        })
        verify(host !== null)
        if (host === null)
            return
        waitForRendering(host.contentItem)

        App.openDialog("add-credits", {
            message: "Top up to keep generating with this deliberately long insufficient-credit notice."
        })
        const dialogComp = Qt.createComponent("../../qml/billing/AddCreditsDialog.qml")
        compare(dialogComp.status, Component.Ready, String(dialogComp.errorString()))
        const dialog = createTemporaryObject(dialogComp, host.contentItem, {})
        verify(dialog !== null)
        if (dialog === null) {
            host.destroy()
            return
        }
        dialog.enter = null
        dialog.exit = null
        tryVerify(function() { return dialog.opened }, 2000)
        waitForRendering(host.contentItem)
        compare(dialog.contextMessage,
                "Top up to keep generating with this deliberately long insufficient-credit notice.")

        verify(dialog.width > 0 && dialog.height > 0)
        verify(dialog.width <= host.contentItem.width - Metrics.spacing2xl + 1,
               "add-credits exceeds its mobile horizontal safe margin: " + dialog.width)
        verify(dialog.height <= host.contentItem.height - Metrics.spacing2xl + 1,
               "add-credits exceeds its mobile vertical safe margin: " + dialog.height)
        assertVerticalScrollersHaveNoHorizontalOverflow(dialog.contentItem, "add-credits")
        assertTextOverflowIsBounded(dialog.contentItem, "add-credits")

        const closeAction = findByAccessibleName(dialog.contentItem, "Close add credits")
        verify(closeAction !== null, "missing add-credits close action")
        if (closeAction !== null) {
            verify(closeAction.width >= Metrics.minimumTouchTarget
                   && closeAction.height >= Metrics.minimumTouchTarget,
                   "Close add credits: target below touch minimum: "
                   + closeAction.width + "x" + closeAction.height)
            verifyContained(closeAction, dialog, "Close add credits")
        }
        const scrollBar = findByAccessibleName(dialog.contentItem, "Add credits scroll bar")
        if (scrollBar !== null && scrollBar.visible && scrollBar.size < 1) {
            verify(scrollBar.width >= Metrics.minimumTouchTarget
                   && scrollBar.height >= Metrics.minimumTouchTarget,
                   "add-credits scroll bar below touch minimum: "
                   + scrollBar.width + "x" + scrollBar.height)
        }

        dialog.close()
        tryVerify(function() { return !dialog.opened }, 2000)
        host.destroy()
        Platform.mobile = false
    }

    function test_mandatory_disclosure_dialogs_ignore_escape_like_native_controller() {
        // AppController::requestEscape keeps deepfake-disclosure, watermark-disclosure
        // and idle-disconnect open on Escape (mandatory); the QML dialogs must
        // enforce the same Stage 5 contract locally.
        Config.setValue("session/deepfakeDisclosureAcknowledged", false)
        Config.setValue("session/watermarkDisclosureAcknowledged", false)
        const host = createTemporaryObject(dialogHostComponent, null, {
            minimumWidth: 0, minimumHeight: 0, width: 1024, height: 640
        })
        verify(host !== null)
        if (host === null)
            return
        waitForRendering(host.contentItem)

        const invoker = createTemporaryObject(primaryButtonComponent, host.contentItem, {
            text: "Open disclosure"
        })

        const deepfakeComp = Qt.createComponent("../../qml/components/DeepfakeDialog.qml")
        const confirmComp = Qt.createComponent("../../qml/components/ConfirmDialog.qml")
        compare(deepfakeComp.status, Component.Ready, String(deepfakeComp.errorString()))
        compare(confirmComp.status, Component.Ready, String(confirmComp.errorString()))
        // Instantiate both dialogs before opening either, mirroring the shell's
        // lazy loaders which keep every dialog component alive once loaded.
        App.openDialog("deepfake-disclosure", {})
        const deepfake = createTemporaryObject(deepfakeComp, host.contentItem, {})
        verify(deepfake !== null)
        tryVerify(function() { return deepfake.opened }, 2000)
        const ordinary = createTemporaryObject(confirmComp, host.contentItem, {
            title: "Ordinary dialog",
            message: "Escape still closes an ordinary dialog."
        })
        verify(ordinary !== null)
        ordinary.enter = null
        ordinary.exit = null

        compare(deepfake.closePolicy, Controls.Popup.NoAutoClose,
                "mandatory disclosure dialogs must not auto-close on Escape")
        focusItem(invoker)
        keyClick(Qt.Key_Escape)
        compare(deepfake.opened, true, "Escape must not dismiss the mandatory deepfake disclosure")
        const acknowledgement = findByAccessibleName(deepfake.contentItem,
                "I acknowledge this notice and agree to the updated Terms of Service and Acceptable Use Policy.")
        const accept = findByAccessibleName(deepfake.contentItem, "Accept and continue")
        verify(acknowledgement !== null && accept !== null)
        compare(accept.enabled, false, "acceptance must require the acknowledgement choice")
        pressKey(acknowledgement, Qt.Key_Space)
        compare(accept.enabled, true, "checking the acknowledgement must enable acceptance")
        keyClick(Qt.Key_Escape)
        compare(deepfake.opened, true,
                "Escape must not dismiss the acknowledged-but-open mandatory disclosure")
        pressKey(accept, Qt.Key_Return)
        tryVerify(function() { return !deepfake.opened }, 2000)
        compare(App.activeDialog, "", "acknowledging a mandatory disclosure must clear the dialog route")
        Config.setValue("session/deepfakeDisclosureAcknowledged", false)

        ordinary.open()
        tryVerify(function() { return ordinary.opened }, 2000)
        keyClick(Qt.Key_Escape)
        tryVerify(function() { return !ordinary.opened }, 2000)
        compare(ordinary.closePolicy, Controls.Popup.CloseOnEscape)
        host.destroy()
    }
}
