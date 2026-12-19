pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Card {
    id: root

    property var billing: Billing
    readonly property int packageColumns: width < Metrics.mobileBreakpoint ? 1 : width < Metrics.tabletBreakpoint ? 2 : 3
    // Payment rails are wider than packs because they carry a tagline and
    // method chips, so they settle at two columns one breakpoint earlier.
    readonly property int providerColumns: width < Metrics.mobileBreakpoint ? 1 : width < Metrics.tabletBreakpoint ? 1 : 2
    readonly property string checkoutHint: root.billing.checkoutUnavailableReason.length > 0
            ? root.billing.checkoutUnavailableReason
            : !root.billing.canCheckout && root.billing.orderBusy ? qsTr("A PAYMENT REQUEST IS IN PROGRESS.") : ""
    signal checkoutRequested(var flutterwaveCard)

    function providerLabel(provider) {
        switch (String(provider).toLowerCase()) {
        case "paystack":
            return qsTr("PAYSTACK")
        case "nowpayments":
            return qsTr("CRYPTO")
        case "flutterwave":
            return qsTr("FLUTTERWAVE")
        case "manual":
            return qsTr("MANUAL VERIFICATION")
        default:
            return String(provider).replace(/[_-]+/g, " ").toUpperCase()
        }
    }

    function providerOptions() {
        const options = []
        const available = root.billing.providers || []
        for (let index = 0; index < available.length; ++index) {
            const provider = String(available[index])
            options.push({ "value": provider, "label": providerLabel(provider) })
        }
        return options
    }

    // What each rail actually accepts, so the payment screen explains the
    // choice instead of showing four identical buttons. The provider only
    // appears here once its key is set on the server. Flutterwave v4 has no
    // hosted checkout — the card fields are collected in this app and encrypted
    // server-side by our backend (the merchant key never ships here).
    function providerTagline(provider) {
        switch (String(provider).toLowerCase()) {
        case "paystack":
            return qsTr("CARDS, BANK TRANSFER AND USSD")
        case "flutterwave":
            return qsTr("INTERNATIONAL CARD, ENCRYPTED BY OUR PAYMENT SERVER")
        case "nowpayments":
            return qsTr("USDT, BITCOIN AND OTHER COINS")
        case "manual":
            return qsTr("CREDITS ARE ADDED BY AN OPERATOR")
        default:
            return ""
        }
    }

    function providerChips(provider) {
        switch (String(provider).toLowerCase()) {
        case "paystack":
            return [qsTr("CARDS"), qsTr("BANK TRANSFER"), qsTr("USSD")]
        case "flutterwave":
            return [qsTr("CARDS"), qsTr("ENCRYPTED SERVER-SIDE")]
        case "nowpayments":
            return [qsTr("USDT"), qsTr("BTC"), qsTr("ETH")]
        case "manual":
            return [qsTr("OPERATOR REVIEW")]
        default:
            return []
        }
    }

    function providerNote(provider) {
        const currency = String(root.billing.currency || "")
        switch (String(provider).toLowerCase()) {
        case "paystack":
        case "flutterwave":
            return currency.length > 0
                    ? qsTr("CHARGED IN %1.").arg(currency)
                    : qsTr("CHARGED IN YOUR LOCAL CURRENCY.")
        case "nowpayments":
            return qsTr("BILLED IN US DOLLARS; THE COIN IS CHOSEN AT CHECKOUT.")
        case "manual":
            return qsTr("NO CARD OR CRYPTO IS CHARGED.")
        default:
            return ""
        }
    }

    function selectPackage(packageKey) {
        if (packageKey === "custom")
            root.billing.selectCustomPack()
        else
            root.billing.selectPackage(packageKey)
    }

    // Savings is derived from the server prices in the same catalog response:
    // the first listed pack is the comparison baseline, so the badge can never
    // drift from what the billing service actually charges.
    readonly property var baselinePackage: root.billing.packages.length > 0 ? root.billing.packages[0] : null
    readonly property real baselinePerCredit: {
        if (root.baselinePackage === null)
            return 0
        const price = Number(root.baselinePackage.price_usd)
        const credits = Number(root.baselinePackage.credits)
        if (!isFinite(price) || !isFinite(credits) || price <= 0 || credits <= 0)
            return 0
        return price / credits
    }

    function savingsPercentFor(packageData) {
        if (packageData === null || packageData === undefined || root.baselinePerCredit <= 0)
            return 0
        const price = Number(packageData.price_usd)
        const credits = Number(packageData.credits)
        if (!isFinite(price) || !isFinite(credits) || price <= 0 || credits <= 0)
            return 0
        const perCredit = price / credits
        if (!isFinite(perCredit) || perCredit <= 0)
            return 0
        return Math.round((1 - perCredit / root.baselinePerCredit) * 100)
    }

    readonly property string currencyHint: root.billing.currency.length > 0
            ? qsTr("PACKAGE PRICES ARE SHOWN IN USD AND CHARGED IN %1.").arg(root.billing.currency) : ""

    objectName: "billingPackageSelector"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("CREDIT PACKAGES AND PAYMENT PROVIDER")

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingLg

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingMd

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacing2xs

                Text {
                    Layout.fillWidth: true
                    text: qsTr("ADD CREDITS")
                    color: Colors.foreground
                    font: Theme.fontTitle
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                Text {
                    Layout.fillWidth: true
                    text: String(root.billing.selectedProvider).toLowerCase() === "flutterwave"
                            ? qsTr("CARD DETAILS ARE ENTERED HERE AND ENCRYPTED BY OUR PAYMENT SERVER; THE CHARGE IS COMPLETED BY FLUTTERWAVE.")
                            : qsTr("PACKAGES AND PAYMENT METHODS ARE SUPPLIED BY THE BILLING SERVICE. PAYMENT DETAILS ARE COMPLETED WITH THE SELECTED PROVIDER, NEVER IN THIS APP.")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }
            }

            SecondaryButton {
                objectName: "billingRefreshPackagesButton"
                text: qsTr("RELOAD")
                busy: root.billing.packagesLoading
                onClicked: root.billing.refreshPackages()
            }
        }

        BusyIndicator {
            Layout.alignment: Qt.AlignHCenter
            visible: root.billing.packagesLoading && !root.billing.packagesLoaded
            running: visible
            size: Metrics.iconXl
            strokeWidth: Metrics.borderWidthStrong
            text: qsTr("LOADING CREDIT PACKAGES")
        }

        ErrorState {
            Layout.fillWidth: true
            visible: root.billing.packagesError.length > 0
            framed: false
            title: qsTr("CREDIT PACKAGES COULD NOT BE LOADED")
            message: root.billing.packagesError
            retryBusy: root.billing.packagesLoading
            onRetry: root.billing.refreshPackages()
        }

        EmptyState {
            Layout.fillWidth: true
            visible: root.billing.packagesLoaded && root.billing.packages.length === 0
            framed: false
            title: qsTr("NO CREDIT PACKAGES ARE AVAILABLE")
            body: qsTr("THE BILLING SERVICE DID NOT RETURN ANY PACKAGES. CUSTOM CHECKOUT IS UNAVAILABLE, SO NO PURCHASE CAN BE STARTED.")
            actionText: qsTr("CHECK AGAIN")
            actionBusy: root.billing.packagesLoading
            onAction: root.billing.refreshPackages()
        }

        GridLayout {
            Layout.fillWidth: true
            visible: root.billing.packagesLoaded && root.billing.packages.length > 0
            columns: root.packageColumns
            columnSpacing: Metrics.spacingMd
            rowSpacing: Metrics.spacingMd

            Repeater {
                model: root.billing.packages

                delegate: PackageCard {
                    required property var modelData
                    required property int index

                    Layout.fillWidth: true
                    Layout.columnSpan: 1
                    packageData: modelData
                    savingsPercent: root.savingsPercentFor(modelData)
                    selected: !root.billing.customSelected && root.billing.selectedPackageKey === packageKey
                    enabled: !root.billing.paymentPending && !root.billing.orderBusy
                    onPackageChosen: function(packageKey) {
                        root.selectPackage(packageKey)
                    }
                }
            }

            PackageCard {
                Layout.fillWidth: true
                Layout.columnSpan: 1
                customPack: true
                customAmountUsd: root.billing.customAmountUsd
                customUnavailableReason: root.billing.customUnavailableReason
                selected: root.billing.customSelected
                enabled: !root.billing.paymentPending && !root.billing.orderBusy
                onPackageChosen: function(packageKey) {
                    root.selectPackage(packageKey)
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            visible: root.billing.packagesLoaded && root.billing.customSelected
            spacing: Metrics.spacingSm

            Text {
                text: qsTr("CUSTOM AMOUNT IN USD")
                color: Colors.foreground
                font: Theme.fontLabel
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            TextField {
                id: customAmountField

                objectName: "billingCustomAmountField"
                Layout.fillWidth: true
                Layout.maximumWidth: Metrics.contentWidthNarrow
                text: root.billing.customAmountUsd > 0 ? String(root.billing.customAmountUsd) : ""
                placeholderText: qsTr("%1 TO %2").arg(root.billing.customMinUsd).arg(root.billing.customMaxUsd)
                accessibleName: qsTr("CUSTOM PURCHASE AMOUNT IN US DOLLARS")
                accessibleDescription: root.billing.customAmountHint
                inputMethodHints: Qt.ImhFormattedNumbersOnly
                maximumLength: String(root.billing.customMaxUsd).length + 1
                validator: IntValidator {
                    bottom: 0
                    top: root.billing.customMaxUsd
                }
                onTextEdited: root.billing.setCustomAmountText(text)
            }

            Text {
                Layout.fillWidth: true
                text: root.billing.customAmountError.length > 0 ? root.billing.customAmountError : root.billing.customAmountHint
                color: root.billing.customAmountError.length > 0 ? Colors.destructive : Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Text {
                Layout.fillWidth: true
                visible: !root.billing.customPurchaseSupported
                text: root.billing.customUnavailableReason
                color: Colors.warning
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Metrics.dividerHeight
            color: Colors.divider
            visible: root.billing.packagesLoaded
            Accessible.ignored: true
        }

        ColumnLayout {
            Layout.fillWidth: true
            visible: root.billing.packagesLoaded
            spacing: Metrics.spacingSm

            Text {
                text: qsTr("PAYMENT PROVIDER")
                color: Colors.foreground
                font: Theme.fontLabel
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Text {
                Layout.fillWidth: true
                visible: root.currencyHint.length > 0
                text: root.currencyHint
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            GridLayout {
                Layout.fillWidth: true
                visible: root.billing.providers.length > 0
                columns: root.providerColumns
                columnSpacing: Metrics.spacingMd
                rowSpacing: Metrics.spacingMd
                objectName: "billingProviderSelector"
                Accessible.role: Accessible.PageTabList
                Accessible.name: qsTr("AVAILABLE PAYMENT PROVIDERS")

                Repeater {
                    model: root.providerOptions()

                    delegate: PaymentMethodCard {
                        required property var modelData
                        required property int index

                        Layout.fillWidth: true
                        Layout.columnSpan: 1
                        objectName: "billingProvider_" + modelData.value
                        providerValue: modelData.value
                        providerName: modelData.label
                        providerTagline: root.providerTagline(modelData.value)
                        providerChips: root.providerChips(modelData.value)
                        providerNote: root.providerNote(modelData.value)
                        selected: root.billing.selectedProvider === modelData.value
                        enabled: !root.billing.paymentPending && !root.billing.orderBusy
                        onClicked: root.billing.setSelectedProvider(modelData.value)
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.billing.providers.length === 0
                text: qsTr("NO PAYMENT PROVIDER IS CURRENTLY AVAILABLE. CHECKOUT REMAINS DISABLED.")
                color: Colors.warning
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }
        }

        // Flutterwave v4 has no hosted checkout: the card fields are collected
        // here and posted over TLS when the order is created; the backend
        // encrypts them AES-256-GCM server-side (the merchant key never ships
        // to this device). Only rendered for the rail that needs it, and only
        // once packages proved the provider exists.
        FlutterwaveCardForm {
            id: flutterwaveCardForm
            Layout.fillWidth: true
            Layout.topMargin: Metrics.spacingSm
            visible: root.billing.packagesLoaded && String(root.billing.selectedProvider).toLowerCase() === "flutterwave"
                    && !root.billing.paymentPending && !root.billing.orderBusy
        }

        ColumnLayout {
            Layout.fillWidth: true
            visible: root.billing.packagesLoaded
            spacing: Metrics.spacingSm

            PrimaryButton {
                objectName: "billingCheckoutButton"
                Layout.fillWidth: true
                text: root.billing.customSelected ? qsTr("CUSTOM CHECKOUT UNAVAILABLE")
                        : root.billing.paymentPending ? qsTr("PAYMENT IN PROGRESS") : qsTr("CONTINUE TO PAYMENT")
                enabled: root.billing.canCheckout
                busy: root.billing.orderStateName === "creating"
                accessibleDescription: root.billing.canCheckout
                        ? qsTr("CREATE AN ORDER WITH THE SELECTED SERVER-PROVIDED PACKAGE AND PAYMENT PROVIDER")
                        : root.checkoutHint
                onClicked: {
                    if (String(root.billing.selectedProvider).toLowerCase() === "flutterwave") {
                        // Validate the card FIRST; a validation failure leaves
                        // the form's inline error visible and creates NO order.
                        // The backend encrypts the plaintext fields server-side.
                        var card = flutterwaveCardForm.tryCard()
                        if (!card || Object.keys(card).length === 0)
                            return
                        root.checkoutRequested(card)
                    } else {
                        root.checkoutRequested({})
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.checkoutHint.length > 0 && !root.billing.canCheckout
                text: root.checkoutHint
                color: root.billing.customSelected || root.billing.providers.length === 0 ? Colors.warning : Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }
        }
    }
}
