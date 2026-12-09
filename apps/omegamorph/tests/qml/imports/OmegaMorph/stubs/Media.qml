pragma Singleton
import QtQuick

QtObject {
    property string currentDeviceName: ""
    property string currentDeviceId: ""
    property string sourceType: "none"
    property bool sourceActive: false
    property bool recording: false
    property bool mirrored: true
    property string lastError: ""
    property string permissionStatus: "granted"
    property string recordingPath: ""
    property var cameras: []
    property int deviceCount: 0
    property bool cameraActive: false
    property bool playing: false
    property string errorCode: ""
    property string microphonePermissionStatus: "granted"
    property bool permissionSettingsAvailable: true
    property int openPermissionSettingsCalls: 0
    property int requestCameraPermissionCalls: 0
    property int requestMicrophonePermissionCalls: 0
    property int startRecordingCalls: 0
    property int stopRecordingCalls: 0
    property int stopCameraCalls: 0
    property int clearSourceCalls: 0

    function deviceIdAt(index) {
        const entry = cameras[Number(index)]
        return entry !== undefined && entry !== null && entry.id !== undefined ? String(entry.id) : ""
    }
    function refreshDevices() {
        deviceCount = cameras.length
    }
    function requestCameraPermission() {
        ++requestCameraPermissionCalls
        if (permissionStatus === "undetermined")
            permissionStatus = "granted"
        return true
    }
    function requestMicrophonePermission() {
        ++requestMicrophonePermissionCalls
        if (microphonePermissionStatus === "undetermined")
            microphonePermissionStatus = "granted"
        return true
    }
    function startCamera(deviceId) {
        const selectedId = String(deviceId === undefined || deviceId === null ? "" : deviceId)
        if (selectedId.length === 0)
            return false
        if (permissionStatus === "denied") {
            errorCode = "camera_permission_denied"
            lastError = "Camera permission was denied"
            cameraActive = false
            return false
        }
        cameraActive = true
        sourceActive = true
        sourceType = "camera"
        playing = false
        currentDeviceId = selectedId
        errorCode = ""
        lastError = ""
        return true
    }
    function stopCamera() {
        ++stopCameraCalls
        if (!cameraActive && sourceType !== "camera")
            return
        cameraActive = false
        if (sourceType === "camera") {
            sourceActive = false
            sourceType = "none"
        }
    }
    function clearSource() {
        ++clearSourceCalls
        sourceType = "none"
        sourceActive = false
        playing = false
        cameraActive = false
        errorCode = ""
        lastError = ""
    }
    function play() {
        if ((sourceType === "upload" || sourceType === "example") && sourceActive) {
            playing = true
            errorCode = ""
            lastError = ""
        } else {
            errorCode = "source_unavailable"
            lastError = "The selected media is not available"
        }
    }
    function pause() {
        if (playing)
            playing = false
    }
    function startRecording(outputPath) {
        ++startRecordingCalls
        if (recording) {
            errorCode = "recording_active"
            lastError = "Recording is already active"
            return false
        }
        if (!sourceActive && !cameraActive) {
            errorCode = "recording_no_source"
            lastError = "Select an input source before recording"
            return false
        }
        recording = true
        const requested = String(outputPath === undefined || outputPath === null ? "" : outputPath)
        recordingPath = requested.length > 0 ? requested
                : "/tmp/omegamorph-stub-recording-" + startRecordingCalls + ".mp4"
        errorCode = ""
        lastError = ""
        return true
    }
    function stopRecording(reason) {
        ++stopRecordingCalls
        if (!recording)
            return false
        recording = false
        return true
    }
    function openPermissionSettings() {
        ++openPermissionSettingsCalls
        if (!permissionSettingsAvailable) {
            lastError = "System settings could not be opened on this platform"
            return false
        }
        lastError = ""
        return true
    }
    function selectUpload(sourceUrl) {
        const info = inspectUpload(sourceUrl)
        if (!info.valid) {
            errorCode = info.code
            lastError = info.message
            return false
        }
        sourceType = "upload"
        sourceActive = true
        playing = false
        errorCode = ""
        lastError = ""
        return true
    }
    function reset() {
        currentDeviceName = ""
        currentDeviceId = ""
        sourceType = "none"
        sourceActive = false
        recording = false
        mirrored = true
        lastError = ""
        permissionStatus = "granted"
        recordingPath = ""
        cameras = []
        deviceCount = 0
        cameraActive = false
        playing = false
        errorCode = ""
        microphonePermissionStatus = "granted"
        permissionSettingsAvailable = true
        openPermissionSettingsCalls = 0
        requestCameraPermissionCalls = 0
        requestMicrophonePermissionCalls = 0
        startRecordingCalls = 0
        stopRecordingCalls = 0
        stopCameraCalls = 0
        clearSourceCalls = 0
    }
    function inspectUpload(sourceUrl) {
        const value = String(sourceUrl)
        const lower = value.toLowerCase()
        if (!lower.endsWith(".mp4") && !lower.endsWith(".webm") && !lower.endsWith(".mov"))
            return { valid: false, code: "source_type", message: "Choose an MP4, WebM, or MOV video" }
        return {
            valid: true,
            code: "",
            message: "",
            url: value,
            path: value,
            fileName: value.substring(value.lastIndexOf("/") + 1),
            bytes: 1024
        }
    }
    function selectExample(sourceUrl) {
        const value = String(sourceUrl === undefined || sourceUrl === null ? "" : sourceUrl)
        if (value.length === 0)
            return false
        sourceType = "example"
        sourceActive = true
        playing = false
        errorCode = ""
        lastError = ""
        return true
    }
    function bindStageVideoOutput(output) {
        return true
    }
    function unbindStageVideoOutput() {
    }
    function bindPipVideoOutput(output) {
        return true
    }
    function unbindPipVideoOutput() {
    }
    function bindInputVideoOutput(output) {
        return true
    }
    function unbindInputVideoOutput() {
    }
}
