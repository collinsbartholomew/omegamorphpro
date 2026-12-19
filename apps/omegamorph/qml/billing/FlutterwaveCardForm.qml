pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import OmegaMorph

/**
 * FlutterwaveCardForm — card collection for the Flutterwave v4 rail (v4 has
 * no hosted checkout, so the card is collected in-app).
 *
 * Flow: the fields are validated client-side (Luhn/expiry/CVV in C++) and the
 * PLAINTEXT fields are posted over the existing TLS API call; the backend
 * encrypts them AES-256-GCM server-side under the merchant encryption key,
 * which never ships in this binary. No motion; token-only styling; every
 * field is a real AT target with an accessible name.
 */
ColumnLayout {
    id: root

    objectName: "flutterwaveCardForm"

    /// Inline validation error (mapped from the C++ error code).
    property string errorMessage: ""

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("CARD DETAILS")

    /// Wipe every plaintext field (dialog close, method switch, post-submit).
    function clear() {
        cardNumberField.text = ""
        expiryMonthField.text = ""
        expiryYearField.text = ""
        cvvField.text = ""
        root.errorMessage = ""
    }

    /// Validate via C++ and return the normalized PLAINTEXT field map for the
    /// backend order call ({} on failure — the reason lands in errorMessage).
    /// Encryption is the backend's job; no key material exists on this device.
    function tryCard() {
        var result = Billing.validateFlutterwaveCard(cardNumberField.text,
                                                     expiryMonthField.text,
                                                     expiryYearField.text,
                                                     cvvField.text)
        if (!result.ok) {
            root.errorMessage = root.messageFor(result.error)
            return ({})
        }
        return result.card
    }

    /// Stable C++ error codes → user messages (never echoes card data).
    function messageFor(code) {
        switch (String(code)) {
        case "card_number":
            return qsTr("ENTER THE FULL CARD NUMBER (12–19 DIGITS).")
        case "card_number_luhn":
            return qsTr("THAT CARD NUMBER FAILED THE CHECKSUM — RE-CHECK THE DIGITS.")
        case "expiry_month":
            return qsTr("ENTER THE EXPIRY MONTH (01–12).")
        case "expiry_year":
            return qsTr("ENTER THE EXPIRY YEAR (2 DIGITS, E.G. 29, OR 2029).")
        case "expiry_past":
            return qsTr("THAT CARD HAS EXPIRED.")
        case "cvv":
            return qsTr("ENTER THE 3- OR 4-DIGIT SECURITY CODE.")
        default:
            return qsTr("CARD DETAILS COULD NOT BE VERIFIED — TRY AGAIN.")
        }
    }

    spacing: Metrics.spacingSm

    Text {
        Layout.fillWidth: true
        text: qsTr("CARD DETAILS")
        color: Colors.foreground
        font: Theme.fontLabel
        textFormat: Text.PlainText
        Accessible.role: Accessible.Heading
        Accessible.name: text
    }

    Text {
        Layout.fillWidth: true
        text: qsTr("SENT OVER AN ENCRYPTED CONNECTION TO OUR PAYMENT SERVER — CARD DETAILS ARE NEVER STORED OR LOGGED.")
        color: Colors.mutedForeground
        font: Theme.fontSmall
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        Accessible.ignored: true
    }

    // Card number — digits auto-grouped in fours while typing/pasting. The
    // authoritative Luhn + length check runs in C++ at submit time.
    TextField {
        id: cardNumberField
        objectName: "flutterwaveCardNumberField"
        Layout.fillWidth: true
        accessibleName: qsTr("CARD NUMBER")
        placeholderText: qsTr("1234 5678 9012 3456")
        inputMethodHints: Qt.ImhDigitsOnly | Qt.ImhNoPredictiveText
        onTextEdited: {
            var digits = text.replace(/[^0-9]/g, "").slice(0, 19)
            var grouped = digits.replace(/(.{4})(?=.)/g, "$1 ")
            if (text !== grouped)
                text = grouped
        }
    }

    // Expiry — month (01-12) + year (YY or YYYY); focus advances as fields
    // complete. C++ re-validates and rejects past/expired dates at submit.
    RowLayout {
        Layout.fillWidth: true
        spacing: Metrics.spacingSm

        TextField {
            id: expiryMonthField
            objectName: "flutterwaveExpiryMonthField"
            Layout.fillWidth: true
            accessibleName: qsTr("EXPIRY MONTH")
            placeholderText: qsTr("MM")
            inputMethodHints: Qt.ImhDigitsOnly | Qt.ImhNoPredictiveText
            maximumLength: 2
            validator: RegularExpressionValidator {
                regularExpression: /^(0?[1-9]|1[0-2])?$/
            }
            onTextEdited: {
                if (text.length === 2)
                    expiryYearField.forceActiveFocus()
            }
        }

        TextField {
            id: expiryYearField
            objectName: "flutterwaveExpiryYearField"
            Layout.fillWidth: true
            accessibleName: qsTr("EXPIRY YEAR")
            placeholderText: qsTr("YY")
            inputMethodHints: Qt.ImhDigitsOnly | Qt.ImhNoPredictiveText
            maximumLength: 4
            validator: RegularExpressionValidator {
                regularExpression: /^(20)?[0-9]{0,2}$/
            }
            onTextEdited: {
                if (text.length === 2 || text.length === 4)
                    cvvField.forceActiveFocus()
            }
        }
    }

    // CVV — masked like the other sensitive fields in the app: ImhSensitiveData
    // keeps it out of keystroke caches/suggestions.
    TextField {
        id: cvvField
        objectName: "flutterwaveCvvField"
        Layout.fillWidth: true
        accessibleName: qsTr("SECURITY CODE (CVV)")
        placeholderText: qsTr("CVV")
        echoMode: TextInput.Password
        inputMethodHints: Qt.ImhSensitiveData | Qt.ImhDigitsOnly | Qt.ImhNoPredictiveText
        maximumLength: 4
        validator: RegularExpressionValidator {
            regularExpression: /^[0-9]{0,4}$/
        }
    }

    Text {
        Layout.fillWidth: true
        visible: root.errorMessage.length > 0
        text: root.errorMessage
        color: Colors.destructive
        font: Theme.fontSmall
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        Accessible.ignored: true
    }
}