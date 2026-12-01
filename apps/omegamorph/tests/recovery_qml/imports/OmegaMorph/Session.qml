pragma Singleton
import QtQuick

QtObject {
    property string stateName: "idle"
    property string connectionQuality: "good"
    property bool reconnecting: false
    property bool canReconnectNow: false
    property bool applicationActive: true
    property bool suspended: false
    property real roundTripTimeMs: -1
    property string lastError: ""
    property string errorCode: ""
    property bool idleConfirmationOpen: false
    property int idleSecondsRemaining: 30
    property bool active: false
    property bool canStart: true
    property bool hasFirstFrame: false
    property string statusText: ""
    property string model: "lucy-2.6"
    property string prompt: ""
    property string referenceImage: ""
    property bool enhancePrompt: false
    property bool fastHd: false
    property int queuePosition: 0
    property int queueSize: 0
    property int reconnectAttempt: 0
    property int maxReconnectAttempts: 5
    property real generationSeconds: 0
    property real creditsPerSecond: 0
    property int stopSessionCalls: 0
    property int confirmActiveCalls: 0
    property int reconnectCalls: 0

    signal sessionStarted(string sessionId)

    function reconnect() {
        ++reconnectCalls
    }
    function stopSession() {
        ++stopSessionCalls
        active = false
    }
    function confirmActive() {
        ++confirmActiveCalls
    }
    function notifyUserActivity() {
    }
    function setModel(value) {
        model = value
    }
    function setPrompt(value) {
        prompt = value
    }
    function setEnhancePrompt(value) {
        enhancePrompt = value
    }
    function setFastHd(value) {
        fastHd = value
    }
    function setReferenceImage(source) {
        referenceImage = source
    }
    function clearReferenceImage() {
        referenceImage = ""
    }
    function submitPrompt(text) {
        if (text !== undefined)
            prompt = text
        return active
    }
}
