import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import OmegaMorph

Dialog {
    id: root

    property var supportClient: Api
    property string accountEmail: Auth.email
    property alias firstName: firstNameField.value
    property alias lastName: lastNameField.value
    property alias email: emailField.value
    property alias companyName: companyField.value
    property alias expectedMonthlySpend: spendField.value
    property alias expectedVolume: volumeField.value
    property alias preferredOverageBehavior: overageField.value
    property alias models: modelsField.selectedValues
    property alias useCase: useCaseField.value
    property bool validationAttempted: false
    property bool submitting: false
    property var pendingOperation: 0
    property string submissionError: ""
    property Item focusReturnItem: null
    property Item previousFocusItem: null
    property bool compact: width < 560
    property real maximumDialogHeight: (Overlay.overlay ? Overlay.overlay.height : Metrics.windowHeight) * 0.9
    property real naturalHeight: formColumn.implicitHeight + topPadding + bottomPadding

    readonly property var spendOptions: [qsTr("Not sure yet"), qsTr("$1K-5K"), qsTr("$5K-15K"), qsTr("$15K-50K"), qsTr("$50K+")]
    readonly property var volumeOptions: [qsTr("Not sure yet"), qsTr("< 100 hours/mo"), qsTr("100-500 hours/mo"), qsTr("500-2,000 hours/mo"), qsTr("2,000+ hours/mo")]
    readonly property var overageOptions: [qsTr("Not sure / Let's discuss"), qsTr("Hard cap (stop usage)"), qsTr("Invoice overage"), qsTr("Manual approval")]
    readonly property var modelOptions: [qsTr("Lucy Image"), qsTr("Lucy"), qsTr("Lucy Realtime"), qsTr("Lucy Restyle"), qsTr("Lucy Restyle Realtime")]

    signal submissionSucceeded(string message)
    signal submissionFailed(string message)

    function nameError(value, fieldName) {
        if (value.length < 2)
            return qsTr("%1 must be at least 2 characters").arg(fieldName)
        if (value.length > 50)
            return qsTr("%1 is too long").arg(fieldName)
        return ""
    }

    function emailError(value) {
        var emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/
        return emailPattern.test(value) ? "" : qsTr("Please enter a valid email address")
    }

    function companyError(value) {
        if (value.length < 2)
            return qsTr("Company name must be at least 2 characters")
        if (value.length > 100)
            return qsTr("Company name is too long")
        return ""
    }

    function spendError(value) {
        return root.spendOptions.indexOf(value) >= 0 ? "" : qsTr("Please select expected monthly spend")
    }

    function volumeError(value) {
        return root.volumeOptions.indexOf(value) >= 0 ? "" : qsTr("Please select expected volume")
    }

    function overageError(value) {
        return root.overageOptions.indexOf(value) >= 0 ? "" : qsTr("Please select overage behavior")
    }

    function modelsError(values) {
        for (var index = 0; index < values.length; ++index) {
            if (root.modelOptions.indexOf(values[index]) < 0)
                return qsTr("Invalid model selected")
        }
        return ""
    }

    function useCaseError(value) {
        if (value.length < 10)
            return qsTr("Please describe your use case (at least 10 characters)")
        if (value.length > 2000)
            return qsTr("Use case description is too long (max 2000 characters)")
        return ""
    }

    function validForm() {
        return nameError(firstNameField.value, qsTr("First name")).length === 0
                && nameError(lastNameField.value, qsTr("Last name")).length === 0
                && emailError(emailField.value).length === 0
                && companyError(companyField.value).length === 0
                && spendError(spendField.value).length === 0
                && volumeError(volumeField.value).length === 0
                && overageError(overageField.value).length === 0
                && modelsError(modelsField.selectedValues).length === 0
                && useCaseError(useCaseField.value).length === 0
    }

    function firstValidationError() {
        const firstNameError = nameError(firstNameField.value, qsTr("First name"))
        if (firstNameError.length > 0)
            return firstNameError
        const lastNameError = nameError(lastNameField.value, qsTr("Last name"))
        if (lastNameError.length > 0)
            return lastNameError
        const invalidEmail = emailError(emailField.value)
        if (invalidEmail.length > 0)
            return invalidEmail
        const invalidCompany = companyError(companyField.value)
        if (invalidCompany.length > 0)
            return invalidCompany
        const invalidSpend = spendError(spendField.value)
        if (invalidSpend.length > 0)
            return invalidSpend
        const invalidVolume = volumeError(volumeField.value)
        if (invalidVolume.length > 0)
            return invalidVolume
        const invalidOverage = overageError(overageField.value)
        if (invalidOverage.length > 0)
            return invalidOverage
        const invalidModels = modelsError(modelsField.selectedValues)
        if (invalidModels.length > 0)
            return invalidModels
        return useCaseError(useCaseField.value)
    }

    function firstInvalidField() {
        if (nameError(firstNameField.value, qsTr("First name")).length > 0)
            return firstNameField
        if (nameError(lastNameField.value, qsTr("Last name")).length > 0)
            return lastNameField
        if (emailError(emailField.value).length > 0)
            return emailField
        if (companyError(companyField.value).length > 0)
            return companyField
        if (spendError(spendField.value).length > 0)
            return spendField
        if (volumeError(volumeField.value).length > 0)
            return volumeField
        if (overageError(overageField.value).length > 0)
            return overageField
        if (modelsError(modelsField.selectedValues).length > 0)
            return modelsField
        if (useCaseError(useCaseField.value).length > 0)
            return useCaseField
        return null
    }

    function revealField(field) {
        if (!field)
            return
        const origin = field.mapToItem(flickable.contentItem, 0, 0)
        const margin = Metrics.spacingLg
        const top = origin.y - margin
        const bottom = origin.y + field.height + margin
        if (top < flickable.contentY)
            flickable.contentY = Math.max(0, top)
        else if (bottom > flickable.contentY + flickable.height)
            flickable.contentY = Math.min(Math.max(0, flickable.contentHeight - flickable.height),
                                          bottom - flickable.height)
    }

    function focusFirstInvalid() {
        const field = root.firstInvalidField()
        if (!field)
            return
        field.focusInput()
        root.revealField(field)
    }

    function supportPayload() {
        return {
            "subject": qsTr("Enterprise Plan inquiry"),
            "message": [
                qsTr("First Name: ") + firstNameField.value,
                qsTr("Last Name: ") + lastNameField.value,
                qsTr("Email: ") + emailField.value,
                qsTr("Company Name: ") + companyField.value,
                qsTr("Expected Monthly Spend: ") + spendField.value,
                qsTr("Expected Volume: ") + volumeField.value,
                qsTr("Preferred Overage Behavior: ") + overageField.value,
                qsTr("Models: ") + (modelsField.selectedValues.length > 0 ? modelsField.selectedValues.join(", ") : qsTr("None selected")),
                "",
                qsTr("Use Case:"),
                useCaseField.value
            ].join("\n")
        }
    }

    function resetForm() {
        firstNameField.value = ""
        lastNameField.value = ""
        emailField.value = root.accountEmail
        companyField.value = ""
        spendField.value = ""
        volumeField.value = ""
        overageField.value = ""
        modelsField.selectedValues = []
        useCaseField.value = ""
        root.validationAttempted = false
        root.submissionError = ""
    }

    function failSubmission(message) {
        root.submitting = false
        root.pendingOperation = 0
        root.submissionError = message
        App.notify(qsTr("Failed to send inquiry"), "error")
        root.submissionFailed(message)
    }

    function submit() {
        if (root.submitting)
            return
        root.validationAttempted = true
        root.submissionError = ""
        if (!root.validForm()) {
            const validationError = root.firstValidationError()
            root.focusFirstInvalid()
            if (validationError.length > 0)
                flickable.announceError(validationError)
            return
        }
        var payload = root.supportPayload()
        if (payload.subject.length === 0 || payload.subject.length > 200
                || payload.message.length === 0 || payload.message.length > 4000) {
            root.submissionError = qsTr("The support request is too long")
            useCaseField.focusInput()
            return
        }
        root.submitting = true
        try {
            var operation = root.supportClient.createSupportTicket(payload.subject, payload.message)
            if (operation === undefined || operation === null || operation <= 0)
                throw new Error("Invalid support operation")
            root.pendingOperation = operation
        } catch (error) {
            root.failSubmission(qsTr("Support is unavailable. Please try again later."))
        }
    }

    modal: true
    focus: true
    closePolicy: Popup.NoAutoClose
    anchors.centerIn: Overlay.overlay
    width: Math.min(Metrics.dialogWidthLarge, Math.max(280, (Overlay.overlay ? Overlay.overlay.width : 1024) - 32))
    height: Math.min(root.maximumDialogHeight, root.naturalHeight)
    padding: Metrics.spacingXl
    title: qsTr("Enterprise Plan")
    header: null

    Overlay.modal: Rectangle {
        color: Colors.scrimSoft
    }

    onAccountEmailChanged: {
        if (root.accountEmail.length > 0)
            emailField.value = root.accountEmail
    }
    onAboutToShow: {
        root.previousFocusItem = root.focusReturnItem
        if (!root.previousFocusItem && flickable.Window.window)
            root.previousFocusItem = flickable.Window.window.activeFocusItem
    }
    onOpened: {
        if (emailField.value.length === 0)
            emailField.value = root.accountEmail
        Qt.callLater(firstNameField.focusInput)
    }
    onSubmissionErrorChanged: {
        if (root.opened && root.submissionError.length > 0)
            flickable.announceError(root.submissionError)
    }
    onClosed: {
        root.validationAttempted = false
        root.submissionError = ""
        root.submitting = false
        root.pendingOperation = 0
        const item = root.focusReturnItem ? root.focusReturnItem : root.previousFocusItem
        root.previousFocusItem = null
        if (item) {
            Qt.callLater(function() {
                if (item && item.visible && item.enabled)
                    item.forceActiveFocus()
            })
        }
    }

    Connections {
        target: root.supportClient

        function onRequestFinished(operationId, result) {
            if (!root.submitting || operationId !== root.pendingOperation)
                return
            root.pendingOperation = 0
            root.submitting = false
            if (result.ok) {
                var successMessage = qsTr("Enterprise inquiry sent!")
                root.resetForm()
                root.close()
                App.notify(successMessage, "success")
                root.submissionSucceeded(successMessage)
            } else {
                var message = result.message && result.message.length > 0 ? result.message : result.serverMessage
                root.submissionError = message && message.length > 0 ? message : qsTr("Please try again later.")
                App.notify(qsTr("Failed to send inquiry"), "error")
                root.submissionFailed(root.submissionError)
            }
        }
    }

    background: Rectangle {
        color: Colors.popover
        border.color: Colors.border
        border.width: Metrics.borderWidth
        radius: Metrics.radiusBase
        clip: true
    }

    contentItem: Flickable {
        id: flickable

        function announceError(message) {
            if (message.length > 0)
                Accessible.announce(message, Accessible.Assertive)
        }

        Keys.onEscapePressed: function (event) {
            event.accepted = true;
        }

        implicitHeight: formColumn.implicitHeight
        contentWidth: width
        contentHeight: formColumn.implicitHeight
        interactive: contentHeight > height
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        Accessible.role: Accessible.Dialog
        Accessible.name: root.title
        Accessible.description: qsTr("Tell us about your needs and our sales team will put together a custom enterprise plan for you.")
        Accessible.focusable: true
        ScrollBar.vertical: StyledScrollBar {}

        Column {
            id: formColumn

            width: flickable.width
            spacing: Metrics.spacingXl

            RowLayout {
                width: parent.width
                spacing: Metrics.spacingMd

                Rectangle {
                    Layout.preferredWidth: Metrics.accentDotSize
                    Layout.preferredHeight: Metrics.accentDotSize
                    radius: Metrics.radiusFull
                    color: Colors.accent
                    Accessible.ignored: true

                    Text {
                        anchors.centerIn: parent
                        text: "E"
                        color: Colors.textOnAccent
                        font: Theme.fontBody
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: root.title
                    color: Colors.foreground
                    font: Theme.fontTitle
                    elide: Text.ElideRight
                }

                FormButton {
                    text: "×"
                    textOnly: true
                    enabled: !root.submitting
                    Accessible.name: qsTr("Close enterprise form")
                    Layout.preferredWidth: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                    Layout.preferredHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                    onClicked: root.close()
                }
            }

            Text {
                width: parent.width
                text: qsTr("Tell us about your needs and our sales team will put together a custom enterprise plan for you.")
                color: Colors.mutedForeground
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                lineHeight: Theme.leadingNormal
                Accessible.ignored: true
            }

            GridLayout {
                width: parent.width
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingLg

                FormField {
                    id: firstNameField

                    Layout.fillWidth: true
                    label: qsTr("First Name")
                    placeholder: qsTr("John")
                    errorText: root.validationAttempted ? root.nameError(value, qsTr("First name")) : ""
                    onAccepted: root.submit()
                }

                FormField {
                    id: lastNameField

                    Layout.fillWidth: true
                    label: qsTr("Last Name")
                    placeholder: qsTr("Doe")
                    errorText: root.validationAttempted ? root.nameError(value, qsTr("Last name")) : ""
                    onAccepted: root.submit()
                }
            }

            GridLayout {
                width: parent.width
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingLg

                FormField {
                    id: emailField

                    Layout.fillWidth: true
                    label: qsTr("Email")
                    placeholder: qsTr("john@company.com")
                    emailInput: true
                    errorText: root.validationAttempted ? root.emailError(value) : ""
                    onAccepted: root.submit()
                }

                FormField {
                    id: companyField

                    Layout.fillWidth: true
                    label: qsTr("Company Name")
                    placeholder: qsTr("Acme Inc.")
                    errorText: root.validationAttempted ? root.companyError(value) : ""
                    onAccepted: root.submit()
                }
            }

            GridLayout {
                width: parent.width
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingLg

                FormField {
                    id: spendField

                    Layout.fillWidth: true
                    label: qsTr("Expected Monthly Spend")
                    placeholder: qsTr("Select range")
                    selection: true
                    options: root.spendOptions
                    errorText: root.validationAttempted ? root.spendError(value) : ""
                }

                FormField {
                    id: volumeField

                    Layout.fillWidth: true
                    label: qsTr("Expected Volume")
                    placeholder: qsTr("Select range")
                    selection: true
                    options: root.volumeOptions
                    errorText: root.validationAttempted ? root.volumeError(value) : ""
                }
            }

            FormField {
                id: overageField

                width: parent.width
                label: qsTr("If you exceed your monthly allowance, what should happen?")
                placeholder: qsTr("Select preference")
                selection: true
                options: root.overageOptions
                errorText: root.validationAttempted ? root.overageError(value) : ""
            }

            ProductMultiSelect {
                id: modelsField

                width: parent.width
                label: qsTr("Which models are you interested in?")
                options: root.modelOptions
                errorText: root.validationAttempted ? root.modelsError(selectedValues) : ""
            }

            FormField {
                id: useCaseField

                width: parent.width
                label: qsTr("Use Case")
                placeholder: qsTr("Tell us about your use case, expected integration, and any specific requirements...")
                multiline: true
                controlHeight: 112
                errorText: root.validationAttempted ? root.useCaseError(value) : ""
            }

            Text {
                width: parent.width
                visible: root.submissionError.length > 0
                text: root.submissionError
                color: Colors.destructive
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                Accessible.role: Accessible.AlertMessage
                Accessible.name: text
            }

            RowLayout {
                width: parent.width
                spacing: Metrics.spacingMd

                Item {
                    Layout.fillWidth: true
                }

                FormButton {
                    text: qsTr("Cancel")
                    enabled: !root.submitting
                    onClicked: root.close()
                }

                FormButton {
                    primary: true
                    text: root.submitting ? qsTr("Sending...") : qsTr("Submit inquiry")
                    enabled: !root.submitting
                    onClicked: root.submit()
                }
            }
        }
    }

    component FormButton: Button {
        id: button

        property bool primary: false
        property bool textOnly: false

        implicitWidth: textOnly ? buttonLabel.implicitWidth + Metrics.spacingMd : 104
        implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.buttonHeight
        padding: Metrics.spacingMd
        focusPolicy: Qt.StrongFocus
        hoverEnabled: true
        Accessible.role: Accessible.Button
        Accessible.name: button.text
        Accessible.focusable: button.enabled

        contentItem: Text {
            id: buttonLabel

            text: button.text
            color: !button.enabled ? Colors.mutedForeground : button.primary ? Colors.textOnPrimary : Colors.foreground
            font: Qt.font({ family: Theme.fontButton.family, pixelSize: Theme.fontButton.pixelSize,
                            weight: Theme.fontButton.weight,
                            underline: button.textOnly && !button.primary })
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }

        background: Rectangle {
            visible: !button.textOnly
            color: !button.enabled ? Colors.secondary : button.primary ? button.pressed ? Colors.mutedForeground : Colors.primary : button.hovered ? Colors.secondary : Colors.card
            border.width: button.primary ? 0 : Metrics.borderWidth
            border.color: button.activeFocus ? Colors.accent : Colors.inputBorder
            radius: Metrics.radiusFull
        }
    }
}
