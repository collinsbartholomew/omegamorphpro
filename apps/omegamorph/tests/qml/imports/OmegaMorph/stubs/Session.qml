pragma Singleton
import QtQuick

QtObject {
    id: root

    property string stateName: "idle"
    property string connectionQuality: "good"
    property bool reconnecting: false
    property real roundTripTimeMs: -1
    property string lastError: ""
    property bool idleConfirmationOpen: false
    property int idleSecondsRemaining: 30
    property bool active: false
    property bool hasFirstFrame: false
    property string statusText: ""
    property string model: "lucy-2.6"
    property string characterId: ""
    property string prompt: ""
    property url referenceImage: ""
    property bool enhancePrompt: false
    property bool fastHd: false
    property int stopSessionCalls: 0
    property int confirmActiveCalls: 0
    property bool canStart: true
    property bool canReconnectNow: true
    property real creditsPerSecond: 0
    property string errorCode: ""
    property real generationSeconds: 0
    property int maxReconnectAttempts: 3
    property int queuePosition: 0
    property int queueSize: 0
    property int reconnectAttempt: 0
    property string sessionId: ""
    property int startSessionCalls: 0
    property int reconnectCalls: 0
    property int notifyUserActivityCalls: 0

    signal idleConfirmationChanged()
    signal sessionStarted(string sessionId)

    function startSession(modelId, characterId, tier) {
        ++startSessionCalls
        if (active) {
            errorCode = "session_active"
            lastError = "A realtime session is already active"
            return false
        }
        const selectedModel = modelId === undefined || String(modelId).trim().length === 0
                ? model : String(modelId).trim()
        if (selectedModel.length === 0 || selectedModel.length > 64) {
            errorCode = "invalid_model"
            lastError = "A valid model must be selected"
            stateName = "error"
            return false
        }
        const selectedTier = tier === undefined || String(tier).trim().length === 0
                ? "standard" : String(tier).trim().toLowerCase()
        if (selectedTier !== "standard" && selectedTier !== "hd") {
            errorCode = "invalid_tier"
            lastError = "The session tier must be standard or HD"
            stateName = "error"
            return false
        }
        root.model = selectedModel
        if (characterId !== undefined && String(characterId).length > 0)
            root.characterId = String(characterId)
        root.active = true
        root.stateName = "connected"
        root.connectionQuality = "good"
        root.reconnecting = false
        root.reconnectAttempt = 0
        root.queuePosition = 0
        root.queueSize = 0
        root.sessionId = "stub-session-" + root.startSessionCalls
        root.hasFirstFrame = true
        root.creditsPerSecond = 0.5
        root.generationSeconds = 0
        root.errorCode = ""
        root.lastError = ""
        root.statusText = "Connected"
        sessionStarted(root.sessionId)
        return true
    }

    function reconnect() {
        ++reconnectCalls
        if (!active)
            return
        if (reconnecting)
            reconnectAttempt = Math.min(reconnectAttempt + 1, maxReconnectAttempts)
        reconnecting = true
        // The loopback driver recovers immediately and deterministically.
        reconnecting = false
        connectionQuality = "good"
        stateName = "connected"
        canReconnectNow = true
    }

    function notifyUserActivity() {
        ++notifyUserActivityCalls
        if (active)
            confirmActive()
    }

    function stopSession(reason) {
        ++stopSessionCalls
        active = false
        stateName = "idle"
        sessionId = ""
        statusText = ""
        creditsPerSecond = 0
        generationSeconds = 0
        reconnecting = false
        reconnectAttempt = 0
        hasFirstFrame = false
    }

    function reset() {
        stateName = "idle"
        connectionQuality = "good"
        reconnecting = false
        roundTripTimeMs = -1
        lastError = ""
        idleConfirmationOpen = false
        idleSecondsRemaining = 30
        active = false
        hasFirstFrame = false
        statusText = ""
        model = "lucy-2.6"
        characterId = ""
        prompt = ""
        referenceImage = ""
        enhancePrompt = false
        fastHd = false
        stopSessionCalls = 0
        confirmActiveCalls = 0
        canStart = true
        canReconnectNow = true
        creditsPerSecond = 0
        errorCode = ""
        generationSeconds = 0
        queuePosition = 0
        queueSize = 0
        reconnectAttempt = 0
        sessionId = ""
        startSessionCalls = 0
        reconnectCalls = 0
        notifyUserActivityCalls = 0
    }
    function confirmActive() {
        ++confirmActiveCalls
        idleConfirmationOpen = false
        idleConfirmationChanged()
    }
    function setModel(value) {
        model = value
    }
    function setCharacterId(value) {
        characterId = String(value)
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
