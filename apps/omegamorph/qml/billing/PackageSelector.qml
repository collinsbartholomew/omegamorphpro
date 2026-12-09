pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Card {
    id: root

    property var billing: Billing
    readonly property int packageColumns: width < Metrics.mobileBreakpoint ? 1 : width < Metrics.tabletBreakpoint ? 2 : 3
    readonly property string checkoutHint: root.billing.checkoutUnavailableReason.length > 0
            ? root.billing.checkoutUnavailableReason
            : !root.billing.canCheckout && root.billing.orderBusy ? qsTr("A payment request is in progress.") : ""
    signal checkoutRequested()

    function providerLabel(provider) {
        switch (String(provider).toLowerCase()) {
        case "paystack":
            return qsTr("Paystack")
        case "nowpayments":
            return qsTr("Crypto")
        case "flutterwave":
            return qsTr("Flutterwave")
        case "manual":
            return qsTr("Manual verification")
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
            ? qsTr("Package prices are shown in USD and charged in %1.").arg(root.billing.currency) : ""

    objectName: "billingPackageSelector"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("Credit packages and payment provider")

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
                    text: qsTr("Add credits")
                    color: Colors.foreground
                    font: Theme.fontTitle
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Packages and payment methods are supplied by the billing service. Payment details are completed with the selected provider, never in this app.")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }
            }

            SecondaryButton {
                objectName: "billingRefreshPackagesButton"
                text: qsTr("Reload")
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
            text: qsTr("Loading credit packages")
        }

        ErrorState {
            Layout.fillWidth: true
            visible: root.billing.packagesError.length > 0
            framed: false
            title: qsTr("Credit packages could not be loaded")
            message: root.billing.packagesError
            retryBusy: root.billing.packagesLoading
            onRetry: root.billing.refreshPackages()
        }

        EmptyState {
            Layout.fillWidth: true
            visible: root.billing.packagesLoaded && root.billing.packages.length === 0
            framed: false
            title: qsTr("No credit packages are available")
            body: qsTr("The billing service did not return any packages. Custom checkout is unavailable, so no purchase can be started.")
            actionText: qsTr("Check again")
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
                text: qsTr("Custom amount in USD")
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
                placeholderText: qsTr("%1 to %2").arg(root.billing.customMinUsd).arg(root.billing.customMaxUsd)
                accessibleName: qsTr("Custom purchase amount in US dollars")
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
                text: qsTr("Payment provider")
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

            Flow {
                Layout.fillWidth: true
                visible: root.billing.providers.length > 0
                spacing: Metrics.spacingSm
                objectName: "billingProviderSelector"
                Accessible.role: Accessible.PageTabList
                Accessible.name: qsTr("Available payment providers")

                Repeater {
                    model: root.providerOptions()

                    delegate: SecondaryButton {
                        required property var modelData
                        required property int index

                        objectName: "billingProvider_" + modelData.value
                        text: modelData.label
                        compact: true
                        selected: root.billing.selectedProvider === modelData.value
                        enabled: !root.billing.paymentPending && !root.billing.orderBusy
                        accessibleName: qsTr("Pay with %1").arg(modelData.label)
                        Accessible.role: Accessible.RadioButton
                        Accessible.checked: selected
                        onClicked: root.billing.setSelectedProvider(modelData.value)
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.billing.providers.length === 0
                text: qsTr("No payment provider is currently available. Checkout remains disabled.")
                color: Colors.warning
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            visible: root.billing.packagesLoaded
            spacing: Metrics.spacingSm

            PrimaryButton {
                objectName: "billingCheckoutButton"
                Layout.fillWidth: true
                text: root.billing.customSelected ? qsTr("Custom checkout unavailable")
                        : root.billing.paymentPending ? qsTr("Payment in progress") : qsTr("Continue to payment")
                enabled: root.billing.canCheckout
                busy: root.billing.orderStateName === "creating"
                accessibleDescription: root.billing.canCheckout
                        ? qsTr("Create an order with the selected server-provided package and payment provider")
                        : root.checkoutHint
                onClicked: root.checkoutRequested()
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
