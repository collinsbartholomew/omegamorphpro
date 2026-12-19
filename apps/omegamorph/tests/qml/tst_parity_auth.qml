import QtQuick
import QtQuick.Layouts
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "ParityAuth"
    visible: true

    Component { id: spyComp; SignalSpy {} }
    Component { id: accountMenuComp; AccountMenu {} }

    function makePage() {
        const comp = Qt.createComponent("../../qml/pages/AuthPage.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const page = createTemporaryObject(comp, root, { width: 1024, height: 900 })
        verify(page !== null)
        return page
    }

    function makeAccount(name) {
        const comp = Qt.createComponent("../../qml/account/" + name + ".qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        const item = createTemporaryObject(comp, root)
        verify(item !== null)
        return item
    }

    function walk(item, visit, seen) {
        if (item === null || item === undefined)
            return
        if (seen.indexOf(item) >= 0)
            return
        seen.push(item)
        visit(item)
        const lists = []
        if (item.children !== undefined && item.children !== null)
            lists.push(item.children)
        if (item.contentData !== undefined && item.contentData !== null)
            lists.push(item.contentData)
        for (const list of lists) {
            if (list.length === undefined)
                continue
            for (let i = 0; i < list.length; ++i)
                walk(list[i], visit, seen)
        }
    }

    function findNamed(item, name) {
        let found = null
        walk(item, function(entry) {
            if (found === null && entry.Accessible !== undefined && entry.Accessible !== null
                    && entry.Accessible.name === name)
                found = entry
        }, [])
        return found
    }

    function findButton(item, name) {
        const matches = findAll(item, function(entry) {
            return entry.visible !== false && entry.Accessible !== undefined && entry.Accessible !== null
                && entry.Accessible.role === Accessible.Button && entry.Accessible.name === name
        })
        return matches.length > 0 ? matches[0] : null
    }

    function findByObjectName(item, objectName) {
        let found = null
        walk(item, function(entry) {
            if (found === null && entry.objectName === objectName)
                found = entry
        })
        return found
    }

    function findAll(item, predicate) {
        const found = []
        walk(item, function(entry) {
            if (predicate(entry))
                found.push(entry)
        }, [])
        return found
    }

    function popupOf(menuButton) {
        for (let i = 0; i < menuButton.data.length; ++i) {
            const entry = menuButton.data[i]
            if (entry !== null && entry.opened !== undefined && entry.count !== undefined)
                return entry
        }
        return null
    }

    function menuItemsOf(popup) {
        const items = []
        for (let i = 0; i < popup.contentData.length; ++i) {
            const entry = popup.contentData[i]
            if (entry.objectName !== undefined && entry.objectName.length > 0)
                items.push(entry)
        }
        return items
    }

    function init() {
        Auth.reset()
        Auth.otpCodeSent = false
        Auth.pendingOtpEmail = ""
        Auth.googleAuthAvailable = false
        Auth.googleAuthPending = false
        Auth.errorMessage = ""
        Auth.errorCode = ""
        Auth.ready = true
        Auth.restoring = false
        Auth.hasStoredSession = false
        Auth.busy = false
        Auth.authenticated = false
        Auth.profile = null
        Auth.email = ""
        Auth.userId = ""
        Auth.displayName = ""
        Auth.avatarUrl = ""
        Auth.tier = ""
        Auth.plan = ""
        Auth.creditBalance = 0
        Auth.bonusBalance = 0
        Auth.totalBalance = 0
        App.currentRoute = "/"
        App.pendingRoute = ""
        App.activeDialog = ""
        App.dialogData = null
        App.lastDialogData = null
        App.windowWidth = 1280
        App.windowHeight = 800
        Platform.openedUrls = []
        Platform.failNextOpen = false
        Platform.lastError = ""
        Billing.totalCredits = 120
    }

    function test_mode_transitions_and_titles() {
        const page = makePage()
        compare(page.mode, "login")
        compare(page.title, "WELCOME BACK")
        verify(page.setMode("register"))
        compare(page.mode, "register")
        compare(page.title, "CREATE YOUR ACCOUNT")
        verify(page.setMode("reset-request"))
        compare(page.title, "RESET YOUR PASSWORD")
        verify(page.setMode("reset"))
        compare(page.mode, "reset")
        verify(page.setMode("code"))
        compare(page.mode, "code")
        compare(page.title, "CHECK YOUR EMAIL")
        compare(page.setMode("bogus"), false)
        compare(page.setMode("login"), true)
        // Mode switches are blocked while a credential operation is pending.
        page.pendingAction = "login"
        compare(page.setMode("register"), false)
        page.pendingAction = ""
        verify(page.setMode("register"))
        compare(page.mode, "register")
    }

    function test_login_validation_and_field_focus() {
        const page = makePage()
        const emailInput = findNamed(page, "EMAIL ADDRESS")
        const passwordInput = findNamed(page, "PASSWORD")
        verify(emailInput !== null)
        verify(passwordInput !== null)

        page.emailInput.text = "not-an-email"
        verify(!page.submitLogin())
        compare(page.errorField, "email")
        compare(page.fieldError, "ENTER A VALID EMAIL ADDRESS.")
        tryVerify(function() { return emailInput.activeFocus }, 1000)

        page.emailInput.text = "ada@example.com"
        page.passwordInput.text = "short"
        verify(!page.submitLogin())
        compare(page.errorField, "password")
        compare(page.fieldError, "PASSWORD MUST BE 8 TO 72 UTF-8 BYTES.")
        tryVerify(function() { return passwordInput.activeFocus }, 1000)

        page.passwordInput.text = "long-enough-password"
        const op = page.submitLogin()
        verify(op > 0)
        compare(page.pendingAction, "login")
        compare(Auth.lastLoginEmail, "ada@example.com")
        compare(page.controlsLocked, true)
        compare(findButton(page, "SIGNING IN").enabled, false)

        // A server error clears the pending state and is surfaced.
        Auth.errorMessage = "Email or password is incorrect."
        Auth.errorCode = "invalid_credentials"
        Auth.errorChanged()
        compare(page.pendingAction, "")
        verify(findNamed(page, "Email or password is incorrect.") !== null)
        verify(page.submitLogin() > 0)
        Auth.loginCompleted()
        compare(page.pendingAction, "")
        compare(page.successMessage.length > 0, true)
        compare(page.passwordInput.text, "")
    }

    function test_registration_validation_terms_and_focus() {
        const page = makePage()
        verify(page.setMode("register"))
        const displayName = findNamed(page, "DISPLAY NAME (OPTIONAL)")
        const emailInput = findNamed(page, "EMAIL ADDRESS")
        const passwordInput = findNamed(page, "PASSWORD")
        const confirmInput = findNamed(page, "CONFIRM PASSWORD")
        const referralInput = findNamed(page, "REFERRAL CODE (OPTIONAL)")
        const terms = findNamed(page, "I ACCEPT THE TERMS AND CONDITIONS")
        verify(displayName !== null && emailInput !== null && passwordInput !== null)
        verify(confirmInput !== null && referralInput !== null && terms !== null)

        page.emailInput.text = "ada@example.com"
        page.passwordInput.text = "password-1"
        confirmInput.text = "password-2"
        verify(!page.submitRegistration())
        compare(page.errorField, "confirmPassword")
        compare(page.fieldError, "PASSWORDS DO NOT MATCH.")
        tryVerify(function() { return confirmInput.activeFocus }, 1000)

        confirmInput.text = "password-1"
        referralInput.text = "x".repeat(129)
        verify(!page.submitRegistration())
        compare(page.errorField, "referral")

        referralInput.text = ""
        verify(!page.submitRegistration())
        compare(page.errorField, "terms")
        tryVerify(function() { return terms.activeFocus }, 1000)

        displayName.text = "y".repeat(161)
        terms.checked = true
        verify(!page.submitRegistration())
        compare(page.errorField, "displayName")
        displayName.text = "Ada"

        const op = page.submitRegistration()
        verify(op > 0)
        compare(page.pendingAction, "register")
        compare(Auth.lastRegistrationEmail, "ada@example.com")
        Auth.registrationCompleted()
        compare(page.pendingAction, "")
        verify(page.successMessage.indexOf("ACCOUNT CREATED") === 0)
        compare(page.passwordInput.text, "")
        compare(displayName.text, "")
        compare(findNamed(page, "REFERRAL CODE (OPTIONAL)").text, "")
    }

    function test_password_reset_request_and_complete() {
        const page = makePage()
        verify(page.setMode("reset-request"))
        page.emailInput.text = "ada@example.com"
        const requestOp = page.submitResetRequest()
        verify(requestOp > 0)
        compare(Auth.lastResetEmail, "ada@example.com")
        // The stub answers synchronously, so the pending action is already cleared.
        compare(page.pendingAction, "")
        verify(page.successMessage.indexOf("RESET INSTRUCTIONS") === 0)

        const haveToken = findButton(page, "I HAVE A RESET TOKEN")
        verify(haveToken !== null)
        haveToken.clicked()
        compare(page.mode, "reset")

        // Invalid token is rejected locally and focuses the token field.
        page.resetToken = "short"
        verify(!page.submitCurrent())
        compare(page.errorField, "resetToken")
        compare(page.fieldError, "ENTER THE COMPLETE PASSWORD RESET TOKEN.")
        const tokenInput = findNamed(page, "RESET TOKEN")
        tryVerify(function() { return tokenInput.activeFocus }, 1000)

        const resetFixture = "reset-token-0123456789abcdef"
        page.resetToken = resetFixture
        findNamed(page, "NEW PASSWORD").text = "new-password-1"
        findNamed(page, "CONFIRM NEW PASSWORD").text = "different-1"
        verify(!page.submitCurrent())
        compare(page.errorField, "confirmNewPassword")
        findNamed(page, "CONFIRM NEW PASSWORD").text = "new-password-1"

        const op = page.submitCurrent()
        verify(op > 0)
        compare(page.pendingAction, "reset-complete")
        compare(Auth.lastResetToken, resetFixture)

        Auth.passwordResetCompleted()
        compare(page.mode, "login")
        verify(page.successMessage.indexOf("PASSWORD UPDATED") === 0)
        compare(page.resetToken, "")
        compare(page.passwordInput.text, "")
    }

    function test_email_code_mode_request_verify_and_email_change() {
        const page = makePage()
        const codeLink = findButton(page, "EMAIL ME A SIGN-IN CODE")
        verify(codeLink !== null)
        codeLink.clicked()
        compare(page.mode, "code")
        compare(page.passwordInput.visible, false)
        verify(page.codeInput.visible)

        page.emailInput.text = "ada@example.com"
        const op = page.submitCurrent()
        verify(op > 0)
        compare(page.pendingAction, "code-request")
        compare(Auth.lastOtpEmail, "ada@example.com")

        // The stub answers like the server: code form replaces the send form.
        Auth.otpCodeSent = true
        Auth.pendingOtpEmail = "ada@example.com"
        Auth.otpCodeRequested("ada@example.com")
        compare(page.pendingAction, "")
        verify(page.successMessage.indexOf("ada@example.com") >= 0)
        verify(page.subtitle.indexOf("ada@example.com") >= 0)
        compare(page.primaryText(), "VERIFY CODE")
        const codeInput = findNamed(page, "SIGN-IN CODE")
        verify(codeInput !== null)
        tryVerify(function() { return codeInput.activeFocus }, 1000)
        verify(findButton(page, "RESEND CODE") !== null)

        // Too-short code is rejected locally on the code field.
        codeInput.text = "12"
        verify(!page.submitCurrent())
        compare(page.errorField, "code")
        compare(page.fieldError, "ENTER THE SIGN-IN CODE FROM YOUR EMAIL.")
        tryVerify(function() { return codeInput.activeFocus }, 1000)

        codeInput.text = "246810"
        const verifyOp = page.submitCurrent()
        verify(verifyOp > 0)
        compare(page.pendingAction, "code-verify")
        compare(Auth.lastOtpVerify, "ada@example.com|246810")
        Auth.otpCodeVerified()
        compare(page.pendingAction, "")
        verify(page.successMessage.indexOf("CODE VERIFIED") === 0)
        compare(page.codeInput.text, "")

        // A different email must request a new code, not verify against the old one.
        Auth.otpCodeSent = true
        Auth.pendingOtpEmail = "ada@example.com"
        page.emailInput.text = "bob@example.com"
        compare(page.codeSentForEmail, false)
        compare(page.primaryText(), "EMAIL ME A CODE")
        const resendOp = page.submitCurrent()
        verify(resendOp > 0)
        compare(page.pendingAction, "code-request")
        compare(Auth.lastOtpEmail, "bob@example.com")
        Auth.pendingOtpEmail = "bob@example.com"
        Auth.otpCodeRequested("bob@example.com")
        compare(page.codeSentForEmail, true)

        findButton(page, "BACK TO SIGN IN").clicked()
        compare(page.mode, "login")
        compare(page.passwordInput.visible, true)
    }

    function test_code_mode_server_error_paths() {
        const page = makePage()
        page.mode = "code"
        page.emailInput.text = "ada@example.com"
        page.submitCurrent()
        Auth.otpCodeSent = true
        Auth.pendingOtpEmail = "ada@example.com"
        Auth.otpCodeRequested("ada@example.com")
        page.codeInput.text = "246810"
        verify(page.submitCurrent() > 0)
        compare(page.pendingAction, "code-verify")

        // Invalid code: pending cleared, error surfaced, form returns to request state.
        Auth.otpCodeSent = false
        Auth.errorMessage = "That code is incorrect or expired. Request a new one."
        Auth.errorCode = "invalid_code"
        Auth.errorChanged()
        compare(page.pendingAction, "")
        verify(findNamed(page, "That code is incorrect or expired. Request a new one.") !== null)
        compare(page.primaryText(), "EMAIL ME A CODE")
        compare(findButton(page, "RESEND CODE"), null)

        // Expired code and OTP-unavailable are surfaced too.
        Auth.errorMessage = "The code expired. Request a new one."
        Auth.errorCode = "code_expired"
        Auth.errorChanged()
        verify(findNamed(page, "The code expired. Request a new one.") !== null)
        Auth.errorMessage = "Email code delivery is unavailable right now. Try again later."
        Auth.errorCode = "otp_unavailable"
        Auth.errorChanged()
        verify(findNamed(page, "Email code delivery is unavailable right now. Try again later.") !== null)
    }

    function test_pending_locks_controls_and_restore() {
        const page = makePage()
        page.emailInput.text = "ada@example.com"
        page.passwordInput.text = "password-1"
        verify(page.submitLogin() > 0)
        compare(page.pendingAction, "login")
        compare(page.controlsLocked, true)
        compare(page.readyToSubmit(), false)
        compare(findNamed(page, "EMAIL ADDRESS").enabled, false)
        compare(findNamed(page, "PASSWORD").enabled, false)
        compare(findButton(page, "FORGOT PASSWORD?").enabled, false)
        compare(findButton(page, "EMAIL ME A SIGN-IN CODE").enabled, false)
        // Double submit is refused while pending.
        verify(!page.submitLogin())
        Auth.loginCompleted()
        compare(page.pendingAction, "")
        compare(page.controlsLocked, false)

        // An in-flight native restore locks the form as well.
        Auth.restoring = true
        Auth.restoringChanged()
        compare(page.controlsLocked, true)
        verify(!page.submitLogin())
        Auth.restoring = false
        Auth.restoringChanged()
        compare(page.controlsLocked, false)
        page.emailInput.text = "ada@example.com"
        page.passwordInput.text = "password-1"
        verify(page.submitLogin() > 0)
    }

    function test_rate_limited_429_blocks_submit_until_cleared() {
        const page = makePage()
        page.emailInput.text = "ada@example.com"
        page.passwordInput.text = "password-1"
        Auth.errorMessage = "Too many attempts. Wait before trying again."
        Auth.errorCode = "rate_limited"
        Auth.errorChanged()
        compare(page.rateLimited, true)
        verify(!page.submitLogin())
        verify(!page.submitCodeRequest())
        verify(!page.startGoogleSignIn())
        const primary = findButton(page, "SIGN IN")
        verify(primary !== null)
        compare(primary.enabled, false)
        verify(findNamed(page, "Too many attempts. Wait before trying again.") !== null)

        // Editing a field clears the server error, which unblocks submitting.
        page.edited("email")
        compare(page.rateLimited, false)
        verify(page.submitLogin() > 0)
    }

    function test_google_sign_in_gating_and_flow() {
        const page = makePage()
        // Server-gated: no button and no start while unavailable.
        compare(findButton(page, "CONTINUE WITH GOOGLE"), null)
        verify(!page.startGoogleSignIn())

        Auth.googleAuthAvailable = true
        Auth.googleAuthAvailabilityChanged()
        const googleButton = findButton(page, "CONTINUE WITH GOOGLE")
        verify(googleButton !== null)
        compare(googleButton.Accessible.description.length > 0, true)

        // A pending Google poll refuses a second start.
        Auth.googleAuthPending = true
        Auth.googleAuthPendingChanged()
        verify(!page.startGoogleSignIn())
        compare(googleButton.enabled, false)
        Auth.googleAuthPending = false
        Auth.googleAuthPendingChanged()

        const op = page.startGoogleSignIn()
        verify(op > 0)
        compare(page.pendingAction, "google")
        Auth.googleAuthUrlReceived("https://accounts.example.test/oauth")
        compare(page.pendingAction, "")
        compare(Platform.openedUrls.length, 1)
        compare(Platform.openedUrls[0], "https://accounts.example.test/oauth")
        verify(page.noticeMessage.length > 0)
        compare(page.noticeKind, "info")

        // Browser-open failure surfaces an error notice and cancels polling.
        Platform.failNextOpen = true
        verify(page.startGoogleSignIn() > 0)
        Auth.googleAuthPending = true
        Auth.googleAuthUrlReceived("https://accounts.example.test/oauth2")
        compare(page.noticeKind, "error")
        verify(page.noticeMessage.length > 0)
        compare(Auth.googleAuthPending, false)
        Platform.failNextOpen = false

        // Provider failure message is surfaced as an error notice.
        Auth.googleAuthFailed("Google sign-in could not be started.")
        compare(page.noticeKind, "error")
        compare(page.noticeMessage, "Google sign-in could not be started.")

        // Availability dropping mid-flow cancels the pending action.
        verify(page.startGoogleSignIn() > 0)
        compare(page.pendingAction, "google")
        Auth.googleAuthAvailable = false
        Auth.googleAuthAvailabilityChanged()
        compare(page.pendingAction, "")
        compare(findButton(page, "CONTINUE WITH GOOGLE"), null)
    }

    function test_session_expired_and_tenant_mismatch_surfaces() {
        const page = makePage()
        verify(page.setMode("register"))
        Auth.sessionExpired()
        compare(page.mode, "login")
        compare(page.noticeKind, "warning")
        verify(page.noticeMessage.indexOf("SESSION EXPIRED") >= 0)

        Auth.errorMessage = "This session belongs to a different product."
        Auth.errorCode = "tenant_mismatch"
        Auth.errorChanged()
        verify(findNamed(page, "This session belongs to a different product.") !== null)

        // Logout surfaces confirm both this-device and all-device outcomes.
        Auth.authenticated = true
        Auth.signIn({ display_name: "Ada", email: "ada@example.com" })
        page.logout()
        compare(Auth.logoutCalls, 1)
        compare(page.pendingAction, "")
        compare(page.mode, "login")
        verify(page.successMessage.indexOf("SIGNED OUT ON THIS DEVICE") === 0)
        page.logoutAll()
        compare(Auth.logoutAllCalls, 1)
        compare(page.pendingAction, "")
        verify(page.successMessage.indexOf("SIGNED OUT ON ALL DEVICES") === 0)
    }

    function test_focus_order_and_focus_return_per_mode() {
        const page = makePage()
        const emailInput = findNamed(page, "EMAIL ADDRESS")
        page.focusCurrent()
        tryVerify(function() { return emailInput.activeFocus }, 1000)

        verify(page.setMode("register"))
        tryVerify(function() { return findNamed(page, "DISPLAY NAME (OPTIONAL)").activeFocus }, 1000)

        verify(page.setMode("reset"))
        tryVerify(function() { return findNamed(page, "RESET TOKEN").activeFocus }, 1000)

        verify(page.setMode("code"))
        tryVerify(function() { return emailInput.activeFocus }, 1000)

        verify(page.setMode("login"))
        tryVerify(function() { return emailInput.activeFocus }, 1000)

        // fail() returns focus to the offending field.
        page.emailInput.text = "nope"
        page.submitLogin()
        tryVerify(function() { return emailInput.activeFocus }, 1000)
    }

    function test_personal_account_profile_balances_and_actions() {
        Auth.authenticated = true
        Auth.profile = { display_name: "Ada Lovelace", email: "ada@example.com", user_id: "u-1" }
        Auth.displayName = "Ada Lovelace"
        Auth.email = "ada@example.com"
        Auth.userId = "u-1"
        Auth.tier = "pro"
        Auth.plan = "creator"
        Auth.creditBalance = 100
        Auth.bonusBalance = 20
        Auth.totalBalance = 120
        Auth.hasStoredSession = true
        Auth.ready = true

        const account = makeAccount("PersonalAccount")
        compare(account.resolvedName, "Ada Lovelace")
        compare(account.formattedCredits(120), "120")
        verify(account.formattedCredits(1234.5).indexOf("1,234") === 0)

        const details = findAll(account, function(entry) {
            return entry.Accessible !== undefined && entry.Accessible !== null
                && entry.Accessible.name !== undefined && entry.Accessible.name.indexOf("AVAILABLE CREDITS:") === 0
        })
        compare(details.length, 1)
        compare(details[0].Accessible.name, "AVAILABLE CREDITS: 120")
        const tierDetail = findAll(account, function(entry) {
            return entry.Accessible !== undefined && entry.Accessible !== null
                && entry.Accessible.name === "TIER: pro"
        })
        compare(tierDetail.length, 1)

        // Name falls back to the email local part.
        Auth.displayName = ""
        compare(account.resolvedName, "ada")
        Auth.displayName = "Ada Lovelace"

        const refreshSpy = createTemporaryObject(spyComp, root, { target: account, signalName: "refreshRequested" })
        const logoutSpy = createTemporaryObject(spyComp, root, { target: account, signalName: "logoutRequested" })
        const refreshButton = findButton(account, "REFRESH THE NATIVE SESSION")
        const signOutButton = findButton(account, "SIGN OUT ON THIS DEVICE")
        const signOutAllButton = findButton(account, "SIGN OUT ON ALL DEVICES")
        verify(refreshButton !== null && signOutButton !== null && signOutAllButton !== null)
        compare(refreshButton.enabled, true)
        refreshButton.clicked()
        compare(refreshSpy.count, 1)
        signOutButton.clicked()
        compare(logoutSpy.count, 1)
        signOutAllButton.clicked()
        compare(App.activeDialog, "logout-all")
        compare(App.lastDialogData.destructive, true)
        App.activeDialog = ""

        // Busy session disables the manual refresh.
        Auth.busy = true
        compare(refreshButton.enabled, false)
        Auth.busy = false

        // Compact windows collapse the detail grids to one column.
        const grids = findAll(account, function(entry) { return entry instanceof GridLayout })
        verify(grids.length >= 2)
        App.windowWidth = 1280
        compare(grids[0].columns, 2)
        App.windowWidth = 390
        compare(grids[0].columns, 1)
        App.windowWidth = 1280
    }

    function test_account_menu_avatar_tier_credits_and_actions() {
        Auth.tier = "pro"
        Auth.profile = { display_name: "Ada Lovelace", email: "ada@example.com" }
        const menu = createTemporaryObject(accountMenuComp, root, { profile: Auth.profile })
        compare(menu.displayName, "Ada Lovelace")
        compare(menu.tierText, "PRO")
        compare(menu.Accessible.name, "ACCOUNT MENU FOR Ada Lovelace")

        menu.openMenu(false)
        const popup = popupOf(menu)
        verify(popup !== null && popup.opened)
        const items = menuItemsOf(popup)
        const byName = {}
        for (const item of items)
            byName[item.objectName] = item
        for (const expected of ["accountProfile", "accountCredits", "personalAccountMenuItem",
                                "usageMenuItem", "apiKeysMenuItem", "billingMenuItem", "signOutMenuItem"])
            verify(byName[expected] !== undefined, "missing " + expected)

        // Tier pill is announced inside the identity header.
        const tierBadge = findNamed(popup, "PRO")
        verify(tierBadge !== null)

        // The credits card is the reference's clickable balance: it opens top-up.
        const credits = byName["accountCredits"]
        verify(credits.Accessible.name.indexOf("CREDITS BALANCE:") === 0)
        verify(credits.Accessible.description.length > 0)
        credits.triggered()
        compare(App.activeDialog, "add-credits")
        compare(popup.opened, false)
        App.activeDialog = ""

        menu.openMenu(false)
        const items2 = menuItemsOf(popupOf(menu))
        const byName2 = {}
        for (const item of items2)
            byName2[item.objectName] = item
        byName2["signOutMenuItem"].triggered()
        compare(Auth.logoutCalls, 1)
        compare(App.currentRoute, "/")

        // Empty tier falls back to FREE-style label.
        Auth.tier = ""
        compare(menu.tierText, "FREE")
    }

    function test_authfield_contract() {
        const field = makeAccount("AuthField")
        field.label = "Email address"
        field.placeholderText = "you@example.com"
        const input = findNamed(field, "Email address")
        verify(input !== null)
        compare(input.placeholderText, "you@example.com")
        compare(input.Accessible.name, "Email address")
        field.accessibleName = "Account email"
        compare(input.Accessible.name, "Account email")
        field.errorText = "Enter a valid email address."
        compare(input.Accessible.description, "Enter a valid email address.")
        const errorText = findNamed(field, "Enter a valid email address.")
        verify(errorText !== null)
        compare(errorText.Accessible.role, Accessible.AlertMessage)

        field.maximumLength = 5
        compare(input.maximumLength, 5)
        field.maximumLength = 0
        compare(input.maximumLength, -1)

        field.password = true
        const toggle = findNamed(field, "SHOW PASSWORD")
        verify(toggle !== null)
        compare(input.echoMode, TextInput.Password)
        toggle.clicked()
        compare(field.passwordVisible, true)
        compare(input.echoMode, TextInput.Normal)
        compare(findNamed(field, "HIDE PASSWORD") !== null, true)
        toggle.clicked()
        compare(field.passwordVisible, false)

        const editedSpy = createTemporaryObject(spyComp, root, { target: field, signalName: "edited" })
        const acceptedSpy = createTemporaryObject(spyComp, root, { target: field, signalName: "accepted" })
        input.textEdited()
        compare(editedSpy.count, 1)
        input.accepted()
        compare(acceptedSpy.count, 1)

        field.focusInput()
        tryVerify(function() { return input.activeFocus }, 1000)
        field.clear()
        compare(field.text, "")
    }

    function test_authstatus_contract() {
        const status = makeAccount("AuthStatus")
        status.message = "Boom"
        status.kind = "error"
        compare(status.visible, true)
        compare(status.stateColor, Colors.destructive)
        compare(status.stateBackground, Colors.errorMuted)
        compare(status.Accessible.name, "Boom")
        compare(status.Accessible.role, Accessible.StatusBar)
        status.kind = "success"
        compare(status.stateColor, Colors.success)
        status.kind = "warning"
        compare(status.stateColor, Colors.warning)
        status.kind = "info"
        compare(status.stateColor, Colors.info)
        status.message = ""
        compare(status.visible, false)
    }

    function test_accountdetail_contract() {
        const detail = makeAccount("AccountDetail")
        detail.label = "Email address"
        detail.value = "ada@example.com"
        compare(detail.displayValue, "ada@example.com")
        compare(detail.Accessible.name, "Email address: ada@example.com")
        detail.value = "   "
        compare(detail.displayValue, "NOT PROVIDED")
        compare(detail.Accessible.name, "Email address: NOT PROVIDED")
    }
}
