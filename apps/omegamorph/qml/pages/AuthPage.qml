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
    property alias passwordInput: passwordField
    property alias personalAccount: accountView
    readonly property bool compact: width < Metrics.mobileBreakpoint
    readonly property int pagePadding: compact ? Metrics.pagePaddingMobile : width >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide : Metrics.pagePadding
    readonly property bool credentialPending: pendingAction === "login" || pendingAction === "register"
            || pendingAction === "reset-request" || pendingAction === "reset-complete"
    readonly property string title: mode === "register" ? qsTr("Create your account")
            : mode === "reset-request" || mode === "reset" ? qsTr("Reset your password") : qsTr("Welcome back")
    readonly property string subtitle: mode === "register" ? qsTr("Create a personal account to continue.")
            : mode === "reset-request" ? qsTr("Enter your account email to request reset instructions.")
            : mode === "reset" ? qsTr("Enter the token from your reset email and choose a new password.")
            : qsTr("Sign in to continue to your personal workspace.")

    objectName: "authPage"
    implicitWidth: Metrics.contentWidth
    implicitHeight: Metrics.windowHeight
    Accessible.role: Accessible.Grouping
    Accessible.name: Auth.authenticated ? qsTr("Personal account") : root.title
    Accessible.description: Auth.authenticated
            ? qsTr("Review account details, balances, and native session controls") : root.subtitle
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
        passwordField.clear()
        confirmPasswordField.clear()
        newPasswordField.clear()
        confirmNewPasswordField.clear()
        resetTokenField.clear()
        passwordField.passwordVisible = false
        newPasswordField.passwordVisible = false
    }

    function setMode(next) {
        if (credentialPending || next === mode
                || (next !== "login" && next !== "register" && next !== "reset-request" && next !== "reset"))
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
        return validEmail(email) || fail("email", qsTr("Enter a valid email address."))
    }

    function checkPassword(value, field, label) {
        const bytes = byteLength(value)
        return (bytes >= 8 && bytes <= 72) || fail(field, qsTr("%1 must be 8 to 72 UTF-8 bytes.").arg(label))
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
        if (credentialPending)
            return 0
        clearFeedback()
        if (!checkEmail(false) || !checkPassword(passwordField.text, "password", qsTr("Password")))
            return 0
        pendingAction = "login"
        return start("login", Auth.login(normalizedEmail(), passwordField.text))
    }

    function submitRegistration() {
        if (credentialPending)
            return 0
        clearFeedback()
        if (displayNameField.text.trim().length > 160)
            return fail("displayName", qsTr("Display name must be 160 characters or fewer.")) && 0
        if (!checkEmail(false) || !checkPassword(passwordField.text, "password", qsTr("Password")))
            return 0
        if (confirmPasswordField.text !== passwordField.text)
            return fail("confirmPassword", qsTr("Passwords do not match.")) && 0
        if (referralField.text.trim().length > 128)
            return fail("referral", qsTr("Referral code must be 128 characters or fewer.")) && 0
        if (!termsCheck.checked)
            return fail("terms", qsTr("Accept the Terms and Conditions to continue.")) && 0
        pendingAction = "register"
        return start("register", Auth.registerAccount(normalizedEmail(), passwordField.text,
                displayNameField.text.trim(), true, referralField.text.trim()))
    }

    function submitResetRequest() {
        if (credentialPending)
            return 0
        clearFeedback()
        if (!checkEmail(false))
            return 0
        pendingAction = "reset-request"
        return start("reset-request", Auth.requestPasswordReset(normalizedEmail()))
    }

    function submitPasswordReset() {
        if (credentialPending)
            return 0
        clearFeedback()
        if (!validResetSecret(resetTokenField.text))
            return fail("resetToken", qsTr("Enter the complete password reset token.")) && 0
        if (!checkEmail(true) || !checkPassword(newPasswordField.text, "newPassword", qsTr("New password")))
            return 0
        if (confirmNewPasswordField.text !== newPasswordField.text)
            return fail("confirmNewPassword", qsTr("Passwords do not match.")) && 0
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
        return submitLogin()
    }

    function restoreSavedSession() {
        if (credentialPending)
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
        if (credentialPending)
            return false
        if (mode === "register")
            return accountEmail.trim().length > 0 && passwordField.text.length > 0 && confirmPasswordField.text.length > 0
        if (mode === "reset-request")
            return accountEmail.trim().length > 0
        if (mode === "reset")
            return resetTokenField.text.length > 0 && newPasswordField.text.length > 0 && confirmNewPasswordField.text.length > 0
        return accountEmail.trim().length > 0 && passwordField.text.length > 0
    }

    function primaryText() {
        if (pendingAction === "login")
            return qsTr("Signing in")
        if (pendingAction === "register")
            return qsTr("Creating account")
        if (pendingAction === "reset-request")
            return qsTr("Requesting reset")
        if (pendingAction === "reset-complete")
            return qsTr("Updating password")
        if (mode === "register")
            return qsTr("Create account")
        if (mode === "reset-request")
            return qsTr("Send reset instructions")
        if (mode === "reset")
            return qsTr("Update password")
        return qsTr("Sign in")
    }

    function continuationName() {
        switch (App.pendingRoute) {
        case "/studio": return qsTr("Preset Studio")
        case "/api-keys": return qsTr("Access Keys")
        case "/usage": return qsTr("Usage")
        case "/billing": return qsTr("Billing")
        default: return qsTr("your workspace")
        }
    }

    Component.onCompleted: {
        if (!Auth.ready && !Auth.restoring)
            restoreSavedSession()
        else
            focusCurrent()
    }

    Connections {
        target: Auth

        function onErrorChanged() {
            if (Auth.errorMessage.length > 0 && root.credentialPending) {
                root.pendingAction = ""
                root.successMessage = ""
            }
        }
        function onLoginCompleted() {
            root.pendingAction = ""
            root.clearSecrets()
            root.successMessage = qsTr("Signed in. Continuing to %1.").arg(root.continuationName())
        }
        function onRegistrationCompleted() {
            root.pendingAction = ""
            root.clearSecrets()
            root.successMessage = qsTr("Account created. Continuing to %1.").arg(root.continuationName())
        }
        function onSignedIn() {
            root.pendingAction = ""
            root.clearSecrets()
        }
        function onRefreshCompleted(success) {
            if (root.pendingAction === "restore") {
                if (success)
                    root.successMessage = qsTr("Session restored.")
                root.pendingAction = ""
            } else if (root.pendingAction === "refresh") {
                if (success)
                    root.successMessage = qsTr("Session refreshed.")
                root.pendingAction = ""
            }
        }
        function onPasswordResetRequested() {
            root.pendingAction = ""
            root.successMessage = qsTr("Reset instructions were requested. Check your inbox for a reset token.")
        }
        function onPasswordResetCompleted() {
            root.pendingAction = ""
            root.mode = "login"
            root.clearSecrets()
            root.successMessage = qsTr("Password updated. Sign in with your new password.")
            Qt.callLater(root.focusCurrent)
        }
        function onSignedOut() {
            const action = root.pendingAction
            root.pendingAction = ""
            root.clearSecrets()
            if (action === "logout") {
                root.mode = "login"
                root.successMessage = qsTr("Signed out on this device.")
            } else if (action === "logout-all") {
                root.mode = "login"
                root.successMessage = qsTr("Signed out on all devices.")
            }
            Qt.callLater(root.focusCurrent)
        }
        function onSessionExpired() {
            root.pendingAction = ""
            root.mode = "login"
            root.clearSecrets()
            root.noticeKind = "warning"
            root.noticeMessage = qsTr("Your session expired. Sign in again.")
            Qt.callLater(root.focusCurrent)
        }
        function onLogoutCompleted(serverConfirmed) {
            root.pendingAction = ""
            if (!serverConfirmed) {
                root.successMessage = ""
                root.noticeKind = "warning"
                root.noticeMessage = qsTr("Signed out on this device, but server logout could not be confirmed.")
            }
        }
        function onLogoutAllCompleted(success) {
            root.pendingAction = ""
            if (success)
                root.successMessage = qsTr("Signed out on all devices.")
            else if (!Auth.authenticated) {
                root.successMessage = ""
                root.noticeKind = "warning"
                root.noticeMessage = qsTr("This session ended, but all-device sign-out could not be confirmed.")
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
            accessibleName: qsTr("Authentication vertical scroll bar")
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
                        text: qsTr("OmegaMorph")
                        color: Colors.foreground
                        font: Theme.fontHeading
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: root.title
                    color: Colors.foreground
                    font: root.compact ? Theme.fontHeadline : Theme.fontDisplay
                    wrapMode: Text.WordWrap
                    Accessible.role: Accessible.Heading
                    Accessible.name: root.title
                }

                Text {
                    Layout.fillWidth: true
                    text: root.subtitle
                    color: Colors.mutedForeground
                    font: Theme.fontBody
                    wrapMode: Text.WordWrap
                    Accessible.ignored: true
                }
            }

            AuthStatus {
                Layout.fillWidth: true
                visible: !Auth.authenticated && App.pendingRoute.length > 0
                message: visible ? qsTr("Sign in to continue to %1.").arg(root.continuationName()) : ""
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
                        text: qsTr("Restoring your saved session securely")
                    }

                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: Auth.hasStoredSession && !Auth.restoring
                        text: root.pendingAction === "restore" ? qsTr("Restoring session") : qsTr("Retry saved session")
                        busy: root.pendingAction === "restore"
                        enabled: !root.credentialPending && root.pendingAction.length === 0
                        onClicked: root.restoreSavedSession()
                    }
                }
            }

            Card {
                visible: !Auth.authenticated
                Layout.fillWidth: true
                contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                implicitHeight: formLayout.implicitHeight + contentPadding * 2

                ColumnLayout {
                    id: formLayout
                    anchors.left: parent.left
                    anchors.right: parent.right
                    spacing: Metrics.spacingLg

                    SegmentedControl {
                        Layout.fillWidth: true
                        visible: root.mode === "login" || root.mode === "register"
                        enabled: !root.credentialPending
                        equalWidths: true
                        variant: "toggle"
                        accessibleName: qsTr("Authentication action")
                        model: [{ label: qsTr("Sign in"), value: "login" }, { label: qsTr("Create account"), value: "register" }]
                        currentValue: root.mode
                        onActivated: function(value) { root.setMode(value) }
                    }

                    AuthField {
                        id: displayNameField
                        Layout.fillWidth: true
                        visible: root.mode === "register"
                        enabled: !root.credentialPending
                        label: qsTr("Display name (optional)")
                        placeholderText: qsTr("Your name")
                        maximumLength: 161
                        errorText: root.errorField === "displayName" ? root.fieldError : ""
                        onEdited: root.edited("displayName")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: emailField
                        Layout.fillWidth: true
                        enabled: !root.credentialPending
                        label: root.mode === "reset" ? qsTr("Account email (optional)") : qsTr("Email address")
                        placeholderText: qsTr("you@example.com")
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
                        enabled: !root.credentialPending
                        password: true
                        label: qsTr("Password")
                        placeholderText: qsTr("8 to 72 UTF-8 bytes")
                        errorText: root.errorField === "password" ? root.fieldError : ""
                        onEdited: root.edited("password")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: confirmPasswordField
                        Layout.fillWidth: true
                        visible: root.mode === "register"
                        enabled: !root.credentialPending
                        password: true
                        label: qsTr("Confirm password")
                        placeholderText: qsTr("Repeat your password")
                        errorText: root.errorField === "confirmPassword" ? root.fieldError : ""
                        onEdited: root.edited("confirmPassword")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: referralField
                        Layout.fillWidth: true
                        visible: root.mode === "register"
                        enabled: !root.credentialPending
                        label: qsTr("Referral code (optional)")
                        placeholderText: qsTr("Referral code")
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
                            enabled: !root.credentialPending
                            text: qsTr("I accept the Terms and Conditions")
                            font: Theme.fontBody
                            padding: 0
                            spacing: Metrics.spacingMd
                            implicitHeight: Math.max(Metrics.minimumTouchTarget, termsText.implicitHeight)
                            Accessible.role: Accessible.CheckBox
                            Accessible.name: text
                            Accessible.description: root.errorField === "terms" ? root.fieldError
                                    : qsTr("Required to create a personal account")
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
                        }
                    }

                    AuthField {
                        id: resetTokenField
                        Layout.fillWidth: true
                        visible: root.mode === "reset"
                        enabled: !root.credentialPending
                        label: qsTr("Reset token")
                        placeholderText: qsTr("Token from your reset email")
                        errorText: root.errorField === "resetToken" ? root.fieldError : ""
                        onEdited: root.edited("resetToken")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: newPasswordField
                        Layout.fillWidth: true
                        visible: root.mode === "reset"
                        enabled: !root.credentialPending
                        password: true
                        label: qsTr("New password")
                        placeholderText: qsTr("8 to 72 UTF-8 bytes")
                        errorText: root.errorField === "newPassword" ? root.fieldError : ""
                        onEdited: root.edited("newPassword")
                        onAccepted: root.submitCurrent()
                    }

                    AuthField {
                        id: confirmNewPasswordField
                        Layout.fillWidth: true
                        visible: root.mode === "reset"
                        enabled: !root.credentialPending
                        password: true
                        label: qsTr("Confirm new password")
                        placeholderText: qsTr("Repeat your new password")
                        errorText: root.errorField === "confirmNewPassword" ? root.fieldError : ""
                        onEdited: root.edited("confirmNewPassword")
                        onAccepted: root.submitCurrent()
                    }

                    PrimaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Metrics.minimumTouchTarget
                        text: root.primaryText()
                        busy: root.credentialPending
                        enabled: root.readyToSubmit()
                        onClicked: root.submitCurrent()
                    }

                    GhostButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: root.mode === "login"
                        enabled: !root.credentialPending
                        text: qsTr("Forgot password?")
                        onClicked: root.setMode("reset-request")
                    }

                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: root.mode === "reset-request" && root.successMessage.length > 0
                        enabled: !root.credentialPending
                        text: qsTr("I have a reset token")
                        onClicked: root.setMode("reset")
                    }

                    GhostButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                        visible: root.mode === "reset-request" || root.mode === "reset"
                        enabled: !root.credentialPending
                        text: qsTr("Back to sign in")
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
                onLogoutAllRequested: root.logoutAll()
            }

            Text {
                visible: !Auth.authenticated
                Layout.fillWidth: true
                text: qsTr("Saved session credentials are managed by native secure storage and are never shown here.")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
            }
        }
    }
}
