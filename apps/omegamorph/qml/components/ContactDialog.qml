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
    property alias industry: industryField.value
    property alias companySize: companySizeField.value
    property alias products: productsField.selectedValues
    property alias message: messageField.value
    property bool validationAttempted: false
    property bool submitting: false
    property var pendingOperation: 0
    property string submissionError: ""
    property Item focusReturnItem: null
    property Item previousFocusItem: null
    property bool compact: width < 560
    property real maximumDialogHeight: (Overlay.overlay ? Overlay.overlay.height : Metrics.windowHeight) * 0.9
    property real naturalHeight: formColumn.implicitHeight + topPadding + bottomPadding

    readonly property var industryOptions: [
        qsTr("ADVERTISING/MARKETING"),
        qsTr("GAMING"),
        qsTr("FILMMAKING/VFX"),
        qsTr("E-COMMERCE/RETAIL"),
        qsTr("ONLINE/SOCIAL MEDIA"),
        qsTr("MUSIC"),
        qsTr("DESIGN/CREATIVE"),
        qsTr("AI/TECHNOLOGY"),
        qsTr("EDUCATION"),
        qsTr("HEALTHCARE"),
        qsTr("OTHER")
    ]
    readonly property var companySizeOptions: ["1-50", "51-200", "201-1000", "1001-10000", "10001+"]
    readonly property var productOptions: [qsTr("LUCY IMAGE"), qsTr("LUCY"), qsTr("LUCY REALTIME"), qsTr("LUCY RESTYLE"), qsTr("LUCY RESTYLE REALTIME")]

    signal enterpriseRequested()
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

    function industryError(value) {
        return root.industryOptions.indexOf(value) >= 0 ? "" : qsTr("PLEASE SELECT AN INDUSTRY")
    }

    function companySizeError(value) {
        return root.companySizeOptions.indexOf(value) >= 0 ? "" : qsTr("PLEASE SELECT A COMPANY SIZE")
    }

    function productsError(values) {
        for (var index = 0; index < values.length; ++index) {
            if (root.productOptions.indexOf(values[index]) < 0)
                return qsTr("INVALID PRODUCT SELECTED")
        }
        return ""
    }

    function messageError(value) {
        if (value.length < 10)
            return qsTr("MESSAGE MUST BE AT LEAST 10 CHARACTERS")
        if (value.length > 2000)
            return qsTr("MESSAGE IS TOO LONG (MAX 2000 CHARACTERS)")
        return ""
    }

    function validForm() {
        return nameError(firstNameField.value, qsTr("FIRST NAME")).length === 0
                && nameError(lastNameField.value, qsTr("LAST NAME")).length === 0
                && emailError(emailField.value).length === 0
                && companyError(companyField.value).length === 0
                && companySizeError(companySizeField.value).length === 0
                && industryError(industryField.value).length === 0
                && productsError(productsField.selectedValues).length === 0
                && messageError(messageField.value).length === 0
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
        const invalidCompanySize = companySizeError(companySizeField.value)
        if (invalidCompanySize.length > 0)
            return invalidCompanySize
        const invalidIndustry = industryError(industryField.value)
        if (invalidIndustry.length > 0)
            return invalidIndustry
        const invalidProducts = productsError(productsField.selectedValues)
        if (invalidProducts.length > 0)
            return invalidProducts
        return messageError(messageField.value)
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
        if (companySizeError(companySizeField.value).length > 0)
            return companySizeField
        if (industryError(industryField.value).length > 0)
            return industryField
        if (productsError(productsField.selectedValues).length > 0)
            return productsField
        if (messageError(messageField.value).length > 0)
            return messageField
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
            "subject": qsTr("CONTACT INQUIRY"),
            "message": [
                qsTr("FIRST NAME: ") + firstNameField.value,
                qsTr("LAST NAME: ") + lastNameField.value,
                qsTr("EMAIL: ") + emailField.value,
                qsTr("COMPANY NAME: ") + companyField.value,
                qsTr("INDUSTRY: ") + industryField.value,
                qsTr("COMPANY SIZE: ") + companySizeField.value + qsTr(" EMPLOYEES"),
                qsTr("PRODUCTS: ") + (productsField.selectedValues.length > 0 ? productsField.selectedValues.join(", ") : qsTr("NONE SELECTED")),
                "",
                qsTr("MESSAGE:"),
                messageField.value
            ].join("\n")
        }
    }

    function resetForm() {
        firstNameField.value = ""
        lastNameField.value = ""
        emailField.value = root.accountEmail
        companyField.value = ""
        companySizeField.value = ""
        industryField.value = ""
        productsField.selectedValues = []
        messageField.value = ""
        root.validationAttempted = false
        root.submissionError = ""
    }

    function failSubmission(message) {
        root.submitting = false
        root.pendingOperation = 0
        root.submissionError = message
        App.notify(qsTr("FAILED TO SEND MESSAGE"), "error")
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
            messageField.focusInput()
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
    title: qsTr("CONTACT US")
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
                if (App.activeDialog.length > 0)
                    return;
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
                var successMessage = qsTr("MESSAGE SENT SUCCESSFULLY!")
                root.resetForm()
                root.close()
                App.notify(successMessage, "success")
                root.submissionSucceeded(successMessage)
            } else {
                var message = result.message && result.message.length > 0 ? result.message : result.serverMessage
                root.submissionError = message && message.length > 0 ? message : qsTr("PLEASE TRY AGAIN LATER.")
                App.notify(qsTr("FAILED TO SEND MESSAGE"), "error")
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
        Accessible.description: qsTr("PLEASE FILL OUT THE FORM BELOW, AND A TEAM MEMBER WILL GET IN TOUCH WITH YOU SHORTLY. IF YOU'RE INTERESTED TO USE THE API, PLEASE REVIEW OUR API DOCUMENTATION.")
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
                        text: "@"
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
                    Accessible.name: qsTr("CLOSE CONTACT FORM")
                    Layout.preferredWidth: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                    Layout.preferredHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                    onClicked: root.close()
                }
            }

            Text {
                width: parent.width
                text: qsTr("PLEASE FILL OUT THE FORM BELOW, AND A TEAM MEMBER WILL GET IN TOUCH WITH YOU SHORTLY.")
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

            FormField {
                id: emailField

                width: parent.width
                label: qsTr("EMAIL")
                placeholder: qsTr("JOHN@COMPANY.COM")
                emailInput: true
                errorText: root.validationAttempted ? root.emailError(value) : ""
                onAccepted: root.submit()
            }

            GridLayout {
                width: parent.width
                columns: root.compact ? 1 : 3
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingLg

                FormField {
                    id: companyField

                    Layout.fillWidth: true
                    label: qsTr("COMPANY NAME")
                    placeholder: qsTr("ACME INC.")
                    errorText: root.validationAttempted ? root.companyError(value) : ""
                    onAccepted: root.submit()
                }

                FormField {
                    id: companySizeField

                    Layout.fillWidth: true
                    label: qsTr("COMPANY SIZE")
                    placeholder: qsTr("SELECT COMPANY SIZE")
                    selection: true
                    options: root.companySizeOptions
                    optionSuffix: qsTr(" EMPLOYEES")
                    errorText: root.validationAttempted ? root.companySizeError(value) : ""
                }

                FormField {
                    id: industryField

                    Layout.fillWidth: true
                    label: qsTr("INDUSTRY")
                    placeholder: qsTr("SELECT YOUR INDUSTRY")
                    selection: true
                    options: root.industryOptions
                    errorText: root.validationAttempted ? root.industryError(value) : ""
                }
            }

            ProductMultiSelect {
                id: productsField

                width: parent.width
                label: qsTr("WHAT PRODUCTS ARE YOU INTERESTED IN?")
                options: root.productOptions
                errorText: root.validationAttempted ? root.productsError(selectedValues) : ""
            }

            FormField {
                id: messageField

                width: parent.width
                label: qsTr("MESSAGE")
                placeholder: qsTr("TELL US ABOUT YOUR USE CASE AND HOW WE CAN HELP...")
                multiline: true
                controlHeight: 132
                errorText: root.validationAttempted ? root.messageError(value) : ""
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

            GridLayout {
                width: parent.width
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingLg

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingXs

                    Text {
                        text: qsTr("NEED CUSTOM VOLUMES OR SLAS?")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                    }

                    FormButton {
                        text: qsTr("TALK TO SALES")
                        textOnly: true
                        enabled: !root.submitting
                        onClicked: {
                            root.close()
                            Qt.callLater(root.enterpriseRequested)
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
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
                        text: root.submitting ? qsTr("SENDING...") : qsTr("SEND MESSAGE")
                        enabled: !root.submitting
                        onClicked: root.submit()
                    }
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
