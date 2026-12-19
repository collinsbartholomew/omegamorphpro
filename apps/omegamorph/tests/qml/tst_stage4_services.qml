import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "Stage4Services"
    visible: true

    Component { id: creditComp; CreditBalance {} }
    Component { id: connectionComp; ConnectionPill {} }
    Component { id: contactComp; ContactDialog {} }
    Component { id: accountComp; AccountMenu {} }
    Component { id: spyComp; SignalSpy {} }

    function init() {
        Billing.totalCredits = 0
        Billing.creditBalance = 0
        Billing.bonusBalance = 0
        Session.stateName = "idle"
        Session.connectionQuality = "good"
        Session.reconnecting = false
        Session.roundTripTimeMs = -1
        Session.lastError = ""
        Auth.authenticated = false
        Auth.logoutCalls = 0
        Auth.profile = null
        Auth.email = ""
        Api.reset()
        App.notifications = []
        App.navigatedRoutes = []
        App.currentRoute = "/"
        App.activeDialog = ""
        App.dialogData = null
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

    function test_credit_balance_tracks_server_snapshot() {
        Billing.totalCredits = 1234
        const balance = createTemporaryObject(creditComp, root)
        compare(balance.formattedCredits, "1,234")
        compare(balance.credits, 1234)
        balance.showLabel = true
        Billing.totalCredits = 1234.567
        compare(balance.formattedCredits, "1,234.567")
        verify(balance.Accessible.name.indexOf("1,234.567") >= 0)
        Billing.totalCredits = -12.5
        compare(balance.formattedCredits, "-12.5")
        Billing.totalCredits = NaN
        compare(balance.formattedCredits, "0")
    }

    function test_connection_pill_reflects_livekit_states() {
        Session.stateName = "connected"
        Session.connectionQuality = "good"
        Session.roundTripTimeMs = 42.4
        const pill = createTemporaryObject(connectionComp, root)
        compare(pill.label, "GOOD CONNECTION")
        compare(pill.barCount, 4)
        compare(pill.latencyDetail, "ROUND TRIP: 42 MS")
        Session.connectionQuality = "poor"
        compare(pill.label, "UNSTABLE CONNECTION")
        compare(pill.barCount, 2)
        Session.reconnecting = true
        verify(pill.label.indexOf("RECONNECTING") >= 0)
        compare(pill.barCount, 0)
        Session.reconnecting = false
        Session.stateName = "error"
        Session.lastError = "platform_budget_exhausted"
        compare(pill.label, "CONNECTION ERROR")
        compare(pill.detail, "platform_budget_exhausted")
        compare(pill.barCount, 0)
    }

    function test_account_service_navigation_and_logout() {
        Auth.authenticated = true
        Auth.profile = { display_name: "Ada Lovelace", email: "ada@example.com" }
        const menu = createTemporaryObject(accountComp, root)
        compare(menu.displayName, "Ada Lovelace")
        compare(menu.profileEmail, "ada@example.com")
        menu.openUsage()
        compare(App.currentRoute, "/usage")
        menu.openApiKeys()
        compare(App.currentRoute, "/api-keys")
        menu.openBilling()
        compare(App.currentRoute, "/billing")
        menu.signOut()
        compare(Auth.logoutCalls, 1)
        compare(Auth.authenticated, false)
    }

    function test_support_validation_blocks_transport() {
        const dialog = createTemporaryObject(contactComp, root)
        dialog.submit()
        compare(dialog.validationAttempted, true)
        compare(dialog.validForm(), false)
        compare(dialog.submitting, false)
        compare(dialog.pendingOperation, 0)
        compare(Api.lastRequest, null)
        verify(dialog.messageError("short").length > 0)
        verify(dialog.emailError("invalid").length > 0)
    }

    function test_support_submission_success() {
        const dialog = createTemporaryObject(contactComp, root)
        fillSupport(dialog)
        dialog.submit()
        compare(dialog.validForm(), true)
        compare(dialog.submitting, true)
        verify(dialog.pendingOperation > 0)
        compare(Api.lastRequest.path, "/api/v1/support/tickets")
        compare(Api.lastRequest.subject, "CONTACT INQUIRY")
        verify(Api.lastRequest.message.indexOf("Ada") >= 0)
        verify(Api.lastRequest.message.indexOf("LUCY REALTIME") >= 0)
        const operation = dialog.pendingOperation
        Api.finish(operation, { ok: true })
        compare(dialog.submitting, false)
        compare(dialog.pendingOperation, 0)
        compare(dialog.submissionError, "")
        compare(dialog.firstName, "")
        compare(App.notifications.length, 1)
        compare(App.notifications[0].type, "success")
    }

    function test_support_submission_failure_is_recoverable() {
        const dialog = createTemporaryObject(contactComp, root)
        fillSupport(dialog)
        dialog.submit()
        const operation = dialog.pendingOperation
        verify(operation > 0)
        Api.finish(operation, { ok: false, message: "Support unavailable" })
        compare(dialog.submitting, false)
        compare(dialog.pendingOperation, 0)
        compare(dialog.submissionError, "Support unavailable")
        compare(dialog.firstName, "Ada")
        compare(App.notifications.length, 1)
        compare(App.notifications[0].type, "error")
        dialog.submit()
        compare(dialog.submitting, true)
        verify(dialog.pendingOperation > operation)
        compare(Api.lastRequest.operationId, dialog.pendingOperation)
    }

    function test_auth_login_register_reset_and_app_sync() {
        const signedInSpy = createTemporaryObject(spyComp, root, { target: Auth, signalName: "signedIn" })
        const resetSpy = createTemporaryObject(spyComp, root, { target: Auth, signalName: "passwordResetRequested" })
        compare(Auth.authenticated, false)
        compare(App.authenticated, false)

        // Login is requested as an operation; the app-level flag stays down
        // until the session is signed in.
        const loginOp = Auth.login("ada@example.com", "secret-password")
        verify(loginOp > 0)
        verify(Auth.busy)
        compare(Auth.lastLoginEmail, "ada@example.com")
        compare(Auth.authenticated, false)
        compare(App.authenticated, false)
        Auth.signIn({ display_name: "Ada Lovelace", email: "ada@example.com" })
        verify(Auth.authenticated)
        compare(App.authenticated, true)
        compare(signedInSpy.count, 1)
        compare(Auth.profile.email, "ada@example.com")

        // Logout propagates to the app-level flag.
        Auth.logout()
        verify(!Auth.authenticated)
        compare(App.authenticated, false)

        // Registration request flow.
        const registerOp = Auth.registerAccount("grace@example.com", "pw-123456", "Grace Hopper", true, "")
        verify(registerOp > 0)
        compare(Auth.lastRegistrationEmail, "grace@example.com")
        Auth.signIn({ display_name: "Grace Hopper", email: "grace@example.com" })
        verify(Auth.authenticated)
        compare(App.authenticated, true)

        // Password reset request emits its signal; completion records the token.
        const requestOp = Auth.requestPasswordReset("grace@example.com")
        verify(requestOp > 0)
        compare(resetSpy.count, 1)
        compare(Auth.lastResetEmail, "grace@example.com")
        const doneOp = Auth.resetPassword("token-123", "new-password", "grace@example.com")
        verify(doneOp > 0)
        compare(Auth.lastResetToken, "token-123")
        verify(Auth.authenticated)
    }

    function findNamed(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible !== null && item.Accessible.name === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findNamed(item.children[index], name)
            if (match !== null)
                return match
        }
        return null
    }

    function test_auth_email_code_and_google_flows() {
        const authComp = Qt.createComponent("../../qml/pages/AuthPage.qml")
        compare(authComp.status, Component.Ready, String(authComp.errorString()))
        const page = createTemporaryObject(authComp, root, { width: 1024, height: 900 })
        verify(page !== null)
        Auth.authenticated = false
        Auth.otpCodeSent = false
        Auth.pendingOtpEmail = ""
        Auth.googleAuthAvailable = false
        Auth.errorMessage = ""

        // The password-free email-code flow replaces the password form.
        page.emailInput.text = "ada@example.com"
        const codeLink = findNamed(page, "EMAIL ME A SIGN-IN CODE")
        verify(codeLink !== null)
        codeLink.clicked()
        compare(page.mode, "code")
        compare(page.passwordInput.visible, false)

        const sendButton = findNamed(page, "EMAIL ME A CODE")
        verify(sendButton !== null)
        sendButton.clicked()
        compare(Auth.lastOtpEmail, "ada@example.com")

        // The stub answers like the server: the code form replaces the send form.
        Auth.otpCodeSent = true
        Auth.pendingOtpEmail = "ada@example.com"
        Auth.otpCodeRequested("ada@example.com")
        compare(page.pendingAction, "")
        compare(page.subtitle.indexOf("ada@example.com") >= 0, true)
        page.codeInput.text = " 246 810 "
        const verifyButton = findNamed(page, "VERIFY CODE")
        verify(verifyButton !== null)
        verifyButton.clicked()
        // The page forwards the raw code; the C++ service normalizes pasted
        // spacing (covered by auth_session_integration).
        compare(Auth.lastOtpVerify, "ada@example.com| 246 810 ")
        Auth.otpCodeVerified()
        compare(page.pendingAction, "")

        // Back to sign-in restores the password form.
        page.setMode("login")
        compare(page.passwordInput.visible, true)

        // Google sign-in appears only when the server advertises it, opens the
        // browser, and surfaces the waiting notice.
        Auth.googleAuthAvailable = true
        Auth.googleAuthAvailabilityChanged()
        const googleButton = findNamed(page, "CONTINUE WITH GOOGLE")
        verify(googleButton !== null)
        Platform.openedUrls = []
        googleButton.clicked()
        const startOp = Auth.lastOperation
        verify(startOp > 0)
        Auth.googleAuthUrlReceived("https://accounts.example.test/oauth")
        compare(Platform.openedUrls.length, 1)
        compare(Platform.openedUrls[0], "https://accounts.example.test/oauth")
        compare(page.noticeMessage.length > 0, true)
        compare(page.noticeKind, "info")
        Auth.cancelGoogleAuth()
        page.destroy()
        wait(50)
    }
}
