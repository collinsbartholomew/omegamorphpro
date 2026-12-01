import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root

    name: "RecoveryRemediation"
    visible: true
    width: 900
    height: 800

    Component {
        id: controlPanelComponent
        RealtimeControlPanel {
            width: 720
            modelId: "lucy-2.6"
            requireInput: false
        }
    }
    Component {
        id: inputPanelComponent
        RealtimeInputPanel {
            width: 640
            height: 720
        }
    }

    function init() {
        Session.active = false
        Session.stateName = "idle"
        Session.reconnecting = false
        Session.canReconnectNow = false
        Session.reconnectCalls = 0
        Session.reconnectAttempt = 0
        Session.queuePosition = 0
        Session.queueSize = 0
        Session.generationSeconds = 0
        Session.connectionQuality = "good"
        Session.roundTripTimeMs = -1
        Session.statusText = ""
        Session.lastError = ""
        Session.prompt = ""
        Session.referenceImage = ""
        Session.fastHd = false
        Media.sourceActive = false
        Media.sourceType = "none"
        Media.cameraActive = false
        Media.lastError = ""
        Media.errorCode = ""
        Media.permissionStatus = "granted"
        Media.microphonePermissionStatus = "granted"
        Media.deviceCount = 1
        Media.currentDeviceId = "fake-camera"
        Media.currentDeviceName = "Fake camera"
        Media.cameras = [{ id: "fake-camera", name: "Fake camera" }]
        Media.grantOnRetry = false
        Media.refreshPermissionsCalls = 0
        Media.startCameraCalls = 0
        Media.openPermissionSettingsCalls = 0
        Platform.mobile = false
    }

    Component {
        id: pillComponent
        ConnectionPill { }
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

    function findByObjectName(item, name) {
        let match = null
        visit(item, function(candidate) {
            if (match === null && candidate.objectName === name)
                match = candidate
        }, [])
        return match
    }

    function test_reconnect_now_executes_and_disables_during_refresh() {
        Session.active = true
        Session.stateName = "reconnecting"
        Session.reconnecting = true
        Session.canReconnectNow = true
        const panel = createTemporaryObject(controlPanelComponent, root)
        verify(panel !== null)
        const button = findByObjectName(panel, "reconnectNowButton")
        verify(button !== null, "Reconnect now action must exist")
        tryVerify(function() { return button.visible }, 2000)
        compare(button.enabled, true)
        verify(button.accessibleDescription.indexOf("Skip") >= 0,
               "The enabled action must explain that it skips the remaining delay")

        button.clicked()
        compare(Session.reconnectCalls, 1,
                "The visible action must invoke the native reconnect slot")

        Session.canReconnectNow = false
        tryVerify(function() { return !button.enabled }, 2000)
        const disabledDescription = button.accessibleDescription
        verify(disabledDescription.indexOf("already being refreshed") >= 0,
               "The disabled credential-refresh phase must be explained")
        verify(disabledDescription.indexOf("suspended") >= 0,
               "The disabled description must also cover the OS-suspension pause")
    }

    function test_reconnect_progress_is_announced_in_session_detail() {
        Session.active = true
        Session.stateName = "reconnecting"
        Session.reconnecting = true
        Session.reconnectAttempt = 3
        const panel = createTemporaryObject(controlPanelComponent, root)
        verify(panel !== null)
        tryVerify(function() { return panel.sessionDetail.indexOf("Reconnect attempt 3 of 5") === 0 },
                  2000)

        // The queue position wins over the reconnect counter while it is live.
        Session.queuePosition = 2
        Session.queueSize = 7
        tryVerify(function() { return panel.sessionDetail.indexOf("Queue position 2 of 7") === 0 },
                  2000)

        // After the stream recovers, the same slot reports generation progress.
        Session.reconnecting = false
        Session.stateName = "generating"
        Session.queuePosition = 0
        Session.generationSeconds = 121.4
        tryVerify(function() { return panel.sessionDetail.indexOf("Generated 121 seconds") === 0 },
                  2000)
    }

    function test_connection_pill_reports_recovery_wording() {
        const pill = createTemporaryObject(pillComponent, root)
        verify(pill !== null)
        Session.stateName = "connected"
        Session.reconnecting = false
        Session.connectionQuality = "good"
        compare(pill.label, "Good connection")
        compare(pill.barCount, 4)

        Session.reconnecting = true
        compare(pill.label, "Reconnecting…")
        verify(pill.detail.indexOf("Connection lost") === 0,
               "The reconnecting detail must explain that the stream resumes")
        compare(pill.barCount, 0)

        Session.reconnecting = false
        Session.stateName = "error"
        Session.lastError = "The credential service is warming up"
        compare(pill.label, "Connection error")
        compare(pill.detail, "The credential service is warming up",
                "The error pill must surface the session error verbatim")
        compare(pill.barCount, 0)
    }

    function test_denied_permissions_block_start_until_retry_granted() {
        Media.permissionStatus = "denied"
        Media.microphonePermissionStatus = "denied"
        Media.grantOnRetry = false
        const panel = createTemporaryObject(inputPanelComponent, root)
        verify(panel !== null)
        const openCamera = findByObjectName(panel, "openCameraButton")
        const retry = findByObjectName(panel, "retryPermissionsButton")
        const settings = findByObjectName(panel, "openPermissionSettingsButton")
        verify(openCamera !== null && retry !== null && settings !== null)
        tryVerify(function() { return retry.visible && settings.visible }, 2000)

        // A retry without a system grant re-queries but must not activate a
        // camera or clear the denial.
        retry.clicked()
        compare(Media.startCameraCalls, 1)
        compare(Media.refreshPermissionsCalls, 1)
        compare(Media.sourceActive, false,
                "A denied permission must not activate the camera source")
        verify(panel.permissionDenied)

        // Granting on retry flips the permission state and starts the source.
        Media.grantOnRetry = true
        retry.clicked()
        compare(Media.refreshPermissionsCalls, 2)
        compare(Media.startCameraCalls, 2)
        compare(Media.permissionStatus, "granted")
        compare(Media.microphonePermissionStatus, "granted")
        compare(Media.sourceActive, true)
        tryVerify(function() { return !panel.permissionDenied }, 2000)

        // The settings shortcut is independent of the retry decision.
        Media.openPermissionSettingsCalls = 0
        settings.clicked()
        compare(Media.openPermissionSettingsCalls, 1)
    }

    function test_denied_permissions_can_retry_and_open_settings() {
        Media.permissionStatus = "denied"
        Media.microphonePermissionStatus = "denied"
        const panel = createTemporaryObject(inputPanelComponent, root)
        verify(panel !== null)
        const openCamera = findByObjectName(panel, "openCameraButton")
        const retry = findByObjectName(panel, "retryPermissionsButton")
        const settings = findByObjectName(panel, "openPermissionSettingsButton")
        verify(openCamera !== null && retry !== null && settings !== null)
        tryVerify(function() { return retry.visible && settings.visible }, 2000)
        compare(openCamera.enabled, true,
                "A cached denial must not disable the camera retry action")

        retry.clicked()
        compare(Media.startCameraCalls, 1)
        compare(Media.refreshPermissionsCalls, 1,
                "Retry must re-query camera and microphone state")
        compare(Media.openPermissionSettingsCalls, 0)
        settings.clicked()
        compare(Media.openPermissionSettingsCalls, 1)

        Media.grantOnRetry = true
        openCamera.clicked()
        compare(Media.startCameraCalls, 2)
        compare(Media.refreshPermissionsCalls, 2)
        compare(Media.permissionStatus, "granted")
        compare(Media.microphonePermissionStatus, "granted")
        compare(Media.sourceActive, true)
        tryVerify(function() { return !panel.permissionDenied }, 2000)
    }
}
