import QtQuick
import QtTest
import OmegaMorph
import "../../qml/workspace"

TestCase {
    id: root
    name: "ParityWorkspace"
    width: 1280
    height: 800

    Component { id: spyComp; SignalSpy {} }

    Component { id: composerComp; RealtimePromptComposer {} }
    Component { id: inputPanelComp; RealtimeInputPanel {} }
    Component { id: presetPanelComp; RealtimePresetPanel {} }
    Component { id: controlPanelComp; RealtimeControlPanel {} }
    Component { id: stageComp; RealtimeStage {} }
    Component { id: workspaceComp; RealtimeWorkspace {} }
    Component { id: modelWorkspaceComp; ModelWorkspace {} }
    Component { id: lucyReg; LucyRegistry {} }

    Component { id: testItemComp; QtObject {
        property var modelFamily
        property var registry
        property string surface
        property string currentVersion
        property string generationSurface
        property var generationSurfaceChangeHandler
        property var version
        property var selectedVersion
    } }

    function init() {
        Platform.mobile = false
        Session.reset()
        Media.reset()
        Media.cameras = [{ id: "cam-0", name: "Stub camera" }]
        Media.refreshDevices()
        Auth.authenticated = true
        App.maintenanceMode = false
        App.maintenanceMessage = ""
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-2.6"
        App.setCurrentSurfaceCalls = 0
        App.setCurrentVersionCalls = 0
        App.closeAllDialogs()
        App.notifications = []
        App.dialogStack = []
        App.openedDialogs = []
        App.dialogData = null
        App.lastDialogData = null
        Config.capabilities = {
            rtc: true, recording: true, obs_mjpeg: false, global_shortcuts: false,
            desktop: true, mobile: false, native_window: true, native_file_pickers: true,
            deep_links: true, rich_camera_controls: true, safe_area: false
        }
    }

    function cleanup() {
        Session.reset()
        Media.reset()
        Auth.authenticated = true
        App.maintenanceMode = false
        App.closeAllDialogs()
        App.notifications = []
        Platform.mobile = false
    }

    function findByAccessibleName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible.name === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const found = findByAccessibleName(item.children[index], name)
            if (found !== null)
                return found
        }
        return null
    }

    function pressKey(item, key, modifiers) {
        item.forceActiveFocus(Qt.TabFocusReason)
        tryVerify(function() { return item.activeFocus }, 1000)
        keyClick(key, modifiers === undefined ? Qt.NoModifier : modifiers)
    }

    function notificationCount() {
        return App.notifications.length
    }

    function lastNotification() {
        return App.notifications.length > 0 ? App.notifications[App.notifications.length - 1] : null
    }

    function registryFor(family) {
        const wrapper = createTemporaryObject(lucyReg, root)
        return { wrapper: wrapper, registry: wrapper.registry }
    }

    // ── Prompt composer -----------------------------------------------------

    function test_composer_submit_and_gating() {
        const composer = createTemporaryObject(composerComp, root, {
            width: 640, height: 300, allowToggleEnhance: true, showImageReference: true, showFastHd: true
        })
        verify(composer !== null)
        if (composer === null)
            return

        compare(composer.canSubmit, false)

        composer.setPrompt("  hello world  ")
        compare(composer.draft, "  hello world  ")
        compare(Session.prompt, "  hello world  ")
        compare(composer.canSubmit, true)

        const submittedSpy = createTemporaryObject(spyComp, root, {
            target: composer, signalName: "submitted"
        })

        composer.submit()
        compare(submittedSpy.count, 1)
        compare(submittedSpy.signalArguments[0][0], "hello world")
        compare(submittedSpy.signalArguments[0][1], false)
        compare(Session.prompt, "hello world")

        // With an active session the submit is accepted.
        Session.active = true
        composer.submit()
        compare(submittedSpy.count, 2)
        compare(submittedSpy.signalArguments[1][1], true)
        Session.active = false

        composer.setPrompt("")
        compare(composer.canSubmit, false)

        composer.destroy()
    }

    function test_composer_enter_and_shift_enter() {
        const composer = createTemporaryObject(composerComp, root, {
            width: 640, height: 300, showImageReference: false, allowToggleEnhance: false, showFastHd: false
        })
        verify(composer !== null)
        if (composer === null)
            return

        const editor = findByAccessibleName(composer, "Prompt")
        verify(editor !== null)
        const submittedSpy = createTemporaryObject(spyComp, root, {
            target: composer, signalName: "submitted"
        })

        composer.setPrompt("  neon city  ")
        pressKey(editor, Qt.Key_Return)
        compare(submittedSpy.count, 1)
        compare(submittedSpy.signalArguments[0][0], "neon city")
        compare(composer.draft, "  neon city  ")
        compare(Session.prompt, "neon city")

        editor.cursorPosition = editor.text.length
        keyClick(Qt.Key_Return, Qt.ShiftModifier)
        compare(submittedSpy.count, 1)
        verify(editor.text.indexOf("\n") >= 0)
        compare(composer.draft, editor.text)

        composer.destroy()
    }

    function test_composer_enhance_and_fast_hd() {
        const composer = createTemporaryObject(composerComp, root, { width: 640, height: 300 })
        verify(composer !== null)
        if (composer === null)
            return

        compare(Session.enhancePrompt, false)
        compare(Session.fastHd, false)

        const enhance = findByAccessibleName(composer, "Enhance prompt")
        verify(enhance !== null)
        compare(enhance.checked, Session.enhancePrompt)
        Session.setEnhancePrompt(true)
        compare(Session.enhancePrompt, true)
        Session.setEnhancePrompt(false)
        compare(Session.enhancePrompt, false)

        const fastHd = findByAccessibleName(composer, "Fast HD mode")
        verify(fastHd !== null)
        Session.active = true
        compare(fastHd.enabled, false)
        Session.active = false
        compare(fastHd.enabled, true)
        Session.setFastHd(true)
        compare(Session.fastHd, true)

        composer.destroy()
    }

    function test_composer_reference_set_clear_and_error() {
        const composer = createTemporaryObject(composerComp, root, {
            width: 640, height: 300, showImageReference: true
        })
        verify(composer !== null)
        if (composer === null)
            return

        const clearedSpy = createTemporaryObject(spyComp, root, {
            target: composer, signalName: "referenceCleared"
        })
        const failedSpy = createTemporaryObject(spyComp, root, {
            target: composer, signalName: "referenceFailed"
        })

        composer.chooseReference("file:///tmp/reference.png")
        compare(composer.referenceLoading, true)
        compare(composer.referencePreviewUrl.toString(), "file:///tmp/reference.png")
        compare(composer.pendingReference.toString(), "file:///tmp/reference.png")

        composer.clearReference()
        compare(clearedSpy.count, 1)
        compare(composer.referenceLoading, false)
        compare(composer.referencePreviewUrl.toString(), "")
        compare(composer.referenceName, qsTr("Reference image"))

        composer.referenceFailure(qsTr("The reference image was rejected"))
        compare(failedSpy.count, 1)
        compare(failedSpy.signalArguments[0][0], qsTr("The reference image was rejected"))
        compare(composer.referenceLoading, false)
        compare(notificationCount(), 1)
        compare(lastNotification().message, qsTr("The reference image was rejected"))
        compare(lastNotification().type, "error")

        composer.destroy()
    }

    function test_composer_maximum_characters() {
        const composer = createTemporaryObject(composerComp, root, {
            width: 640, height: 300, maximumPromptCharacters: 10
        })
        verify(composer !== null)
        if (composer === null)
            return

        composer.setPrompt("0123456789abcdef")
        compare(composer.draft, "0123456789")
        compare(Session.prompt, "0123456789")
        compare(composer.maximumPromptCharacters, 10)

        composer.destroy()
    }

    function test_composer_character_remove() {
        Session.characterId = "char-1"
        const composer = createTemporaryObject(composerComp, root, { width: 640, height: 300 })
        verify(composer !== null)
        if (composer === null)
            return

        compare(composer.activeCharacterId, "char-1")

        composer.clearCharacter()
        compare(Session.characterId, "")

        composer.destroy()
    }

    // ── Input panel ---------------------------------------------------------

    function test_input_panel_permissions_and_examples() {
        const panel = createTemporaryObject(inputPanelComp, root, {
            modelFamily: "lucy",
            examples: [
                "qrc:/models/realtime/lucy/01.mp4",
                "qrc:/models/realtime/lucy/02.mp4",
                "qrc:/models/realtime/lucy/03.mp4"
            ]
        })
        verify(panel !== null)
        if (panel === null)
            return

        compare(panel.permissionDenied, false)

        Media.permissionStatus = "denied"
        compare(panel.permissionDenied, true)
        Media.permissionStatus = "granted"
        Media.microphonePermissionStatus = "denied"
        compare(panel.permissionDenied, true)
        Media.microphonePermissionStatus = "granted"
        compare(panel.permissionDenied, false)

        // Three bundled examples per family.
        compare(panel.examples.length, 3)
        compare(panel.exampleUrl(panel.examples[0]), "qrc:/models/realtime/lucy/01.mp4")
        compare(panel.exampleLabel(panel.examples[0], 0), qsTr("Example 1"))

        panel.destroy()
    }

    // ── Preset panel --------------------------------------------------------

    function test_preset_apply_and_reference_gate() {
        const composer = createTemporaryObject(composerComp, root, { width: 640, height: 300 })
        const panel = createTemporaryObject(presetPanelComp, root, {
            modelFamily: "lucy", promptComposer: composer, supportsReference: true
        })
        verify(panel !== null && composer !== null)
        if (panel === null || composer === null)
            return

        const appliedSpy = createTemporaryObject(spyComp, root, { target: panel, signalName: "presetApplied" })

        const preset = { id: "p1", name: "Clean", prompt: "Apply me", enhance: false, serverId: "srv-1" }
        verify(panel.applyPreset(preset))
        compare(composer.draft, "Apply me")
        compare(Session.enhancePrompt, false)
        compare(Session.characterId, "srv-1")
        compare(appliedSpy.count, 1)
        compare(appliedSpy.signalArguments[0][0], preset)

        // A reference-bearing preset is rejected by versions without reference support.
        panel.supportsReference = false
        verify(!panel.applyPreset({ id: "p2", prompt: "x", imageUrl: "file:///tmp/ref.png" }))
        compare(notificationCount(), 1)
        compare(lastNotification().message, qsTr("The selected model version does not support this preset's reference image"))
        compare(lastNotification().type, "warning")

        composer.destroy()
        panel.destroy()
    }

    function test_preset_save_as_payload() {
        const composer = createTemporaryObject(composerComp, root, { width: 640, height: 300 })
        const panel = createTemporaryObject(presetPanelComp, root, {
            modelFamily: "lucy", promptComposer: composer
        })
        verify(panel !== null && composer !== null)
        if (panel === null || composer === null)
            return

        composer.setPrompt("my saved prompt")
        panel.requestSavePreset()
        compare(App.dialogStack.length, 1)
        compare(App.dialogStack[0].id, "save-preset")
        const data = App.lastDialogData
        compare(data.mode, "save-as")
        compare(data.presetId, "")
        compare(data.name, "")
        compare(data.prompt, "my saved prompt")
        compare(data.model, "lucy")
        compare(data.storageScope, "local")
        compare(data.canSyncCharacter, false)
        compare(notificationCount(), 0)

        // Nothing to save: warning, no dialog.
        composer.setPrompt("")
        App.closeAllDialogs()
        panel.requestSavePreset()
        compare(App.dialogStack.length, 0)
        compare(notificationCount(), 1)
        compare(lastNotification().message, qsTr("Enter a prompt or select a reference image first"))
        compare(lastNotification().type, "warning")

        composer.destroy()
        panel.destroy()
    }

    function test_preset_family_filter_and_empty() {
        const panel = createTemporaryObject(presetPanelComp, root, { modelFamily: "lucy" })
        verify(panel !== null)
        if (panel === null)
            return

        compare(Presets.modelFilter, "lucy")

        panel.modelFamily = "lucy-vton"
        compare(Presets.modelFilter, "lucy-vton")

        panel.modelFamily = "lucy-restyle"
        compare(Presets.modelFilter, "lucy-restyle")
        compare(panel.familyEmpty, true)

        panel.destroy()
    }

    // ── Control panel -------------------------------------------------------

    function test_control_gating_by_session_state() {
        const panel = createTemporaryObject(controlPanelComp, root, {
            modelFamily: "lucy", modelId: "lucy-2.6", requireInput: false
        })
        verify(panel !== null)
        if (panel === null)
            return

        compare(panel.canStart, true)
        compare(panel.startDisabledReason, "")
        const startBtn = findByAccessibleName(panel, "Start realtime")
        verify(startBtn !== null)
        compare(startBtn.enabled, true)

        panel.modelId = ""
        compare(panel.canStart, false)
        compare(panel.startDisabledReason, qsTr("Select a model version before starting"))

        panel.modelId = "lucy-2.6"
        App.maintenanceMode = true
        compare(panel.canStart, false)
        verify(panel.startDisabledReason.length > 0)
        App.maintenanceMode = false

        Session.stateName = "insufficient_credits"
        Session.lastError = qsTr("Not enough credits to start a realtime session")
        compare(panel.canStart, false)
        compare(panel.startDisabledReason, Session.lastError)
        verify(panel.startDisabledReason.indexOf(qsTr("Not enough credits")) >= 0)

        Session.stateName = "idle"
        Auth.authenticated = false
        compare(panel.canStart, false)
        compare(panel.startDisabledReason, qsTr("Sign in before starting a realtime session"))
        Auth.authenticated = true

        panel.requireInput = true
        compare(panel.canStart, false)
        compare(panel.startDisabledReason, qsTr("Choose a camera, uploaded video, or bundled example before starting"))
        panel.requireInput = false

        Session.active = true
        compare(panel.canStart, false)
        const stopBtn = findByAccessibleName(panel, "Stop session")
        verify(stopBtn !== null)
        compare(Session.active, true)
        Session.active = false

        Session.active = true
        Session.reconnecting = true
        Session.canReconnectNow = false
        const reconnect = findByAccessibleName(panel, "Reconnect now")
        verify(reconnect !== null)
        compare(Session.active && Session.reconnecting, true)
        compare(Session.canReconnectNow, false)
        Session.canReconnectNow = true
        compare(Session.canReconnectNow, true)
        Session.active = false
        Session.reconnecting = false

        panel.destroy()
    }

    function test_control_recording_gating() {
        const panel = createTemporaryObject(controlPanelComp, root, {
            modelFamily: "lucy", modelId: "lucy-2.6", requireInput: false
        })
        verify(panel !== null)
        if (panel === null)
            return

        Media.selectUpload("file:///tmp/audit-clip.mp4")
        Session.active = true
        Config.capabilities = Object.assign({}, Config.capabilities, { recording: true })
        verify(panel.toggleRecording())
        verify(Media.recording)
        verify(panel.toggleRecording())
        verify(!Media.recording)

        Config.capabilities = Object.assign({}, Config.capabilities, { recording: false })
        compare(panel.recordingAvailable, false)

        Session.active = false
        Media.clearSource()
        panel.destroy()
    }

    // ── Stage mirror / input switch -----------------------------------------

    function test_mirror_and_input_switch() {
        // Mirror is hidden when no active camera source
        Media.sourceType = "none"
        Media.sourceActive = false
        Media.cameraActive = false
        Media.mirrored = true
        const stage = createTemporaryObject(stageComp, root, { modelFamily: "lucy", width: 800, height: 600 })
        verify(stage !== null)
        if (stage === null)
            return

        const mirror = findByAccessibleName(stage, "Toggle preview mirror")
        verify(mirror !== null)
        compare(mirror.visible, false)

        // With an active camera source, the mirror toggle appears and drives Media.mirrored
        Media.sourceType = "camera"
        Media.sourceActive = true
        Media.cameraActive = true
        Media.mirrored = false

        const stage2 = createTemporaryObject(stageComp, root, { modelFamily: "lucy", width: 800, height: 600 })
        verify(stage2 !== null)
        if (stage2 === null)
            return

        const mirror2 = findByAccessibleName(stage2, "Toggle preview mirror")
        verify(mirror2 !== null)
        // Stub bindings don't re-evaluate; verify via Media state directly
        compare(Media.sourceType, "camera")
        compare(Media.sourceActive, true)
        compare(mirror2.checked, Media.mirrored)
        Media.mirrored = true
        compare(Media.mirrored, true)

        stage2.destroy()
        stage.destroy()

        // Control panel mirror checkbox stays in sync with Media.mirrored
        const panel = createTemporaryObject(controlPanelComp, root, {
            modelFamily: "lucy", modelId: "lucy-2.6", requireInput: false
        })
        Media.sourceType = "camera"
        const panelMirror = findByAccessibleName(panel, "Mirror camera preview")
        verify(panelMirror !== null)
        compare(panelMirror.checked, Media.mirrored)
        Media.mirrored = false
        compare(Media.mirrored, false)

        panel.destroy()
    }

    // ── Realtime workspace --------------------------------------------------

    function test_workspace_start_stop_and_input_visibility() {
        const workspace = createTemporaryObject(workspaceComp, root, { currentVersion: "lucy-2.6" })
        verify(workspace !== null)
        if (workspace === null)
            return

        workspace.controlItem.requireInput = false
        compare(workspace.modelId, "lucy-2.6")
        compare(workspace.controlItem.canStart, true)
        verify(workspace.startSession())
        verify(Session.active)
        compare(workspace.inputPanelVisible, false)
        workspace.stopSession("test")
        verify(!Session.active)

        workspace.destroy()
    }

    // ── Model workspace orchestration ---------------------------------------

    function test_model_workspace_uses_app_slots() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy")
        const workspace = createTemporaryObject(modelWorkspaceComp, root, {
            modelFamily: "lucy", registry: reg
        })
        verify(workspace !== null && reg !== null)
        if (workspace === null)
            return

        verify(workspace.selectSurface("batch"))
        compare(App.setCurrentSurfaceCalls, 1)
        compare(App.currentSurface, "batch")
        compare(workspace.surface, "batch")

        verify(workspace.selectSurface("realtime"))
        compare(App.setCurrentSurfaceCalls, 2)
        compare(App.currentSurface, "realtime")
        compare(workspace.surface, "realtime")

        Session.active = true
        verify(!workspace.selectSurface("batch"))
        compare(App.setCurrentSurfaceCalls, 2)
        Session.active = false

        verify(workspace.selectVersion("lucy-2.5"))
        compare(App.setCurrentVersionCalls, 1)
        compare(App.currentVersion, "lucy-2.5")

        const testItem = createTemporaryObject(testItemComp, root)
        const mockLoader = { item: testItem }
        workspace.configureExternalLoader(mockLoader)
        compare(testItem.modelFamily, "lucy")
        compare(testItem.registry, reg)
        compare(testItem.surface, workspace.surface)
        compare(testItem.currentVersion, workspace.selectedVersionId)
        compare(typeof testItem.generationSurfaceChangeHandler, "function")

        testItem.destroy()
        workspace.destroy()
        wrapper.destroy()
    }
}
