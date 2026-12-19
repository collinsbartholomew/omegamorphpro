import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import "../account"

FocusScope {
    id: root

    property string mode: "login"
    property string pendingAction: ""
    property string errorField: ""
    property string fieldError: ""
    property string successMessage: ""
    property string noticeMessage: ""
    property string noticeKind: "info"
    property alias accountEmail: emailField.text
    property alias resetToken: resetTokenField.text
    property alias emailInput: emailField
    property alias codeInput: codeField
    property alias passwordInput: passwordField
    property alias personalAccount: accountView
    property var platform: Platform
    readonly property bool windowCompact: App.windowWidth < Metrics.mobileBreakpoint
    readonly property int pagePadding: windowCompact ? Metrics.pagePaddingMobile : App.windowWidth >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide : Metrics.pagePadding
    readonly property bool credentialPending: pendingAction === "login" || pendingAction === "register"
            || pendingAction === "reset-request" || pendingAction === "reset-complete"
            || pendingAction === "code-request" || pendingAction === "code-verify"
            || pendingAction === "google"
    readonly property bool actionPending: pendingAction.length > 0
    readonly property bool controlsLocked: actionPending || Auth.restoring
    readonly property bool rateLimited: !Auth.authenticated && Auth.errorCode === "rate_limited" && Auth.errorMessage.length > 0
    readonly property bool submitLocked: controlsLocked || rateLimited
    readonly property bool codeSentForEmail: Auth.otpCodeSent && Auth.pendingOtpEmail === normalizedEmail()
    readonly property string title: mode === "register" ? qsTr("CREATE YOUR ACCOUNT")
            : mode === "reset-request" || mode === "reset" ? qsTr("RESET YOUR PASSWORD")
            : mode === "code" ? qsTr("CHECK YOUR EMAIL") : qsTr("WELCOME BACK")
    readonly property string subtitle: mode === "register" ? qsTr("CREATE A PERSONAL ACCOUNT TO CONTINUE.")
            : mode === "reset-request" ? qsTr("ENTER YOUR ACCOUNT EMAIL TO REQUEST RESET INSTRUCTIONS.")
            : mode === "reset" ? qsTr("ENTER THE TOKEN FROM YOUR RESET EMAIL AND CHOOSE A NEW PASSWORD.")
            : mode === "code" ? qsTr(root.codeSentForEmail
                    ? qsTr("ENTER THE SIGN-IN CODE WE SENT TO %1.").arg(Auth.pendingOtpEmail)
                    : qsTr("WE WILL EMAIL YOU A SIGN-IN CODE FOR A PASSWORD-FREE SIGN-IN."))
            : qsTr("SIGN IN TO CONTINUE TO YOUR PERSONAL WORKSPACE.")

    objectName: "authPage"
    implicitWidth: Metrics.contentWidth
    implicitHeight: Metrics.windowHeight
    Accessible.role: Accessible.Grouping
    Accessible.name: Auth.authenticated ? qsTr("PERSONAL ACCOUNT") : root.title
    Accessible.description: Auth.authenticated
            ? qsTr("REVIEW ACCOUNT DETAILS, BALANCES, AND NATIVE SESSION CONTROLS") : root.subtitle
    Accessible.focusable: Auth.authenticated

    function focusPage() {
        root.focusCurrent()
    }

    function clearFeedback() {
        errorField = ""
        fieldError = ""
        successMessage = ""
        noticeMessage = ""
        if (Auth.errorMessage.length > 0)
            Auth.clearError()
    }

    function clearSecrets() {
        displayNameField.clear()
        referralField.clear()
        passwordField.clear()
        confirmPasswordField.clear()
        newPasswordField.clear()
        confirmNewPasswordField.clear()
        resetTokenField.clear()
        codeField.clear()
        passwordField.passwordVisible = false
        newPasswordField.passwordVisible = false
    }

    function setMode(next) {
        if (credentialPending || next === mode
                || (next !== "login" && next !== "register" && next !== "reset-request" && next !== "reset" && next !== "code"))
            return false
        const resetSuccess = mode === "reset-request" && next === "reset" ? successMessage : ""
        clearFeedback()
        clearSecrets()
        mode = next
        termsCheck.checked = false
        successMessage = resetSuccess
        Qt.callLater(focusCurrent)
        return true
    }

    function focusCurrent() {
        if (Auth.authenticated) {
            root.forceActiveFocus(Qt.OtherFocusReason)
            return
        }
        if (mode === "register")
            displayNameField.focusInput()
        else if (mode === "reset")
            resetTokenField.focusInput()
        else
            emailField.focusInput()
    }

    function edited(field) {
        if (errorField === field) {
            errorField = ""
            fieldError = ""
        }
        successMessage = ""
        noticeMessage = ""
        if (Auth.errorMessage.length > 0)
            Auth.clearError()
    }

    function fail(field, message) {
        errorField = field
        fieldError = message
        successMessage = ""
        if (field === "email")
            emailField.focusInput()
        else if (field === "displayName")
            displayNameField.focusInput()
        else if (field === "password")
            passwordField.focusInput()
        else if (field === "confirmPassword")
            confirmPasswordField.focusInput()
        else if (field === "referral")
            referralField.focusInput()
        else if (field === "resetToken")
            resetTokenField.focusInput()
        else if (field === "newPassword")
            newPasswordField.focusInput()
        else if (field === "confirmNewPassword")
            confirmNewPasswordField.focusInput()
        else if (field === "code")
            codeField.focusInput()
        else if (field === "terms")
            termsCheck.forceActiveFocus()
        return false
    }

    function normalizedEmail() {
        return accountEmail.trim().toLowerCase()
    }

    function validEmail(value) {
        return value.length <= 320 && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(value)
    }

    function byteLength(value) {
        let bytes = 0
        for (let index = 0; index < value.length; ++index) {
            const code = value.charCodeAt(index)
            if (code < 0x80)
                bytes += 1
            else if (code < 0x800)
                bytes += 2
            else if (code >= 0xd800 && code <= 0xdbff && index + 1 < value.length
                     && value.charCodeAt(index + 1) >= 0xdc00 && value.charCodeAt(index + 1) <= 0xdfff) {
                bytes += 4
                ++index
            } else
                bytes += 3
        }
        return bytes
    }

    function checkEmail(optional) {
        const email = normalizedEmail()
        if (optional && email.length === 0)
            return true
        return validEmail(email) || fail("email", qsTr("ENTER A VALID EMAIL ADDRESS."))
    }

    function checkPassword(value, field, label) {
        const bytes = byteLength(value)
        return (bytes >= 8 && bytes <= 72) || fail(field, qsTr("%1 MUST BE 8 TO 72 UTF-8 BYTES.").arg(label))
    }

    function validResetSecret(value) {
        if (value.length < 16 || value.length > 65536 || value !== value.trim())
            return false
        for (let index = 0; index < value.length; ++index) {
            const code = value.charCodeAt(index)
            if (code < 33 || code === 127)
                return false
        }
        return true
    }

    function start(action, operation) {
        if (operation === 0 && pendingAction === action)
            pendingAction = ""
        return operation
    }

    function submitLogin() {
        if (submitLocked)
            return 0
        clearFeedback()
        if (!checkEmail(false) || !checkPassword(passwordField.text, "password", qsTr("PASSWORD")))
            return 0
        pendingAction = "login"
        return start("login", Auth.login(normalizedEmail(), passwordField.text))
    }

    function submitRegistration() {
        if (submitLocked)
            return 0
        clearFeedback()
        if (displayNameField.text.trim().length > 160)
            return fail("displayName", qsTr("DISPLAY NAME MUST BE 160 CHARACTERS OR FEWER.")) && 0
        if (!checkEmail(false) || !checkPassword(passwordField.text, "password", qsTr("PASSWORD")))
            return 0
        if (confirmPasswordField.text !== passwordField.text)
            return fail("confirmPassword", qsTr("PASSWORDS DO NOT MATCH.")) && 0
        if (referralField.text.trim().length > 128)
            return fail("referral", qsTr("REFERRAL CODE MUST BE 128 CHARACTERS OR FEWER.")) && 0
        if (!termsCheck.checked)
            return fail("terms", qsTr("ACCEPT THE TERMS AND CONDITIONS TO CONTINUE.")) && 0
        pendingAction = "register"
        return start("register", Auth.registerAccount(normalizedEmail(), passwordField.text,
                displayNameField.text.trim(), true, referralField.text.trim()))
    }

    function submitResetRequest() {
        if (submitLocked)
            return 0
        clearFeedback()
        if (!checkEmail(false))
            return 0
        pendingAction = "reset-request"
        return start("reset-request", Auth.requestPasswordReset(normalizedEmail()))
    }

    function submitPasswordReset() {
        if (submitLocked)
            return 0
        clearFeedback()
        if (!validResetSecret(resetTokenField.text))
            return fail("resetToken", qsTr("ENTER THE COMPLETE PASSWORD RESET TOKEN.")) && 0
        if (!checkEmail(true) || !checkPassword(newPasswordField.text, "newPassword", qsTr("NEW PASSWORD")))
            return 0
        if (confirmNewPasswordField.text !== newPasswordField.text)
            return fail("confirmNewPassword", qsTr("PASSWORDS DO NOT MATCH.")) && 0
        pendingAction = "reset-complete"
        return start("reset-complete", Auth.resetPassword(resetTokenField.text.trim(), newPasswordField.text, normalizedEmail()))
    }

    function submitCurrent() {
        if (mode === "register")
            return submitRegistration()
        if (mode === "reset-request")
            return submitResetRequest()
        if (mode === "reset")
            return submitPasswordReset()
        if (mode === "code")
            return root.codeSentForEmail ? submitCodeVerify() : submitCodeRequest()
        return submitLogin()
    }

    function submitCodeRequest() {
        if (submitLocked)
            return 0
        clearFeedback()
        if (!checkEmail(false))
            return 0
        pendingAction = "code-request"
        return start("code-request", Auth.requestOtpCode(normalizedEmail()))
    }

    function submitCodeVerify() {
        if (submitLocked)
            return 0
        clearFeedback()
        if (!checkEmail(false))
            return 0
        if (codeField.text.trim().length < 4)
            return fail("code", qsTr("ENTER THE SIGN-IN CODE FROM YOUR EMAIL.")) && 0
        pendingAction = "code-verify"
        return start("code-verify", Auth.verifyOtpCode(normalizedEmail(), codeField.text))
    }

    function startGoogleSignIn() {
        if (submitLocked || !Auth.googleAuthAvailable || Auth.googleAuthPending)
            return 0
        clearFeedback()
        pendingAction = "google"
        return start("google", Auth.startGoogleAuth())
    }

    function restoreSavedSession() {
        if (actionPending || Auth.restoring)
            return 0
        clearFeedback()
        pendingAction = "restore"
        return start("restore", Auth.restoreSession())
    }

    function refreshSession() {
        if (pendingAction.length > 0 || !Auth.authenticated)
            return 0
        clearFeedback()
        pendingAction = "refresh"
        return start("refresh", Auth.refreshSession())
    }

    function logout() {
        if (pendingAction.length > 0)
            return 0
        clearFeedback()
        pendingAction = "logout"
        return start("logout", Auth.logout())
    }

    function logoutAll() {
        if (pendingAction.length > 0)
            return 0
        clearFeedback()
        pendingAction = "logout-all"
        return start("logout-all", Auth.logoutAll())
    }

    function readyToSubmit() {
        if (controlsLocked)
            return false
        if (mode === "register")
            return accountEmail.trim().length > 0 && passwordField.text.length > 0 && confirmPasswordField.text.length > 0
        if (mode === "reset-request")
            return accountEmail.trim().length > 0
        if (mode === "reset")
            return resetTokenField.text.length > 0 && newPasswordField.text.length > 0 && confirmNewPasswordField.text.length > 0
        if (mode === "code")
            return accountEmail.trim().length > 0 && (!root.codeSentForEmail || codeField.text.trim().length > 0)
        return accountEmail.trim().length > 0 && passwordField.text.length > 0
    }

    function primaryText() {
        if (pendingAction === "login")
            return qsTr("SIGNING IN")
        if (pendingAction === "register")
            return qsTr("CREATING ACCOUNT")
        if (pendingAction === "reset-request")
            return qsTr("REQUESTING RESET")
        if (pendingAction === "reset-complete")
            return qsTr("UPDATING PASSWORD")
        if (pendingAction === "code-request")
            return qsTr("SENDING CODE")
        if (pendingAction === "code-verify")
            return qsTr("VERIFYING CODE")
        if (pendingAction === "google")
            return qsTr("WAITING FOR GOOGLE")
        if (mode === "register")
            return qsTr("CREATE ACCOUNT")
        if (mode === "reset-request")
            return qsTr("SEND RESET INSTRUCTIONS")
        if (mode === "reset")
            return qsTr("UPDATE PASSWORD")
        if (mode === "code")
            return root.codeSentForEmail ? qsTr("VERIFY CODE") : qsTr("EMAIL ME A CODE")
        return qsTr("SIGN IN")
    }

    function continuationName() {
        switch (App.pendingRoute) {
        case "/studio": return qsTr("PRESET STUDIO")
        case "/api-keys": return qsTr("ACCESS KEYS")
        case "/usage": return qsTr("USAGE")
        case "/billing": return qsTr("BILLING")
        default: return qsTr("YOUR WORKSPACE")
        }
    }

    Component.onCompleted: {
        if (!Auth.ready && !Auth.restoring)
            restoreSavedSession()
        else
            focusCurrent()
        Auth.refreshGoogleAuthAvailability()
    }

    Connections {
        target: Auth

        function onErrorChanged() {
            if (Auth.errorMessage.length > 0 && root.actionPending) {
                root.pendingAction = ""
                root.successMessage = ""
            }
        }
        function onGoogleAuthAvailabilityChanged() {
            if (!Auth.googleAuthAvailable && root.pendingAction === "google") {
                root.pendingAction = ""
                Auth.cancelGoogleAuth()
            }
        }
        function onLoginCompleted() {
            root.pendingAction = ""
            root.clearSecrets()
            root.successMessage = qsTr("SIGNED IN. CONTINUING TO %1.").arg(root.continuationName())
        }
        function onOtpCodeRequested(email) {
            root.pendingAction = ""
            root.successMessage = qsTr("WE SENT A SIGN-IN CODE TO %1. ENTER IT BELOW TO CONTINUE.").arg(email)
            if (root.mode === "code")
                Qt.callLater(function() { codeField.focusInput() })
        }
        function onOtpCodeVerified() {
            root.pendingAction = ""
            root.clearSecrets()
            root.successMessage = qsTr("CODE VERIFIED. CONTINUING TO %1.").arg(root.continuationName())
        }
        function onGoogleAuthUrlReceived(url) {
            root.pendingAction = ""
            if (url.toString().length === 0)
                return
            if (!root.platform.openExternal(url.toString())) {
                root.noticeMessage = root.platform.lastError.length > 0
                        ? root.platform.lastError
                        : qsTr("THE SYSTEM BROWSER COULD NOT OPEN THE GOOGLE SIGN-IN PAGE.")
                root.noticeKind = "error"
                Auth.cancelGoogleAuth()
                return
            }
            root.noticeMessage = qsTr("COMPLETE THE GOOGLE SIGN-IN IN YOUR BROWSER. THIS WINDOW UPDATES AUTOMATICALLY.")
            root.noticeKind = "info"
        }
        function onGoogleAuthFailed(message) {
            root.pendingAction = ""
            if (message.length > 0) {
                root.noticeMessage = message
                root.noticeKind = "error"
            }
        }
        function onRegistrationCompleted() {
            root.pendingAction = ""
            root.clearSecrets()
            root.successMessage = qsTr("ACCOUNT CREATED. CONTINUING TO %1.").arg(root.continuationName())
        }
        function onSignedIn() {
            root.pendingAction = ""
            root.clearSecrets()
        }
        function onRefreshCompleted(success) {
            if (root.pendingAction === "restore") {
                if (success)
                    root.successMessage = qsTr("SESSION RESTORED.")
                root.pendingAction = ""
            } else if (root.pendingAction === "refresh") {
                if (success)
                    root.successMessage = qsTr("SESSION REFRESHED.")
                root.pendingAction = ""
            }
        }
        function onPasswordResetRequested() {
            root.pendingAction = ""
            root.successMessage = qsTr("RESET INSTRUCTIONS WERE REQUESTED. CHECK YOUR INBOX FOR A RESET TOKEN.")
        }
        function onPasswordResetCompleted() {
            root.pendingAction = ""
            root.mode = "login"
            root.clearSecrets()
            root.successMessage = qsTr("PASSWORD UPDATED. SIGN IN WITH YOUR NEW PASSWORD.")
            Qt.callLater(root.focusCurrent)
        }
        function onSignedOut() {
            const action = root.pendingAction
            root.pendingAction = ""
            root.clearSecrets()
            if (action === "logout") {
                root.mode = "login"
                root.successMessage = qsTr("SIGNED OUT ON THIS DEVICE.")
            } else if (action === "logout-all") {
                root.mode = "login"
                root.successMessage = qsTr("SIGNED OUT ON ALL DEVICES.")
            }
            Qt.callLater(root.focusCurrent)
        }
        function onSessionExpired() {
            root.pendingAction = ""
            root.mode = "login"
            root.clearSecrets()
            root.noticeKind = "warning"
            root.noticeMessage = qsTr("YOUR SESSION EXPIRED. SIGN IN AGAIN.")
            Qt.callLater(root.focusCurrent)
        }
        function onLogoutCompleted(serverConfirmed) {
            root.pendingAction = ""
            if (!serverConfirmed) {
                root.successMessage = ""
                root.noticeKind = "warning"
                root.noticeMessage = qsTr("SIGNED OUT ON THIS DEVICE, BUT SERVER LOGOUT COULD NOT BE CONFIRMED.")
            }
        }
        function onLogoutAllCompleted(success) {
            root.pendingAction = ""
            if (success)
                root.successMessage = qsTr("SIGNED OUT ON ALL DEVICES.")
            else if (!Auth.authenticated) {
                root.successMessage = ""
                root.noticeKind = "warning"
                root.noticeMessage = qsTr("THIS SESSION ENDED, BUT ALL-DEVICE SIGN-OUT COULD NOT BE CONFIRMED.")
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Colors.background
    }

    Flickable {
        id: scroller

        anchors.fill: parent
        clip: true
        contentWidth: width
        contentHeight: Math.max(height, contentColumn.implicitHeight + contentColumn.y + root.pagePadding)
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        Controls.ScrollBar.vertical: StyledScrollBar {
            thin: true
            accessibleName: qsTr("AUTHENTICATION VERTICAL SCROLL BAR")
        }

        ColumnLayout {
            id: contentColumn

            x: Math.max(root.pagePadding, (scroller.width - width) / 2)
            y: Math.max(root.pagePadding, (scroller.height - implicitHeight) / 2)
            width: Math.max(0, Math.min(scroller.width - root.pagePadding * 2,
                    Auth.authenticated ? Metrics.contentWidth : Metrics.contentWidthNarrow))
            spacing: Metrics.spacingXl

            ColumnLayout {
                visible: !Auth.authenticated
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Row {
                    spacing: Metrics.spacingMd
                    BrandMark { size: Metrics.iconXl }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: qsTr("OMEGAMORPH")
                        color: Colors.foreground
                        font: Theme.fontHeading
                        textFormat: Text.PlainText
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: root.title
                    color: Colors.foreground
                    font: root.windowCompact ? Theme.fontHeadline : Theme.fontDisplay
                    wrapMode: Text.WordWrap
                    Accessible.role: Accessible.Heading
                    Accessible.name: root.title
                    textFormat: Text.PlainText
                }

                Text {
                    Layout.fillWidth: true
                    text: root.subtitle
                    color: Colors.mutedForeground
                    font: Theme.fontBody
                    wrapMode: Text.WordWrap
                    Accessible.ignored: true
                    textFormat: Text.PlainText
                }
            }

            AuthStatus {
                Layout.fillWidth: true
                visible: !Auth.authenticated && App.pendingRoute.length > 0
                message: visible ? qsTr("SIGN IN TO CONTINUE TO %1.").arg(root.continuationName()) : ""
                kind: "info"
            }

            AuthStatus {
                Layout.fillWidth: true
                message: Auth.authenticated ? "" : Auth.errorMessage
                kind: "error"
            }

            AuthStatus {
                Layout.fillWidth: true
                message: Auth.authenticated ? "" : root.successMessage
                kind: "success"
            }

            AuthStatus {
                Layout.fillWidth: true
                message: Auth.authenticated ? "" : root.noticeMessage
                kind: root.noticeKind
            }

            Card {
                visible: !Auth.authenticated && (Auth.restoring || Auth.hasStoredSession)
                Layout.fillWidth: true
                contentPadding: Metrics.cardPaddingCompact
                implicitHeight: restoreLayout.implicitHeight + contentPadding * 2

                ColumnLayout {
                    id: restoreLayout
                    anchors.left: parent.left
                    anchors.right: parent.right
                    spacing: Metrics.spacingMd

                    BusyIndicator {
                        Layout.fillWidth: true
                        visible: Auth.restoring
                        running: visible
                        size: Metrics.iconMd
                        text: qsTr("RESTORING YOUR SAVED SESSION SECURELY")
                    }

                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: Auth.hasStoredSession && !Auth.restoring
                        text: root.pendingAction === "restore" ? qsTr("RESTORING SESSION") : qsTr("RETRY SAVED SESSION")
                        busy: root.pendingAction === "restore"
                        enabled: !root.controlsLocked
                        onClicked: root.restoreSavedSession()
                    }
                }
            }

            Card {
                visible: !Auth.authenticated
                Layout.fillWidth: true
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                implicitHeight: formLayout.implicitHeight + contentPadding * 2

                ColumnLayout {
                    id: formLayout
                    anchors.left: parent.left
                    anchors.right: parent.right
                    spacing: Metrics.spacingLg

                    SegmentedControl {
                        Layout.fillWidth: true
                        visible: root.mode === "login" || root.mode === "register"
                        enabled: !root.controlsLocked
                        equalWidths: true
                        variant: "toggle"
                        accessibleName: qsTr("AUTHENTICATION ACTION")
                        model: [{ label: qsTr("SIGN IN"), value: "login" }, { label: qsTr("CREATE ACCOUNT"), value: "register" }]
                        currentValue: root.mode
                        onActivated: function(value) { root.setMode(value) }
                    }

                    AuthField {
                        id: displayNameField
                        Layout.fillWidth: true
                        visible: root.mode === "register"
                        enabled: !root.controlsLocked
                        label: qsTr("DISPLAY NAME (OPTIONAL)")
                        placeholderText: qsTr("YOUR NAME")
                        maximumLength: 161
                        errorText: root.errorField === "displayName" ? root.fieldError : ""
                        onEdited: root.edited("displayName")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: emailField
                        Layout.fillWidth: true
                        enabled: !root.controlsLocked
                        label: root.mode === "reset" ? qsTr("ACCOUNT EMAIL (OPTIONAL)") : qsTr("EMAIL ADDRESS")
                        placeholderText: qsTr("YOU@EXAMPLE.COM")
                        inputMethodHints: Qt.ImhEmailCharactersOnly | Qt.ImhNoPredictiveText
                        maximumLength: 321
                        errorText: root.errorField === "email" ? root.fieldError : ""
                        onEdited: root.edited("email")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: passwordField
                        Layout.fillWidth: true
                        visible: root.mode === "login" || root.mode === "register"
                        enabled: !root.controlsLocked
                        password: true
                        label: qsTr("PASSWORD")
                        placeholderText: qsTr("8 TO 72 UTF-8 BYTES")
                        errorText: root.errorField === "password" ? root.fieldError : ""
                        onEdited: root.edited("password")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: confirmPasswordField
                        Layout.fillWidth: true
                        visible: root.mode === "register"
                        enabled: !root.controlsLocked
                        password: true
                        label: qsTr("CONFIRM PASSWORD")
                        placeholderText: qsTr("REPEAT YOUR PASSWORD")
                        errorText: root.errorField === "confirmPassword" ? root.fieldError : ""
                        onEdited: root.edited("confirmPassword")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: referralField
                        Layout.fillWidth: true
                        visible: root.mode === "register"
                        enabled: !root.controlsLocked
                        label: qsTr("REFERRAL CODE (OPTIONAL)")
                        placeholderText: qsTr("REFERRAL CODE")
                        maximumLength: 129
                        errorText: root.errorField === "referral" ? root.fieldError : ""
                        onEdited: root.edited("referral")
                        onAccepted: root.submitCurrent()
                    }

                    ColumnLayout {
                        visible: root.mode === "register"
                        Layout.fillWidth: true
                        spacing: Metrics.spacing2xs

                        Controls.CheckBox {
                            id: termsCheck
                            Layout.fillWidth: true
                            enabled: !root.controlsLocked
                            text: qsTr("I ACCEPT THE TERMS AND CONDITIONS")
                            font: Theme.fontBody
                            padding: 0
                            spacing: Metrics.spacingMd
                            implicitHeight: Math.max(Metrics.minimumTouchTarget, termsText.implicitHeight)
                            Accessible.role: Accessible.CheckBox
                            Accessible.name: text
                            Accessible.description: root.errorField === "terms" ? root.fieldError
                                    : qsTr("REQUIRED TO CREATE A PERSONAL ACCOUNT")
                            onClicked: root.edited("terms")

                            indicator: Rectangle {
                                width: Metrics.checkBoxSize
                                height: Metrics.checkBoxSize
                                y: Math.max(0, (Metrics.minimumTouchTarget - height) / 2)
                                color: termsCheck.checked ? Colors.primary : Colors.card
                                border.color: root.errorField === "terms" ? Colors.destructive
                                        : termsCheck.activeFocus ? Colors.accent : Colors.inputBorder
                                border.width: termsCheck.activeFocus ? Metrics.borderWidthStrong : Metrics.borderWidth
                                radius: Metrics.radiusSm
                                Icon {
                                    anchors.centerIn: parent
                                    visible: termsCheck.checked
                                    name: "check"
                                    size: Metrics.iconSm
                                    color: Colors.primaryForeground
                                }
                            }

                            contentItem: Text {
                                id: termsText
                                width: Math.max(0, termsCheck.availableWidth)
                                text: termsCheck.text
                                color: Colors.foreground
                                font: termsCheck.font
                                wrapMode: Text.WordWrap
                                verticalAlignment: Text.AlignVCenter
                                textFormat: Text.PlainText
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: root.errorField === "terms"
                            text: visible ? root.fieldError : ""
                            color: Colors.destructive
                            font: Theme.fontSmall
                            wrapMode: Text.WordWrap
                            Accessible.role: Accessible.AlertMessage
                            Accessible.name: text
                            textFormat: Text.PlainText
                        }
                    }

                    AuthField {
                        id: resetTokenField
                        Layout.fillWidth: true
                        visible: root.mode === "reset"
                        enabled: !root.controlsLocked
                        label: qsTr("RESET TOKEN")
                        placeholderText: qsTr("TOKEN FROM YOUR RESET EMAIL")
                        errorText: root.errorField === "resetToken" ? root.fieldError : ""
                        onEdited: root.edited("resetToken")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: newPasswordField
                        Layout.fillWidth: true
                        visible: root.mode === "reset"
                        enabled: !root.controlsLocked
                        password: true
                        label: qsTr("NEW PASSWORD")
                        placeholderText: qsTr("8 TO 72 UTF-8 BYTES")
                        errorText: root.errorField === "newPassword" ? root.fieldError : ""
                        onEdited: root.edited("newPassword")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: confirmNewPasswordField
                        Layout.fillWidth: true
                        visible: root.mode === "reset"
                        enabled: !root.controlsLocked
                        password: true
                        label: qsTr("CONFIRM NEW PASSWORD")
                        placeholderText: qsTr("REPEAT YOUR NEW PASSWORD")
                        errorText: root.errorField === "confirmNewPassword" ? root.fieldError : ""
                        onEdited: root.edited("confirmNewPassword")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: codeField
                        Layout.fillWidth: true
                        visible: root.mode === "code"
                        enabled: !root.controlsLocked
                        label: qsTr("SIGN-IN CODE")
                        placeholderText: qsTr("CODE FROM YOUR EMAIL")
                        inputMethodHints: Qt.ImhDigitsOnly | Qt.ImhNoPredictiveText
                        maximumLength: 12
                        errorText: root.errorField === "code" ? root.fieldError : ""
                        onEdited: root.edited("code")
                        onAccepted: root.submitCurrent()
                    }

                    PrimaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Metrics.minimumTouchTarget
                        text: root.primaryText()
                        busy: root.credentialPending
                        enabled: root.readyToSubmit() && !root.rateLimited
                        onClicked: root.submitCurrent()
                    }

                    GhostButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: root.mode === "code" && root.codeSentForEmail
                        enabled: !root.controlsLocked && !root.rateLimited
                        text: qsTr("RESEND CODE")
                        onClicked: root.submitCodeRequest()
                    }

                    GhostButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: root.mode === "login" || root.mode === "code"
                        enabled: !root.controlsLocked
                        text: qsTr("FORGOT PASSWORD?")
                        onClicked: root.setMode("reset-request")
                    }

                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: root.mode === "login" || root.mode === "register"
                        enabled: !root.controlsLocked
                        text: qsTr("EMAIL ME A SIGN-IN CODE")
                        accessibleDescription: qsTr("SIGN IN WITH A ONE-TIME CODE EMAILED TO YOU INSTEAD OF A PASSWORD")
                        onClicked: {
                            root.clearFeedback()
                            root.clearSecrets()
                            root.mode = "code"
                            Qt.callLater(root.focusCurrent)
                        }
                    }

                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: (root.mode === "login" || root.mode === "register") && Auth.googleAuthAvailable
                        enabled: !root.controlsLocked && !Auth.googleAuthPending
                        text: qsTr("CONTINUE WITH GOOGLE")
                        accessibleDescription: qsTr("SIGN IN WITH YOUR GOOGLE ACCOUNT IN THE SYSTEM BROWSER")
                        onClicked: root.startGoogleSignIn()
                    }

                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: root.mode === "reset-request" && root.successMessage.length > 0
                        enabled: !root.controlsLocked
                        text: qsTr("I HAVE A RESET TOKEN")
                        onClicked: root.setMode("reset")
                    }

                    GhostButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: root.mode === "reset-request" || root.mode === "reset" || root.mode === "code"
                        enabled: !root.controlsLocked
                        text: qsTr("BACK TO SIGN IN")
                        onClicked: root.setMode("login")
                    }
                }
            }

            PersonalAccount {
                id: accountView
                Layout.fillWidth: true
                visible: Auth.authenticated
                pendingAction: root.pendingAction
                errorMessage: Auth.errorMessage
                successMessage: root.successMessage
                noticeMessage: root.noticeMessage
                noticeKind: root.noticeKind
                onRefreshRequested: root.refreshSession()
                onLogoutRequested: root.logout()
            }

            Text {
                visible: !Auth.authenticated
                Layout.fillWidth: true
                text: qsTr("SAVED SESSION CREDENTIALS ARE MANAGED BY NATIVE SECURE STORAGE AND ARE NEVER SHOWN HERE.")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }
        }
    }
}
