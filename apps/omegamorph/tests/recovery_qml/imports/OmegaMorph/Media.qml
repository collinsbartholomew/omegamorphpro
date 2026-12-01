pragma Singleton
import QtQuick

QtObject {
    property string currentDeviceName: "Fake camera"
    property string currentDeviceId: "fake-camera"
    property string sourceType: "none"
    property bool sourceActive: false
    property bool cameraActive: false
    property bool playing: false
    property bool recording: false
    property bool mirrored: true
    property string lastError: ""
    property string errorCode: ""
    property string permissionStatus: "granted"
    property string microphonePermissionStatus: "granted"
    property string recordingPath: ""
    property var cameras: []
    property int deviceCount: 0
    property bool grantOnRetry: false
    property int refreshPermissionsCalls: 0
    property int startCameraCalls: 0
    property int openPermissionSettingsCalls: 0

    function applyRetryDecision() {
        if (!grantOnRetry)
            return
        permissionStatus = "granted"
        microphonePermissionStatus = "granted"
    }
    function deviceIdAt(index) {
        return index >= 0 && index < cameras.length ? String(cameras[index].id) : ""
    }
    function refreshDevices() {
    }
    function refreshPermissions() {
        ++refreshPermissionsCalls
        applyRetryDecision()
    }
    function startCamera(deviceId) {
        ++startCameraCalls
        ++refreshPermissionsCalls
        applyRetryDecision()
        if (permissionStatus === "denied" || microphonePermissionStatus === "denied") {
            lastError = "Camera or microphone permission was denied"
            errorCode = "camera_permission_denied"
            return false
        }
        currentDeviceId = String(deviceId)
        sourceType = "camera"
        sourceActive = true
        cameraActive = true
        lastError = ""
        errorCode = ""
        return true
    }
    function openPermissionSettings() {
        ++openPermissionSettingsCalls
        return true
    }
    function stopCamera() {
        cameraActive = false
        sourceActive = false
    }
    function play() {
        playing = true
    }
    function pause() {
        playing = false
    }
    function startRecording(path) {
        if (!sourceActive)
            return false
        recording = true
        recordingPath = path
        return true
    }
    function stopRecording(reason) {
        recording = false
        return true
    }
    function selectUpload(sourceUrl) {
        sourceType = "upload"
        sourceActive = true
        return true
    }
    function selectExample(sourceUrl) {
        sourceType = "example"
        sourceActive = true
        return true
    }
    function inspectUpload(sourceUrl) {
        return { valid: true, code: "", message: "" }
    }
}
