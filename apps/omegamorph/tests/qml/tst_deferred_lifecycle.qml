import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "DeferredLifecycle"
    visible: true
    width: 1280
    height: 800

    function init() {
        App.currentRoute = "/"
        App.activeDialog = ""
        App.maintenanceMode = false
        App.currentSurface = "realtime"
        App.generationSurface = "realtime"
        App.currentVersion = "lucy-2.6"
        App.currentModel = ""
        App.tenantValidated = false
        App.allowedModelIds = []
        App.notifications = []
        Billing.reset()
        License.reset()
        Api.reset()
        Auth.reset()
        Auth.authenticated = false
        Auth.profile = null
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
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

    function findByAccessibleName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible !== null && item.Accessible.name === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findByAccessibleName(item.children[index], name)
            if (match !== null)
                return match
        }
        return null
    }

    readonly property var lifecycleRoutes: [
        "/", "/models/lucy", "/models/lucy-restyle", "/models/lucy-vton",
        "/studio", "/api-keys", "/usage", "/billing", "/auth"
    ]

    readonly property var deferredDialogSpecs: [
        { name: "add-credits", source: "../../qml/billing/AddCreditsDialog.qml", properties: ({}) },
        { name: "activation", source: "../../qml/accesskeys/ActivationDialog.qml", properties: ({}) },
        { name: "save-preset", source: "../../qml/studio/SavePresetDialog.qml",
          properties: ({ nameValue: "Deferred lifecycle preset" }) },
        { name: "preset-editor", source: "../../qml/studio/PresetEditorDialog.qml",
          properties: ({ nameValue: "Deferred lifecycle preset", promptValue: "Layout note" }) },
        { name: "preview-comparison", source: "../../qml/studio/PreviewComparison.qml",
          properties: ({ presetId: "user-local-preset" }) }
    ]

    function test_every_route_disposes_deferred_work_on_same_turn_destruction() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        for (const route of lifecycleRoutes) {
            const comp = Qt.createComponent("../../qml/main.qml")
            compare(comp.status, Component.Ready, String(comp.errorString()))
            const win = createTemporaryObject(comp, null)
            verify(win !== null)
            App.currentRoute = route
            win.destroy()
            wait(20)
        }
    }

    function test_dialogs_cancel_deferred_focus_and_return_on_destruction() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        for (const spec of deferredDialogSpecs) {
            const comp = Qt.createComponent(spec.source)
            compare(comp.status, Component.Ready, String(comp.errorString()))
            const dialog = createTemporaryObject(comp, root, spec.properties)
            verify(dialog !== null, spec.name)
            dialog.enter = null
            dialog.exit = null
            dialog.open()
            tryVerify(function() { return dialog.opened }, 2000)
            dialog.close()
            tryVerify(function() { return !dialog.opened }, 2000)
            dialog.destroy()
            wait(50)
        }
    }

    function test_dialogs_destroyed_while_deferred_focus_is_pending() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        for (const spec of deferredDialogSpecs) {
            const comp = Qt.createComponent(spec.source)
            compare(comp.status, Component.Ready, String(comp.errorString()))
            const dialog = createTemporaryObject(comp, root, spec.properties)
            verify(dialog !== null, spec.name)
            dialog.enter = null
            dialog.exit = null
            dialog.open()
            tryVerify(function() { return dialog.opened }, 2000)
            if (dialog.initialFocusTimer !== undefined && dialog.initialFocusTimer !== null)
                dialog.initialFocusTimer.restart()
            dialog.destroy()
            wait(50)
        }
    }

    function test_pages_cancel_deferred_work_on_destruction() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)

        const authComp = Qt.createComponent("../../qml/pages/AuthPage.qml")
        compare(authComp.status, Component.Ready, String(authComp.errorString()))
        const authPage = createTemporaryObject(authComp, root, { width: 1024, height: 800 })
        verify(authPage !== null)
        verify(authPage.setMode("register"))
        authPage.destroy()
        wait(50)

        const billingComp = Qt.createComponent("../../qml/pages/BillingPage.qml")
        compare(billingComp.status, Component.Ready, String(billingComp.errorString()))
        const billingPage = createTemporaryObject(billingComp, root, {
            autoRefresh: true, width: 1024, height: 800
        })
        verify(billingPage !== null)
        billingPage.requestAddCredits()
        compare(App.activeDialog, "add-credits")
        billingPage.destroy()
        App.activeDialog = ""
        wait(50)

        const studioComp = Qt.createComponent("../../qml/pages/PresetLibraryPage.qml")
        compare(studioComp.status, Component.Ready, String(studioComp.errorString()))
        const studioPage = createTemporaryObject(studioComp, root, { width: 1024, height: 800 })
        verify(studioPage !== null)
        studioPage.openCreate()
        compare(App.activeDialog, "preset-editor")
        studioPage.destroy()
        App.activeDialog = ""
        wait(50)

        Auth.authenticated = true
        const accessComp = Qt.createComponent("../../qml/pages/AccessKeysPage.qml")
        compare(accessComp.status, Component.Ready, String(accessComp.errorString()))
        const accessPage = createTemporaryObject(accessComp, root, {
            autoRefresh: false, width: 1024, height: 800
        })
        verify(accessPage !== null)
        accessPage.openActivation()
        tryVerify(function() { return accessPage.activationDialogItem.opened }, 2000)
        accessPage.destroy()
        Auth.authenticated = false
        wait(50)
    }

    function test_page_destruction_cancels_deferred_tab_work() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        const comp = Qt.createComponent("../../qml/main.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const win = createTemporaryObject(comp, null)
        verify(win !== null)
        waitForRendering(win.contentItem)
        wait(100)
        App.currentRoute = "/models/lucy"
        wait(100)
        App.currentRoute = "/"
        wait(100)
        App.currentRoute = "/usage"
        wait(100)
        win.destroy()
        wait(50)
    }

    function test_same_turn_selection_and_destruction_cancels_deferred_work() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        const comp = Qt.createComponent("../../qml/main.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const win = createTemporaryObject(comp, null)
        verify(win !== null)
        verify(win.pageItem !== null)
        const hero = win.pageItem.showcase
        hero.playing = false
        hero.selectUseCase(hero.useCases.length - 1)
        win.destroy()
        wait(50)
    }

    function test_same_turn_keyboard_focus_and_destruction_cancels_deferred_work() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        const comp = Qt.createComponent("../../qml/home/HeroShowcase.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const hero = createTemporaryObject(comp, root, { playing: false })
        verify(hero !== null)
        hero.width = 320
        waitForRendering(hero)
        hero.moveUseCase(0, 1)
        hero.destroy()
        wait(100)
    }

    function test_dialog_destroyed_before_deferred_focus_runs() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        const comp = Qt.createComponent("../../qml/components/ConfirmDialog.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const dialog = createTemporaryObject(comp, root)
        verify(dialog !== null)
        dialog.enter = null
        dialog.exit = null
        dialog.open()
        dialog.scheduleInitialFocus()
        dialog.destroy()
        wait(100)
    }

    function test_dialog_close_and_destroy_cancels_return_focus() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        const invokerComp = Qt.createComponent("../../qml/components/PrimaryButton.qml")
        const dialogComp = Qt.createComponent("../../qml/components/ConfirmDialog.qml")
        compare(invokerComp.status, Component.Ready, String(invokerComp.errorString()))
        compare(dialogComp.status, Component.Ready, String(dialogComp.errorString()))
        const invoker = createTemporaryObject(invokerComp, root)
        const dialog = createTemporaryObject(dialogComp, root, { focusReturnItem: invoker })
        verify(invoker !== null && dialog !== null)
        dialog.enter = null
        dialog.exit = null
        dialog.open()
        dialog.close()
        dialog.destroy()
        invoker.destroy()
        wait(100)
    }

    function test_route_navigation_and_window_destruction_in_same_turn() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        const comp = Qt.createComponent("../../qml/main.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const win = createTemporaryObject(comp, null)
        verify(win !== null)
        App.currentRoute = "/usage"
        win.destroy()
        wait(100)
    }

    function test_dialogs_destroyed_in_open_same_turn_cancel_deferred_focus() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        for (const spec of deferredDialogSpecs) {
            const comp = Qt.createComponent(spec.source)
            compare(comp.status, Component.Ready, String(comp.errorString()))
            const dialog = createTemporaryObject(comp, root, spec.properties)
            verify(dialog !== null, spec.name)
            dialog.enter = null
            dialog.exit = null
            dialog.open()
            dialog.destroy()
            wait(50)
        }
    }

    function test_close_return_focus_does_not_target_newly_disabled_invoker() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        const invokerComp = Qt.createComponent("../../qml/components/PrimaryButton.qml")
        const dialogComp = Qt.createComponent("../../qml/components/ConfirmDialog.qml")
        compare(invokerComp.status, Component.Ready, String(invokerComp.errorString()))
        compare(dialogComp.status, Component.Ready, String(dialogComp.errorString()))
        const invoker = createTemporaryObject(invokerComp, root, { text: "Invoker" })
        const dialog = createTemporaryObject(dialogComp, root, { focusReturnItem: invoker })
        verify(invoker !== null && dialog !== null)
        dialog.enter = null
        dialog.exit = null
        invoker.forceActiveFocus()
        dialog.open()
        dialog.close()
        invoker.enabled = false
        wait(50)
        compare(invoker.activeFocus, false)
        compare(dialog.returnFocusTimer.targetItem, null)
        invoker.enabled = true
    }

    function test_realtime_preset_save_request_survives_same_turn_panel_destruction() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        const composerComp = Qt.createComponent("../../qml/components/PromptComposer.qml")
        const panelComp = Qt.createComponent("../../qml/workspace/RealtimePresetPanel.qml")
        compare(composerComp.status, Component.Ready, String(composerComp.errorString()))
        compare(panelComp.status, Component.Ready, String(panelComp.errorString()))
        const previousFilter = Presets.modelFilter
        for (let mode = 0; mode < 2; ++mode) {
            App.activeDialog = ""
            App.dialogStack = []
            const composer = createTemporaryObject(composerComp, root, {
                showImageReference: false,
                allowToggleEnhance: false,
                showFastHd: false
            })
            verify(composer !== null)
            composer.setPrompt("Deferred preset request")
            const panel = createTemporaryObject(panelComp, root, {
                width: 390,
                height: 600,
                promptComposer: composer,
                presetModel: Presets
            })
            verify(panel !== null)
            // The panel delegates saving to the shell; it embeds no dialog of its own,
            // so same-turn destruction can only strand a plain shell request.
            compare(findDialog(panel), null,
                    "the preset panel must not embed a dialog the shell would have to clean up")
            const trigger = findByAccessibleName(panel, "Save as preset")
            verify(trigger !== null)
            trigger.forceActiveFocus()
            tryVerify(function() { return trigger.activeFocus }, 1000)
            keyClick(Qt.Key_Space)
            compare(App.activeDialog, "save-preset")
            const requested = App.dialogData
            verify(requested !== null && requested !== undefined)
            compare(String(requested.prompt), "Deferred preset request")
            if (mode === 1)
                App.closeDialog("save-preset")
            panel.destroy()
            wait(50)
            compare(App.activeDialog, mode === 1 ? "" : "save-preset",
                    "destroying the requesting panel must leave the shell dialog request untouched")
        }
        App.activeDialog = ""
        App.dialogStack = []
        Presets.modelFilter = previousFilter
    }

    function test_close_in_same_turn_as_open_cancels_pending_initial_focus() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        const invokerComp = Qt.createComponent("../../qml/components/PrimaryButton.qml")
        const dialogComp = Qt.createComponent("../../qml/components/ConfirmDialog.qml")
        compare(invokerComp.status, Component.Ready, String(invokerComp.errorString()))
        compare(dialogComp.status, Component.Ready, String(dialogComp.errorString()))
        const invoker = createTemporaryObject(invokerComp, root)
        const dialog = createTemporaryObject(dialogComp, root, { focusReturnItem: invoker })
        verify(invoker !== null && dialog !== null)
        dialog.enter = null
        dialog.exit = null
        invoker.forceActiveFocus()
        dialog.open()
        dialog.close()
        compare(dialog.initialFocusTimer.running, false,
                "a pending initial-focus timer must be cancelled when the dialog closes before it fires")
        wait(50)
        tryVerify(function() { return !dialog.opened })
        const cancel = findByAccessibleName(dialog.contentItem, "Cancel")
        verify(cancel !== null)
        compare(cancel.activeFocus, false,
                "the cancelled initial focus must never move focus into the closed dialog")
        compare(invoker.activeFocus, true,
                "closing must still schedule deferred focus return to the invoking control")
        dialog.destroy()
        invoker.destroy()
        wait(50)
    }

    function test_return_focus_timer_cancelled_when_dialog_and_invoker_destroy_together() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        const invokerComp = Qt.createComponent("../../qml/components/PrimaryButton.qml")
        const dialogComp = Qt.createComponent("../../qml/components/ConfirmDialog.qml")
        compare(invokerComp.status, Component.Ready, String(invokerComp.errorString()))
        compare(dialogComp.status, Component.Ready, String(dialogComp.errorString()))
        const invoker = createTemporaryObject(invokerComp, root)
        const dialog = createTemporaryObject(dialogComp, root, { focusReturnItem: invoker })
        verify(invoker !== null && dialog !== null)
        dialog.enter = null
        dialog.exit = null
        invoker.forceActiveFocus()
        dialog.open()
        const cancel = findByAccessibleName(dialog.contentItem, "Cancel")
        verify(cancel !== null)
        tryVerify(function() { return dialog.opened && cancel.activeFocus }, 2000)
        dialog.close()
        compare(dialog.returnFocusTimer.running, true,
                "closing must schedule the deferred return-focus timer")
        dialog.destroy()
        invoker.destroy()
        wait(100)
    }

    function test_pages_destroyed_in_same_turn_as_creation_cancel_deferred_work() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)

        const pageSpecs = [
            { source: "../../qml/pages/UsagePage.qml", properties: { autoRefresh: true, width: 1024, height: 800 } },
            { source: "../../qml/pages/BillingPage.qml", properties: { autoRefresh: true, width: 1024, height: 800 } },
            { source: "../../qml/pages/AuthPage.qml", properties: { width: 1024, height: 800 } },
            { source: "../../qml/pages/PresetLibraryPage.qml", properties: { width: 1024, height: 800 } }
        ]
        Auth.authenticated = true
        for (const spec of pageSpecs) {
            const comp = Qt.createComponent(spec.source)
            compare(comp.status, Component.Ready, String(comp.errorString()))
            const page = createTemporaryObject(comp, root, spec.properties)
            verify(page !== null, spec.source)
            page.destroy()
            wait(30)
        }

        const accessComp = Qt.createComponent("../../qml/pages/AccessKeysPage.qml")
        compare(accessComp.status, Component.Ready, String(accessComp.errorString()))
        const accessPage = createTemporaryObject(accessComp, root, {
            autoRefresh: false, width: 1024, height: 800
        })
        verify(accessPage !== null)
        accessPage.openActivation()
        accessPage.destroy()
        Auth.authenticated = false
        wait(30)
    }

    function test_every_route_and_workspace_surface_survives_same_turn_destruction() {
        failOnWarning(/QQmlVMEMetaObject: Internal error - attempted to evaluate a function in an invalid context/)
        failOnWarning(/TypeError: .*exception occurred during delayed function evaluation/)
        failOnWarning(/TypeError: (?:Cannot read property|Cannot call method).*?(?:null|undefined)/)
        for (const route of lifecycleRoutes) {
            const comp = Qt.createComponent("../../qml/main.qml")
            compare(comp.status, Component.Ready, String(comp.errorString()))
            const win = createTemporaryObject(comp, null)
            verify(win !== null)
            App.navigateTo(route)
            verify(win.pageItem !== null, route)
            if (route.indexOf("/models/") === 0 && win.pageItem.workspaceItem !== undefined
                    && win.pageItem.workspaceItem !== null) {
                const workspace = win.pageItem.workspaceItem
                for (const surface of ["batch", "api", "about", "realtime"])
                    workspace.selectSurface(surface)
            }
            win.destroy()
            wait(20)
        }
    }

    function test_selected_tab_still_scrolls_into_view() {
        const comp = Qt.createComponent("../../qml/home/HeroShowcase.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const hero = createTemporaryObject(comp, root, { playing: false })
        verify(hero !== null)
        hero.width = 320
        waitForRendering(hero)
        hero.selectUseCase(hero.useCases.length - 1)
        tryVerify(function() { return hero.tabFlickable.contentX > 0 }, 2000)
        const lastTab = hero.tabFlickable.contentX + hero.tabFlickable.width
        compare(lastTab <= hero.tabFlickable.contentWidth, true)
        hero.destroy()
    }
}
