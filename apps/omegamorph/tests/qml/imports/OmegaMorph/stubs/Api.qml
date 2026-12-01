pragma Singleton
import QtQuick

// Test-local stand-in for the C++ ApiClient singleton.
//
// Contract parity with src/services/ApiClient.cpp: request methods return a
// nonzero operation id immediately. Invalid support-ticket input is queued and
// then fails validation through requestFinished, just as ApiClient does.
// Valid requests remain pending until the test supplies the server response.
QtObject {
    property string baseUrl: ""
    property var lastRequest: null
    property int nextOperation: 0
    property var pendingValidationResults: ({})

    signal requestFinished(var operationId, var result)

    function createSupportTicket(subject, message) {
        const normalizedSubject = String(subject).trim()
        const normalizedMessage = String(message).trim()
        ++nextOperation
        const operationId = nextOperation
        if (normalizedSubject.length === 0 || normalizedSubject.length > 200
                || normalizedMessage.length === 0 || normalizedMessage.length > 4000) {
            pendingValidationResults[operationId] = {
                ok: false,
                code: "invalid_argument",
                message: "Support subject and message are invalid"
            }
            Qt.callLater(function() {
                const result = pendingValidationResults[operationId]
                if (result === undefined)
                    return
                delete pendingValidationResults[operationId]
                requestFinished(operationId, result)
            })
            return operationId
        }
        lastRequest = {
            operationId: operationId,
            method: "POST",
            path: "/api/v1/support/tickets",
            subject: normalizedSubject,
            message: normalizedMessage
        }
        return operationId
    }

    function normalizeKey(key) {
        return String(key || "").trim().toUpperCase()
    }

    function fetchKeyStatus(key) {
        ++nextOperation
        lastRequest = { operationId: nextOperation, method: "POST", path: "/api/v1/keys/status", key: normalizeKey(key) }
        return nextOperation
    }

    function lookupKey(key) {
        ++nextOperation
        lastRequest = { operationId: nextOperation, method: "POST", path: "/api/v1/keys/lookup", key: normalizeKey(key) }
        return nextOperation
    }

    function activateLicenseKey(key) {
        ++nextOperation
        lastRequest = { operationId: nextOperation, method: "POST", path: "/api/v1/keys/validate", key: normalizeKey(key) }
        return nextOperation
    }

    function validateKey(key) {
        return activateLicenseKey(key)
    }

    function finish(operationId, result) {
        if (pendingValidationResults[operationId] !== undefined)
            delete pendingValidationResults[operationId]
        requestFinished(operationId, result)
    }

    function reset() {
        lastRequest = null
        nextOperation = 0
        pendingValidationResults = ({})
    }
}
