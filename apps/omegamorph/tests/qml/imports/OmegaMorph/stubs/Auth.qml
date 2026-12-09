pragma Singleton
import QtQuick

QtObject {
    property var profile: null
    property string email: ""
    property string userId: ""
    property string displayName: ""
    property string avatarUrl: ""
    property string tier: ""
    property string plan: ""
    property real creditBalance: 0
    property real bonusBalance: 0
    property real totalBalance: 0
    property bool authenticated: false
    property bool ready: true
    property bool busy: false
    property bool restoring: false
    property bool hasStoredSession: false
    property string errorMessage: ""
    property string errorCode: ""
    property int logoutCalls: 0
    property int logoutAllCalls: 0
    property string lastLoginEmail: ""
    property string lastOtpEmail: ""
    property string lastOtpVerify: ""
    property string lastRegistrationEmail: ""
    property string lastResetEmail: ""
    property string lastResetToken: ""
    property int lastOperation: 0

    signal storedSessionChanged()
    signal errorChanged()
    signal signedIn()
    signal signedOut()
    signal sessionExpired()
    signal registrationCompleted()
    signal loginCompleted()
    signal refreshCompleted(bool success)
    signal passwordResetRequested()
    signal passwordResetCompleted()
    signal otpCodeRequested(string email)
    signal otpCodeVerified()
    signal otpStateChanged()
    signal googleAuthAvailabilityChanged()
    signal googleAuthUrlReceived(url url)
    signal googleAuthFailed(string message)
    signal logoutCompleted(bool serverConfirmed)
    signal logoutAllCompleted(bool success)

    property bool otpCodeSent: false
    property string pendingOtpEmail: ""
    property bool googleAuthAvailable: false
    property bool googleAuthPending: false

    onOtpCodeSentChanged: otpStateChanged()
    onPendingOtpEmailChanged: otpStateChanged()
    onGoogleAuthAvailableChanged: googleAuthAvailabilityChanged()

    function clearError() {
        errorMessage = ""
        errorCode = ""
        errorChanged()
    }

    function login(email, password) {
        lastLoginEmail = String(email)
        busy = true
        busyChanged()
        lastOperation = ++lastOperation
        return lastOperation
    }

    function requestOtpCode(email) {
        lastOtpEmail = String(email)
        busy = true
        busyChanged()
        lastOperation = ++lastOperation
        return lastOperation
    }

    function verifyOtpCode(email, code) {
        lastOtpVerify = String(email) + "|" + String(code)
        busy = true
        busyChanged()
        lastOperation = ++lastOperation
        return lastOperation
    }

    function refreshGoogleAuthAvailability() {
        lastOperation = ++lastOperation
        return lastOperation
    }

    function startGoogleAuth() {
        busy = true
        busyChanged()
        lastOperation = ++lastOperation
        return lastOperation
    }

    function cancelGoogleAuth() {
        googleAuthPending = false
        googleAuthPendingChanged()
    }

    function registerAccount(email, password, displayName, acceptedTerms, referralCode) {
        lastRegistrationEmail = String(email)
        busy = true
        busyChanged()
        lastOperation = ++lastOperation
        return lastOperation
    }

    function restoreSession() {
        restoring = true
        restoringChanged()
        lastOperation = ++lastOperation
        return lastOperation
    }

    function refreshSession() {
        busy = true
        busyChanged()
        lastOperation = ++lastOperation
        return lastOperation
    }

    function requestPasswordReset(email) {
        lastResetEmail = String(email)
        lastOperation = ++lastOperation
        passwordResetRequested()
        return lastOperation
    }

    function resetPassword(token, password, email) {
        lastResetToken = String(token)
        lastOperation = ++lastOperation
        return lastOperation
    }

    function logout() {
        ++logoutCalls
        authenticated = false
        profile = null
        signedOut()
        logoutCompleted(true)
        lastOperation = ++lastOperation
        return lastOperation
    }

    function logoutAll() {
        ++logoutAllCalls
        logoutAllCompleted(true)
        lastOperation = ++lastOperation
        return lastOperation
    }

    function signIn(nextProfile) {
        profile = nextProfile
        email = nextProfile && nextProfile.email !== undefined ? String(nextProfile.email) : ""
        authenticated = true
        signedIn()
    }

    function reset() {
        profile = null
        email = ""
        userId = ""
        displayName = ""
        avatarUrl = ""
        tier = ""
        plan = ""
        creditBalance = 0
        bonusBalance = 0
        totalBalance = 0
        authenticated = false
        ready = true
        busy = false
        restoring = false
        hasStoredSession = false
        errorMessage = ""
        errorCode = ""
        logoutCalls = 0
        logoutAllCalls = 0
        lastLoginEmail = ""
        lastRegistrationEmail = ""
        lastResetEmail = ""
        lastResetToken = ""
        lastOperation = 0
    }
}