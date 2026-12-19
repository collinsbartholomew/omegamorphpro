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

    readonly property var spendOptions: [qsTr("NOT SURE YET"), qsTr("$1K-5K"), qsTr("$5K-15K"), qsTr("$15K-50K"), qsTr("$50K+")]
    readonly property var volumeOptions: [qsTr("NOT SURE YET"), qsTr("< 100 HOURS/MO"), qsTr("100-500 HOURS/MO"), qsTr("500-2,000 HOURS/MO"), qsTr("2,000+ HOURS/MO")]
    readonly property var overageOptions: [qsTr("NOT SURE / LET'S DISCUSS"), qsTr("HARD CAP (STOP USAGE)"), qsTr("INVOICE OVERAGE"), qsTr("MANUAL APPROVAL")]
    readonly property var modelOptions: [qsTr("LUCY IMAGE"), qsTr("LUCY"), qsTr("LUCY REALTIME"), qsTr("LUCY RESTYLE"), qsTr("LUCY RESTYLE REALTIME")]

    signal submissionSucceeded(string message)
    signal submissionFailed(string message)

    function nameError(value, fieldName) {
        if (value.length < 2)
            return qsTr("%1 MUST BE AT LEAST 2 CHARACTERS").arg(fieldName)
        if (value.length > 50)
            return qsTr("%1 IS TOO LONG").arg(fieldName)
        return ""
    }

    function emailError(value) {
        var emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/
        return emailPattern.test(value) ? "" : qsTr("PLEASE ENTER A VALID EMAIL ADDRESS")
    }

    function companyError(value) {
        if (value.length < 2)
            return qsTr("COMPANY NAME MUST BE AT LEAST 2 CHARACTERS")
        if (value.length > 100)
            return qsTr("COMPANY NAME IS TOO LONG")
        return ""
    }

    function spendError(value) {
        return root.spendOptions.indexOf(value) >= 0 ? "" : qsTr("PLEASE SELECT EXPECTED MONTHLY SPEND")
    }

    function volumeError(value) {
        return root.volumeOptions.indexOf(value) >= 0 ? "" : qsTr("PLEASE SELECT EXPECTED VOLUME")
    }

    function overageError(value) {
        return root.overageOptions.indexOf(value) >= 0 ? "" : qsTr("PLEASE SELECT OVERAGE BEHAVIOR")
    }

    function modelsError(values) {
        for (var index = 0; index < values.length; ++index) {
            if (root.modelOptions.indexOf(values[index]) < 0)
                return qsTr("INVALID MODEL SELECTED")
        }
        return ""
    }

    function useCaseError(value) {
        if (value.length < 10)
            return qsTr("PLEASE DESCRIBE YOUR USE CASE (AT LEAST 10 CHARACTERS)")
        if (value.length > 2000)
            return qsTr("USE CASE DESCRIPTION IS TOO LONG (MAX 2000 CHARACTERS)")
        return ""
    }

    function validForm() {
        return nameError(firstNameField.value, qsTr("FIRST NAME")).length === 0
                && nameError(lastNameField.value, qsTr("LAST NAME")).length === 0
                && emailError(emailField.value).length === 0
                && companyError(companyField.value).length === 0
                && spendError(spendField.value).length === 0
                && volumeError(volumeField.value).length === 0
                && overageError(overageField.value).length === 0
                && modelsError(modelsField.selectedValues).length === 0
                && useCaseError(useCaseField.value).length === 0
    }

    function firstValidationError() {
        const firstNameError = nameError(firstNameField.value, qsTr("FIRST NAME"))
        if (firstNameError.length > 0)
            return firstNameError
        const lastNameError = nameError(lastNameField.value, qsTr("LAST NAME"))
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
        if (nameError(firstNameField.value, qsTr("FIRST NAME")).length > 0)
            return firstNameField
        if (nameError(lastNameField.value, qsTr("LAST NAME")).length > 0)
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
            "subject": qsTr("ENTERPRISE PLAN INQUIRY"),
            "message": [
                qsTr("FIRST NAME: ") + firstNameField.value,
                qsTr("LAST NAME: ") + lastNameField.value,
                qsTr("EMAIL: ") + emailField.value,
                qsTr("COMPANY NAME: ") + companyField.value,
                qsTr("EXPECTED MONTHLY SPEND: ") + spendField.value,
                qsTr("EXPECTED VOLUME: ") + volumeField.value,
                qsTr("PREFERRED OVERAGE BEHAVIOR: ") + overageField.value,
                qsTr("MODELS: ") + (modelsField.selectedValues.length > 0 ? modelsField.selectedValues.join(", ") : qsTr("NONE SELECTED")),
                "",
                qsTr("USE CASE:"),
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
        App.notify(qsTr("FAILED TO SEND INQUIRY"), "error")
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
            root.submissionError = qsTr("THE SUPPORT REQUEST IS TOO LONG")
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
            root.failSubmission(qsTr("SUPPORT IS UNAVAILABLE. PLEASE TRY AGAIN LATER."))
        }
    }

    modal: true
    focus: true
    closePolicy: Popup.NoAutoClose
    anchors.centerIn: Overlay.overlay
    width: Math.min(Metrics.dialogWidthLarge, Math.max(280, (Overlay.overlay ? Overlay.overlay.width : 1024) - 32))
    height: Math.min(root.maximumDialogHeight, root.naturalHeight)
    padding: Metrics.spacingXl
    title: qsTr("ENTERPRISE PLAN")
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
                var successMessage = qsTr("ENTERPRISE INQUIRY SENT!")
                root.resetForm()
                root.close()
                App.notify(successMessage, "success")
                root.submissionSucceeded(successMessage)
            } else {
                var message = result.message && result.message.length > 0 ? result.message : result.serverMessage
                root.submissionError = message && message.length > 0 ? message : qsTr("PLEASE TRY AGAIN LATER.")
                App.notify(qsTr("FAILED TO SEND INQUIRY"), "error")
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

        // Hex-tech corner frame (signature motif from the original panels).
        CornerTicks {
            anchors.fill: parent
            inset: Metrics.spacingMd
            tickSize: 10
            thickness: 1
            color: Qt.rgba(Colors.accent.r, Colors.accent.g, Colors.accent.b, 0.4)
            Accessible.ignored: true
        }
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
        Accessible.description: qsTr("TELL US ABOUT YOUR NEEDS AND OUR SALES TEAM WILL PUT TOGETHER A CUSTOM ENTERPRISE PLAN FOR YOU.")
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
                        textFormat: Text.PlainText
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: root.title
                    color: Colors.foreground
                    font: Theme.fontTitle
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                }

                FormButton {
                    text: "×"
                    textOnly: true
                    enabled: !root.submitting
                    Accessible.name: qsTr("CLOSE ENTERPRISE FORM")
                    Layout.preferredWidth: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                    Layout.preferredHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                    onClicked: root.close()
                }
            }

            Text {
                width: parent.width
                text: qsTr("TELL US ABOUT YOUR NEEDS AND OUR SALES TEAM WILL PUT TOGETHER A CUSTOM ENTERPRISE PLAN FOR YOU.")
                color: Colors.mutedForeground
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                lineHeight: Theme.leadingNormal
                Accessible.ignored: true
                textFormat: Text.PlainText
            }

            GridLayout {
                width: parent.width
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingLg

                FormField {
                    id: firstNameField

                    Layout.fillWidth: true
                    label: qsTr("FIRST NAME")
                    placeholder: qsTr("JOHN")
                    errorText: root.validationAttempted ? root.nameError(value, qsTr("FIRST NAME")) : ""
                    onAccepted: root.submit()
                }

                FormField {
                    id: lastNameField

                    Layout.fillWidth: true
                    label: qsTr("LAST NAME")
                    placeholder: qsTr("DOE")
                    errorText: root.validationAttempted ? root.nameError(value, qsTr("LAST NAME")) : ""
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
                    label: qsTr("EMAIL")
                    placeholder: qsTr("JOHN@COMPANY.COM")
                    emailInput: true
                    errorText: root.validationAttempted ? root.emailError(value) : ""
                    onAccepted: root.submit()
                }

                FormField {
                    id: companyField

                    Layout.fillWidth: true
                    label: qsTr("COMPANY NAME")
                    placeholder: qsTr("ACME INC.")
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
                    label: qsTr("EXPECTED MONTHLY SPEND")
                    placeholder: qsTr("SELECT RANGE")
                    selection: true
                    options: root.spendOptions
                    errorText: root.validationAttempted ? root.spendError(value) : ""
                }

                FormField {
                    id: volumeField

                    Layout.fillWidth: true
                    label: qsTr("EXPECTED VOLUME")
                    placeholder: qsTr("SELECT RANGE")
                    selection: true
                    options: root.volumeOptions
                    errorText: root.validationAttempted ? root.volumeError(value) : ""
                }
            }

            FormField {
                id: overageField

                width: parent.width
                label: qsTr("IF YOU EXCEED YOUR MONTHLY ALLOWANCE, WHAT SHOULD HAPPEN?")
                placeholder: qsTr("SELECT PREFERENCE")
                selection: true
                options: root.overageOptions
                errorText: root.validationAttempted ? root.overageError(value) : ""
            }

            ProductMultiSelect {
                id: modelsField

                width: parent.width
                label: qsTr("WHICH MODELS ARE YOU INTERESTED IN?")
                options: root.modelOptions
                errorText: root.validationAttempted ? root.modelsError(selectedValues) : ""
            }

            FormField {
                id: useCaseField

                width: parent.width
                label: qsTr("USE CASE")
                placeholder: qsTr("TELL US ABOUT YOUR USE CASE, EXPECTED INTEGRATION, AND ANY SPECIFIC REQUIREMENTS...")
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
                textFormat: Text.PlainText
            }

            RowLayout {
                width: parent.width
                spacing: Metrics.spacingMd

                Item {
                    Layout.fillWidth: true
                }

                FormButton {
                    text: qsTr("CANCEL")
                    enabled: !root.submitting
                    onClicked: root.close()
                }

                FormButton {
                    primary: true
                    text: root.submitting ? qsTr("SENDING...") : qsTr("SUBMIT INQUIRY")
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
        Keys.onReturnPressed: function(event) {
            if (!event.isAutoRepeat && button.enabled)
                button.clicked()
            event.accepted = button.enabled
        }
        Keys.onEnterPressed: function(event) {
            if (!event.isAutoRepeat && button.enabled)
                button.clicked()
            event.accepted = button.enabled
        }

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
            textFormat: Text.PlainText
            }

        background: Rectangle {
            visible: !button.textOnly
            color: !button.enabled ? Colors.secondary : button.primary ? button.pressed ? Colors.mutedForeground : Colors.primary : button.hovered ? Colors.secondary : Colors.card
            border.width: button.activeFocus ? Metrics.focusRingWidth : button.primary ? 0 : Metrics.borderWidth
            border.color: button.activeFocus ? Colors.accent : Colors.inputBorder
            radius: Metrics.radiusFull
        }
    }
}
