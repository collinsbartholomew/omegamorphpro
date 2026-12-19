import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "Stage6Functional"
    visible: true

    Component { id: contactComp; ContactDialog {} }
    Component { id: updateComp; UpdateDialog {} }
    Component { id: spyComp; SignalSpy {} }

    function init() {
        Session.reset()
        Media.reset()
        Billing.reset()
        Billing.creditBalance = 100
        Billing.bonusBalance = 20
        Billing.totalCredits = 120
        Billing.balanceLoaded = true
        Billing.packagesLoaded = true
        Billing.ledgerLoaded = true
        Billing.canCheckout = true
        Api.reset()
        License.reset()
        App.notifications = []
        App.navigatedRoutes = []
        App.currentRoute = "/"
        App.activeDialog = ""
        App.dialogData = null
        App.updateAvailable = false
        App.updateVersion = ""
        App.updateUrl = ""
        Auth.authenticated = true
        Auth.profile = { display_name: "Ada Lovelace", email: "ada@example.com" }
        Auth.email = "ada@example.com"
        Platform.failNextOpen = false
        Platform.openedUrls = []
        Platform.lastError = ""
    }

    function cleanup() {
        // Keep the loopback singletons pristine for harness files that run
        // after this one in the same qmltestrunner process.
        Session.reset()
        Media.reset()
    }

    function findDialog(item, dialogId) {
        if (item.dialogId !== undefined && item.dialogId === dialogId)
            return item
        if (item.item !== undefined && item.item !== null) {
            const loaded = findDialog(item.item, dialogId)
            if (loaded !== null)
                return loaded
        }
        const entries = item.data !== undefined ? item.data : item.children
        if (entries === undefined || entries === null)
            return null
        for (let index = 0; index < entries.length; ++index) {
            const found = findDialog(entries[index], dialogId)
            if (found !== null)
                return found
        }
        return null
    }

    function fillSupport(dialog) {
        dialog.firstName = "Ada"
        dialog.lastName = "Lovelace"
        dialog.email = "ada@example.com"
        dialog.companyName = "Omega"
        dialog.industry = "AI/TECHNOLOGY"
        dialog.companySize = "1-50"
        dialog.products = ["LUCY REALTIME"]
        dialog.message = "Please help with our native realtime integration."
    }

    function test_billing_checkout_provision_and_cancel() {
        const page = createTemporaryObject(Qt.createComponent("../../qml/pages/BillingPage.qml"), root, { autoRefresh: false })
        verify(page.startCheckout())
        compare(Billing.orderStateName, "pending")
        compare(Billing.paymentPending, true)
        verify(Billing.currentOrderId.length > 0)
        verify(page.ensureOrderPolling())
        compare(Billing.polling, true)
        const previousCredits = Billing.totalCredits
        verify(page.verifyOrder())
        compare(Billing.orderStateName, "provisioned")
        compare(Billing.paymentPending, false)
        compare(Billing.totalCredits, previousCredits + 100)
        page.dismissPaymentNotice()
        compare(Billing.orderStateName, "idle")

        verify(page.startCheckout())
        compare(Billing.paymentPending, true)
        verify(page.cancelOrder())
        compare(Billing.orderStateName, "cancelled")
        compare(Billing.paymentPending, false)
        page.dismissPaymentNotice()
        compare(Billing.orderStateName, "idle")
    }

    function test_preset_editor_delete_history_and_compare_routing() {
        App.currentRoute = "/studio"
        const component = Qt.createComponent("../../qml/main.qml")
        const window = createTemporaryObject(component, null)
        window.minimumWidth = 0
        window.minimumHeight = 0
        window.width = 1280
        window.height = 800
        waitForRendering(window.contentItem)
        verify(window.pageItem !== null)
        window.pageItem.openEditor("user-local-preset")
        compare(App.activeDialog, "preset-editor")
        let editor = findDialog(window.contentItem, "preset-editor")
        verify(editor !== null)
        editor.deleteRequested("user-local-preset")
        compare(App.activeDialog, "preset-delete")

        window.pageItem.openEditor("user-local-preset")
        editor = findDialog(window.contentItem, "preset-editor")
        editor.versionHistoryRequested("user-local-preset")
        compare(App.activeDialog, "preset-version-history")

        window.pageItem.openEditor("user-local-preset")
        editor = findDialog(window.contentItem, "preset-editor")
        editor.compareRequested("user-local-preset")
        compare(App.activeDialog, "preview-comparison")
        App.activeDialog = ""
        window.destroy()
    }

    function test_empty_filter_clears_selected_preview() {
        App.currentRoute = "/studio"
        const component = Qt.createComponent("../../qml/main.qml")
        const window = createTemporaryObject(component, null)
        verify(window.pageItem !== null)
        window.pageItem.ensureSelection()
        verify(window.pageItem.selectedPreset !== null)
        window.pageItem.setSearch("definitely-no-preset-matches-this-string")
        window.pageItem.ensureSelection()
        compare(window.pageItem.selectedPreset, null)
        compare(window.pageItem.selectedPresetId, "")
        window.destroy()
    }

    function test_studio_empty_filter_state_and_recovery() {
        App.currentRoute = "/studio"
        Presets.searchText = ""
        Presets.modelFilter = "all"
        Presets.folderFilter = "all"
        const component = Qt.createComponent("../../qml/main.qml")
        const window = createTemporaryObject(component, null)
        verify(window.pageItem !== null)
        const page = window.pageItem
        page.ensureSelection()
        verify(page.selectedPreset !== null)
        const fullCount = page.resultCount
        verify(fullCount > 0)

        page.setSearch("definitely-no-preset-matches-this-string")
        compare(page.resultCount, 0)
        compare(page.filtersActive, true)
        compare(page.currentSearch, "definitely-no-preset-matches-this-string")
        compare(page.selectedPreset, null)
        compare(page.selectedPresetId, "")
        verify(page.stateTitle().indexOf("NO PRESETS MATCH") >= 0)
        verify(page.stateBody().indexOf("CLEAR THE FILTERS") >= 0)
        compare(page.stateActionText(), "CLEAR FILTERS")

        page.runStateAction()
        compare(page.resultCount, fullCount)
        compare(page.filtersActive, false)
        compare(page.currentSearch, "")
        page.ensureSelection()
        verify(page.selectedPreset !== null)

        page.setModelFilter("lucy-restyle")
        page.setSearch("")
        compare(page.resultCount, 0)
        compare(page.currentModelFilter, "lucy-restyle")
        compare(page.filtersActive, true)
        verify(page.stateTitle().indexOf("NO PRESETS IN THIS FILTERED VIEW") >= 0)

        page.clearFilters()
        compare(page.resultCount, fullCount)
        compare(page.currentModelFilter, "all")
        compare(page.filtersActive, false)
        page.ensureSelection()
        verify(page.selectedPreset !== null)
        window.destroy()
        Presets.searchText = ""
        Presets.modelFilter = "all"
        Presets.folderFilter = "all"
    }

    function test_usage_filters_reach_empty_state_and_recover() {
        Billing.ledgerLoaded = true
        Billing.ledgerLoading = false
        Billing.ledgerError = ""
        Usage.setGroupBy("day")
        Usage.setModelFilter("all")
        Usage.setApiKeyFilter("all")
        Usage.clear()
        Usage.setLedger([{ id: "entry-1", kind: "spend", model: "lucy", apiKeyId: "key-1", credits: 2 }])
        const page = createTemporaryObject(Qt.createComponent("../../qml/pages/UsagePage.qml"), root, {
            autoRefresh: false,
            width: 1024,
            height: 800
        })
        verify(page !== null)
        waitForRendering(page)
        compare(page.ledgerCount, 1)
        compare(page.spendEntryCount, 0)
        compare(page.displayState, "empty")
        verify(page.emptyStateBody().indexOf("CONTAIN NO CREDIT SPENDING") >= 0)

        Usage.setModelFilter("lucy-restyle-2")
        compare(page.modelFilter, "lucy-restyle-2")
        compare(page.hasActiveFilters, true)
        verify(page.emptyStateBody().indexOf("NO CREDIT SPENDING MATCHES THE SELECTED MODEL AND API KEY FILTERS") >= 0)

        Usage.setApiKeyFilter("key-1")
        compare(page.apiKeyFilter, "key-1")
        compare(page.hasActiveFilters, true)

        Usage.setApiKeyFilter("all")
        compare(page.hasActiveFilters, true)
        Usage.setModelFilter("all")
        compare(page.hasActiveFilters, false)

        Usage.setModelFilter("not-a-known-model")
        compare(page.modelFilter, "all")
        compare(page.hasActiveFilters, false)
        Usage.setApiKeyFilter("not-a-known-key")
        compare(page.apiKeyFilter, "all")

        verify(page.modelOptions.length > 0)
        verify(page.keyOptions.length > 0)
        page.destroy()
        Usage.clear()
        Usage.setModelFilter("all")
        Usage.setApiKeyFilter("all")
        Usage.setGroupBy("day")
    }

    function test_support_stale_result_then_failure_and_retry() {
        const dialog = createTemporaryObject(contactComp, root)
        fillSupport(dialog)
        dialog.submit()
        const firstOperation = dialog.pendingOperation
        verify(firstOperation > 0)
        Api.finish(firstOperation + 100, { ok: true })
        compare(dialog.submitting, true)
        compare(dialog.pendingOperation, firstOperation)
        Api.finish(firstOperation, { ok: false, message: "Support unavailable" })
        compare(dialog.submitting, false)
        compare(dialog.submissionError, "Support unavailable")
        compare(dialog.firstName, "Ada")

        dialog.submit()
        const retryOperation = dialog.pendingOperation
        verify(retryOperation > firstOperation)
        Api.finish(retryOperation, { ok: true })
        compare(dialog.submitting, false)
        compare(dialog.firstName, "")
        compare(App.notifications[App.notifications.length - 1].type, "success")
    }

    function test_update_dialog_reports_missing_and_failed_downloads() {
        const dialog = createTemporaryObject(updateComp, root)
        App.updateAvailable = true
        App.updateVersion = "1.0.1"
        App.updateUrl = ""
        verify(!dialog.openUpdate())
        verify(dialog.lastError.length > 0)
        compare(Platform.openedUrls.length, 0)

        App.updateUrl = "qrc:/updates/manifest.json"
        Platform.failNextOpen = true
        Platform.lastError = "Browser unavailable"
        verify(!dialog.openUpdate())
        compare(dialog.lastError, "Browser unavailable")
        Platform.failNextOpen = false
        Platform.lastError = ""
        verify(dialog.openUpdate())
        compare(Platform.openedUrls.length, 1)
        compare(Platform.openedUrls[0], App.updateUrl)
    }

    function test_license_activation_and_followup_refresh() {
        const page = createTemporaryObject(Qt.createComponent("../../qml/pages/AccessKeysPage.qml"), root, { autoRefresh: false })
        page.openActivation()
        tryVerify(function() { return page.activationDialogItem.opened }, 2000)
        verify(page.activate("synthetic-input"))
        const operation = page.activationOperation
        verify(operation > 0)
        compare(License.activationCalls, 1)
        compare(Api.lastRequest, null)

        License.completeActivation()
        compare(page.activationCompleted, true)
        compare(page.activationOperation, 0)
        compare(page.statusLoaded, true)
        compare(page.activationDialogItem.viewMode, "success")
        verify(page.maskedSecret.length > 0)
        compare(License.activationSecretAvailable, true)
        verify(page.statusOperation > 0)

        page.activationDialogItem.copySecret()
        compare(License.copyCalls, 1)
        compare(License.activationSecretAvailable, false)
        compare(page.revealConsumed, true)
        compare(page.activationDialogItem.copyStatusKind, "success")

        page.activationDialogItem.close()
        tryVerify(function() { return !page.activationDialogItem.opened }, 2000)
        compare(License.clearCalls, 1)
        compare(License.activationSecretAvailable, false)
        compare(Api.lastRequest, null)
    }

    function test_realtime_workspace_start_reconnect_and_stop() {
        const startedSpy = createTemporaryObject(spyComp, root, { target: Session, signalName: "sessionStarted" })
        const workspace = createTemporaryObject(Qt.createComponent("../../qml/workspace/RealtimeWorkspace.qml"), root, { currentVersion: "lucy-2.6" })
        verify(workspace !== null)
        workspace.controlItem.requireInput = false
        compare(workspace.modelId, "lucy-2.6")
        verify(workspace.controlItem.canStart)
        compare(workspace.controlItem.startDisabledReason, "")

        verify(workspace.startSession())
        compare(Session.startSessionCalls, 1)
        verify(Session.active)
        compare(Session.stateName, "connected")
        verify(Session.sessionId.length > 0)
        compare(startedSpy.count, 1)
        compare(Session.creditsPerSecond, 0.5)

        // A second start while active is rejected with a reason code.
        verify(!Session.startSession("lucy-2.6", "", "standard"))
        compare(Session.errorCode, "session_active")

        workspace.stopSession("test")
        verify(!Session.active)
        compare(Session.stateName, "idle")
        compare(Session.sessionId, "")

        // Invalid tier and invalid model are rejected meaningfully.
        verify(!Session.startSession("lucy-2.6", "", "ultra"))
        compare(Session.errorCode, "invalid_tier")
        Session.model = ""
        verify(!Session.startSession("", "", "standard"))
        compare(Session.errorCode, "invalid_model")
        Session.reset()

        // HD start, reconnect-now gating, user activity, and queue detail text.
        verify(Session.startSession("lucy-2.6", "char-1", "hd"))
        compare(Session.characterId, "char-1")
        Session.reconnecting = true
        Session.reconnectAttempt = 1
        Session.canReconnectNow = false
        const panel = workspace.controlItem
        compare(panel.reconnectNowAvailable, false)
        Session.reconnect()
        compare(Session.reconnectCalls, 1)
        compare(Session.reconnectAttempt, 2)
        verify(!Session.reconnecting)
        compare(Session.stateName, "connected")
        compare(panel.reconnectNowAvailable, true)
        Session.notifyUserActivity()
        compare(Session.notifyUserActivityCalls, 1)
        compare(Session.confirmActiveCalls, 1)
        Session.queuePosition = 2
        Session.queueSize = 5
        compare(panel.sessionDetail, "QUEUE POSITION 2 OF 5")

        // Recording toggle is gated on an active session, an input source,
        // and the production recording capability.
        verify(Media.selectUpload("file:///tmp/audit-clip.mp4"))
        const previousCapabilities = Config.capabilities
        Config.capabilities = Object.assign({}, Config.capabilities, { recording: true })
        verify(panel.toggleRecording())
        verify(Media.recording)
        verify(panel.toggleRecording())
        verify(!Media.recording)
        Config.capabilities = previousCapabilities

        workspace.stopSession("test-done")
        verify(!Session.active)
        verify(Session.stopSessionCalls >= 1)
        workspace.destroy()
    }

    function test_media_input_recording_and_permission_paths() {
        // Upload source and playback controls.
        verify(Media.selectUpload("file:///tmp/audit-clip.mp4"))
        compare(Media.sourceType, "upload")
        verify(Media.sourceActive)
        Media.play()
        verify(Media.playing)
        Media.pause()
        verify(!Media.playing)

        // Unsupported upload type is rejected with a reason code.
        verify(!Media.selectUpload("file:///tmp/notes.txt"))
        compare(Media.errorCode, "source_type")

        // Playback without a source fails meaningfully.
        Media.clearSource()
        verify(!Media.sourceActive)
        compare(Media.sourceType, "none")
        Media.play()
        verify(!Media.playing)
        compare(Media.errorCode, "source_unavailable")

        // Recording requires an input source.
        verify(!Media.startRecording(""))
        compare(Media.errorCode, "recording_no_source")

        // Camera path: device enumeration, start, record, stop.
        Media.cameras = [{ id: "cam-0", name: "Stub camera" }]
        Media.refreshDevices()
        compare(Media.deviceCount, 1)
        compare(Media.deviceIdAt(0), "cam-0")
        verify(Media.startCamera("cam-0"))
        verify(Media.cameraActive)
        compare(Media.sourceType, "camera")
        compare(Media.currentDeviceId, "cam-0")
        verify(Media.startRecording(""))
        verify(Media.recording)
        verify(Media.recordingPath.length > 0)
        verify(!Media.startRecording(""))
        compare(Media.errorCode, "recording_active")
        verify(Media.stopRecording("user"))
        verify(!Media.recording)
        compare(Media.stopRecordingCalls, 1)
        Media.stopCamera()
        verify(!Media.cameraActive)
        compare(Media.sourceType, "none")
        compare(Media.stopCameraCalls, 1)

        // Permission-denied surface on the input panel and the settings action.
        const panel = createTemporaryObject(Qt.createComponent("../../qml/workspace/RealtimeInputPanel.qml"), root)
        verify(panel !== null)
        Media.permissionStatus = "denied"
        compare(panel.permissionDenied, true)
        Media.permissionStatus = "granted"
        Media.microphonePermissionStatus = "denied"
        compare(panel.permissionDenied, true)
        Media.microphonePermissionStatus = "granted"
        compare(panel.permissionDenied, false)
        verify(Media.openPermissionSettings())
        compare(Media.openPermissionSettingsCalls, 1)
        Media.permissionSettingsAvailable = false
        verify(!Media.openPermissionSettings())
        verify(Media.lastError.length > 0)
        compare(Media.openPermissionSettingsCalls, 2)

        // Camera start is blocked while permission is denied.
        Media.permissionStatus = "denied"
        verify(!Media.startCamera("cam-0"))
        compare(Media.errorCode, "camera_permission_denied")
        verify(!Media.cameraActive)
        Media.clearSource()
        panel.destroy()
    }

    function test_preset_editor_server_sync_and_content_flows() {
        // Server sync is possible only when authenticated and the preset is not built-in.
        const editor = createTemporaryObject(Qt.createComponent("../../qml/studio/PresetEditorDialog.qml"), root, { presetId: "user-local-preset", mode: "edit" })
        verify(editor !== null)
        editor.preset = Presets.presetById("user-local-preset")
        verify(editor.serverSyncPossible)
        editor.preset = Presets.presetById("builtin-lucy-clean")
        verify(editor.isBuiltIn)
        verify(editor.readOnly)
        verify(!editor.serverSyncPossible)
        Auth.authenticated = false
        compare(App.authenticated, false)
        editor.preset = Presets.presetById("user-local-preset")
        verify(!editor.serverSyncPossible)
        Auth.authenticated = true
        compare(App.authenticated, true)
        verify(editor.serverSyncPossible)
        editor.destroy()

        // Create flow through the save dialog; validation blocks an empty name.
        const userCountBefore = Presets.userCount
        const saveDialog = createTemporaryObject(Qt.createComponent("../../qml/studio/SavePresetDialog.qml"), root)
        const savedSpy = createTemporaryObject(spyComp, root, { target: saveDialog, signalName: "saved" })
        saveDialog.nameValue = "   "
        saveDialog.promptValue = "Cyberpunk city at night"
        saveDialog.save()
        verify(saveDialog.validationAttempted)
        compare(savedSpy.count, 0)
        compare(Presets.userCount, userCountBefore)
        saveDialog.nameValue = "Audit preset"
        saveDialog.promptValue = "Cyberpunk city at night"
        saveDialog.modelValue = "lucy-restyle"
        saveDialog.save()
        compare(savedSpy.count, 1)
        const createdId = String(savedSpy.signalArguments[0][0])
        compare(Presets.userCount, userCountBefore + 1)
        const created = Presets.presetById(createdId)
        verify(created !== null && created !== undefined)
        compare(created.name, "Audit preset")
        compare(created.modelFamily, "lucy-restyle")
        compare(Presets.selectedPresetId, createdId)
        verify(App.notifications.length > 0)
        compare(App.notifications[App.notifications.length - 1].type, "success")

        // Version, edit, and rollback flows on the created preset.
        compare(Presets.versionsForPreset(createdId).length, 0)
        compare(Presets.createVersion(createdId), 1)
        compare(Presets.versionsForPreset(createdId).length, 1)
        const editor2 = createTemporaryObject(Qt.createComponent("../../qml/studio/PresetEditorDialog.qml"), root, { presetId: createdId, mode: "edit" })
        editor2.preset = Presets.presetById(createdId)
        editor2.nameValue = "Audit preset v2"
        editor2.promptValue = "Renamed prompt"
        editor2.save()
        compare(Presets.presetById(createdId).name, "Audit preset v2")
        compare(Presets.presetById(createdId).prompt, "Renamed prompt")
        verify(Presets.rollback(createdId, 1))
        compare(Presets.presetById(createdId).prompt, "Cyberpunk city at night")
        verify(Presets.removePreset(createdId))
        compare(Presets.userCount, userCountBefore)
        editor2.destroy()
        saveDialog.destroy()
    }

    function test_usage_loading_error_and_fractional_ready_states() {
        Usage.clear()
        Usage.setGroupBy("day")
        Usage.setModelFilter("all")
        Usage.setApiKeyFilter("all")
        Billing.ledgerLoaded = false
        Billing.ledgerLoading = true
        Billing.ledgerError = ""
        const page = createTemporaryObject(Qt.createComponent("../../qml/pages/UsagePage.qml"), root, {
            autoRefresh: false,
            width: 1024,
            height: 800
        })
        verify(page !== null)
        compare(page.displayState, "loading")
        verify(page.loading)

        Billing.ledgerLoading = false
        Billing.ledgerError = "Ledger unavailable"
        compare(page.displayState, "error")
        compare(page.errorMessage, "Ledger unavailable")

        Billing.ledgerLoaded = true
        Billing.ledgerError = ""
        compare(page.displayState, "empty")

        // Fractional spend reaches the ready state and formats with decimals.
        Usage.spendEntryCount = 1
        Usage.totalSpend = 1.5
        Usage.chartData = [{ periodStart: "2026-11-30", label: "Nov 30", value: 1.5, purchases: 0, refunds: 0 }]
        compare(page.displayState, "ready")
        compare(page.totalSpend, 1.5)
        compare(page.formattedTotalSpend, "1.5")

        page.destroy()
        Usage.clear()
        Usage.setModelFilter("all")
        Usage.setApiKeyFilter("all")
        Usage.setGroupBy("day")
        Billing.ledgerLoaded = true
        Billing.ledgerLoading = false
        Billing.ledgerError = ""
    }
}
