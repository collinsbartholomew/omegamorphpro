pragma Singleton
import QtQuick

QtObject {
    property var license: ({})
    property var creditSnapshot: ({})
    property bool preferCreditSnapshot: false
    property string maskedSecret: ""
    property string pendingActivationMask: ""
    property bool activationCompleted: false
    property bool revealConsumed: false
    property bool activationSecretAvailable: false
    property int statusOperation: 0
    property int activationOperation: 0
    property bool statusLoaded: false
    property string statusError: ""
    property string activationError: ""
    property bool licenseFound: false
    property bool licenseValid: false
    property bool creditsLoading: false
    property bool creditsAvailable: true
    property string creditsError: ""
    property double creditBalance: 100
    property double bonusBalance: 20
    property double totalCredits: 120

    // Mirrors the LicenseController CONSTANT contract surface: generic
    // API-key administration is never supported by the Rust service.
    property bool genericKeyAdminSupported: false
    property bool genericKeyAdminAvailable: false
    property bool canCreateKey: false
    property bool canEditKey: false
    property bool canDeleteKey: false
    property bool canRevokeKey: false
    property bool canManageCreditLimits: false
    property string genericKeyAdminUnavailableReason: "THE SERVICE SUPPORTS PRODUCT-LICENSE ACTIVATION, LOOKUP, AND STATUS ONLY. GENERIC API-KEY CREATION, EDITING, DELETION, REVOCATION, QUOTAS, USAGE ATTRIBUTION, AND MANAGEMENT KEYS ARE UNAVAILABLE."
    readonly property string displayedSecret: maskedSecret.length > 0 ? maskedSecret : "PROTECTED · PLAINTEXT NOT RETURNED"

    property int activationCalls: 0
    property int copyCalls: 0
    property int clearCalls: 0
    property int nextOperation: 0
    property string lastActivationKey: ""

    signal activationSucceeded()
    signal statusRefreshed()
    signal operationFailed(string message)

    function activate(key) {
        ++activationCalls
        lastActivationKey = String(key)
        activationOperation = ++nextOperation
        activationCompleted = false
        revealConsumed = false
        activationSecretAvailable = false
        pendingActivationMask = "••••••••"
        return activationOperation
    }

    function completeActivation() {
        activationOperation = 0
        pendingActivationMask = ""
        activationCompleted = true
        activationSecretAvailable = true
        revealConsumed = false
        maskedSecret = "TES••••KEY"
        licenseFound = true
        licenseValid = true
        statusLoaded = true
        license = {
            found: true,
            valid: true,
            active: true,
            expired: false,
            plan: "pro",
            product: "secondary",
            activatedAt: "2026-01-01T00:00:00Z",
            expiryProvided: true,
            expiresAt: "2030-01-01T00:00:00Z",
            deviceBound: true
        }
        creditSnapshot = { total: 120, purchased: 100, bonus: 20 }
        preferCreditSnapshot = true
        statusOperation = ++nextOperation
        activationSucceeded()
    }

    function copyActivationSecretToClipboard() {
        if (!activationSecretAvailable)
            return false
        ++copyCalls
        activationSecretAvailable = false
        revealConsumed = true
        return true
    }

    function clearActivationSecret() {
        ++clearCalls
        activationSecretAvailable = false
        revealConsumed = true
    }

    function refreshStatus(key) {
        statusOperation = ++nextOperation
        return statusOperation
    }

    function refreshCredits() {
        return ++nextOperation
    }

    function refresh() {
        refreshStatus("")
        return refreshCredits() !== 0
    }

    function resetLicense() {
        license = ({})
        creditSnapshot = ({})
        preferCreditSnapshot = false
        maskedSecret = ""
        pendingActivationMask = ""
        activationCompleted = false
        revealConsumed = false
        activationSecretAvailable = false
        statusOperation = 0
        activationOperation = 0
        statusLoaded = false
        statusError = ""
        activationError = ""
        licenseFound = false
        licenseValid = false
    }

    function reset() {
        resetLicense()
        activationCalls = 0
        copyCalls = 0
        clearCalls = 0
        nextOperation = 0
        lastActivationKey = ""
        creditsLoading = false
        creditsAvailable = true
        creditsError = ""
        creditBalance = 100
        bonusBalance = 20
        totalCredits = 120
    }
}
