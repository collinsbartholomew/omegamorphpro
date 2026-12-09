pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Card {
    id: root

    property var billing: Billing
    property var app: App
    property string checkoutError: ""
    readonly property string stateName: String(root.billing.orderStateName || "idle")
    readonly property bool terminalState: stateName === "provisioned" || stateName === "cancelled"
            || stateName === "failed" || stateName === "expired" || stateName === "refunded"
    readonly property bool successState: stateName === "provisioned"
    readonly property bool checkoutActionAvailable: root.billing.authorizationUrl.length > 0
            && root.billing.paymentPending && (stateName === "pending" || stateName === "returning" || stateName === "error")
    readonly property string orderStatus: String(root.billing.orderStatus || "").toLowerCase()
    // The billing service only accepts a cancellation while the order is still
    // pending. An order that is still being created, or one the provider has
    // already settled as paid, cannot be cancelled, so the action is hidden
    // instead of offering a request the service rejects.
    readonly property bool providerSettled: ["paid", "provisioning", "provisioned"].indexOf(root.orderStatus) >= 0
    readonly property bool cancelActionAvailable: root.orderStatus !== "creating" && !root.providerSettled
    readonly property bool hasPaymentNotice: root.billing.paymentPending || root.stateName !== "idle" || root.billing.hasPaymentError || root.checkoutError.length > 0
    readonly property string titleText: {
        switch (stateName) {
        case "creating": return qsTr("Creating payment order")
        case "pending": return qsTr("Payment pending")
        case "returning": return qsTr("Payment return received")
        case "verifying": return qsTr("Verifying payment")
        case "paid": return qsTr("Payment received")
        case "provisioning": return qsTr("Adding credits")
        case "provisioned": return qsTr("Payment complete")
        case "cancelling": return qsTr("Cancelling payment")
        case "cancelled": return qsTr("Payment cancelled")
        case "failed": return qsTr("Payment failed")
        case "expired": return qsTr("Payment expired")
        case "refunded": return qsTr("Payment refunded")
        case "error": return qsTr("Payment needs attention")
        default: return qsTr("Payment update")
        }
    }
    readonly property string bodyText: {
        if (stateName === "creating")
            return qsTr("The billing service is creating your order. No browser checkout has been opened yet.")
        if (stateName === "pending" && root.billing.authorizationUrl.length > 0)
            return qsTr("Complete the payment in your system browser. The app will check the order with the billing service; your balance changes only after the server provisions the credits.")
        if (stateName === "pending" && root.billing.payAddress.length > 0)
            return qsTr("Send the exact provider amount using the payment details below. The app checks the billing service for confirmation and provisioning.")
        if (stateName === "pending")
            return qsTr("The order is pending. Use Verify payment after the provider confirms it, or check the current status with the billing service.")
        if (stateName === "returning")
            return qsTr("A native payment return was received. The app is checking the server before treating the order as paid or changing your balance.")
        if (stateName === "verifying")
            return qsTr("The billing service is verifying the provider reference. Keep this order pending until the server returns a final state.")
        if (stateName === "paid")
            return qsTr("The provider reports that payment was received. The billing service has not finished provisioning the credits yet.")
        if (stateName === "provisioning")
            return qsTr("Payment is confirmed and the billing service is adding the order credits. Status checks continue until provisioning finishes.")
        if (stateName === "provisioned")
            return qsTr("The billing service confirmed this order and provisioned its credits. Your balance and transaction history are refreshed from the server automatically.")
        if (stateName === "cancelling")
            return qsTr("The billing service is processing the cancellation request for this pending order.")
        if (stateName === "cancelled")
            return qsTr("The billing service marked this order as cancelled. Automatic status checks have stopped.")
        if (stateName === "failed" || stateName === "expired" || stateName === "refunded")
            return qsTr("The billing service marked this order as %1. Automatic status checks have stopped.").arg(stateName)
        if (stateName === "error")
            return root.billing.paymentPending
                    ? qsTr("The last payment request failed. The order remains pending; verify it or check its status before starting another order.")
                    : qsTr("The payment request did not complete. Review the error below before trying again.")
        return qsTr("Payment state is supplied by the billing service.")
    }
    readonly property string statusTone: successState ? "success"
            : stateName === "failed" || stateName === "expired" || stateName === "error" ? "failed"
            : stateName === "cancelled" || stateName === "refunded" ? "idle" : "pending"
    readonly property string pollingText: {
        if (root.billing.pollInFlight)
            return qsTr("Checking payment status with the billing service.")
        if (root.billing.pollExhausted)
            return qsTr("Automatic checks stopped after %1 attempts. Verify the payment or start another status check.").arg(root.billing.pollCount)
        if (root.billing.polling && root.billing.nextPollDelayMs > 0)
            return qsTr("Automatic status checks are enabled. Checks made: %1 of %2. Next delay: %3 seconds.")
                    .arg(root.billing.pollCount).arg(root.billing.maxPollAttempts).arg(Math.ceil(root.billing.nextPollDelayMs / 1000))
        if (root.billing.polling)
            return qsTr("Automatic status checks are enabled. Checks made: %1 of %2.")
                    .arg(root.billing.pollCount).arg(root.billing.maxPollAttempts)
        if (root.billing.paymentPending && !root.billing.orderBusy)
            return qsTr("Automatic status checks are paused. Verification and manual status checks remain available.")
        return ""
    }

    signal openCheckoutRequested()
    signal verifyRequested()
    signal pollRequested()
    signal cancelRequested()
    signal retryRequested()
    signal dismissRequested()

    function formatPayAmount(value) {
        const numeric = Number(value)
        if (!isFinite(numeric))
            return String(value)
        return numeric.toLocaleString(Qt.locale(), "f", 8)
    }

    objectName: "billingPaymentStatus"
    visible: root.hasPaymentNotice
    contentPadding: Metrics.cardPadding
    implicitHeight: visible ? layout.implicitHeight + 2 * contentPadding : 0
    Accessible.name: root.titleText
    Accessible.description: root.bodyText

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingMd

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingMd

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacing2xs

                Text {
                    Layout.fillWidth: true
                    text: root.titleText
                    color: root.successState ? Colors.success : Colors.foreground
                    font: Theme.fontTitle
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                Text {
                    Layout.fillWidth: true
                    visible: root.billing.currentOrderId.length > 0
                    text: qsTr("Order %1").arg(root.billing.currentOrderId)
                    color: Colors.mutedForeground
                    font: Theme.fontMonoSmall
                    elide: Text.ElideMiddle
                    textFormat: Text.PlainText
                    Accessible.name: qsTr("Payment order identifier %1").arg(root.billing.currentOrderId)
                }
            }

            StatusPill {
                status: root.statusTone
                text: root.billing.orderStatus.length > 0 ? root.billing.orderStatus : root.stateName
                maxWidth: Metrics.contentWidthNarrow / 2
            }
        }

        Text {
            Layout.fillWidth: true
            text: root.bodyText
            color: Colors.mutedForeground
            font: Theme.fontBody
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: root.billing.pendingDeepLink && root.billing.paymentPending
            text: qsTr("Return state: the native app supplied this order to BillingModel. A return link alone never marks a payment as successful.")
            color: Colors.info
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: root.billing.pendingOrderRestored && root.billing.paymentPending
            text: qsTr("This pending order was restored from this device. Verify its current server state before paying again.")
            color: Colors.warning
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: root.pollingText.length > 0
            text: root.pollingText
            color: root.billing.pollExhausted ? Colors.warning : Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        BusyIndicator {
            Layout.fillWidth: true
            visible: root.billing.orderBusy
            running: visible
            size: Metrics.iconMd
            strokeWidth: Metrics.borderWidthStrong
            text: root.stateName === "creating" ? qsTr("Creating order")
                    : root.stateName === "verifying" ? qsTr("Verifying payment")
                    : root.stateName === "cancelling" ? qsTr("Cancelling order") : qsTr("Checking payment status")
        }

        ColumnLayout {
            Layout.fillWidth: true
            visible: root.billing.payAddress.length > 0 && root.billing.paymentPending
            spacing: Metrics.spacingSm

            Text {
                text: qsTr("Provider payment details")
                color: Colors.foreground
                font: Theme.fontLabel
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingXl

                ColumnLayout {
                    visible: root.billing.payAmount > 0
                    spacing: Metrics.spacing2xs

                    Text {
                        text: qsTr("Amount")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        text: root.formatPayAmount(root.billing.payAmount)
                        color: Colors.foreground
                        font: Theme.fontMono
                        textFormat: Text.PlainText
                        Accessible.name: qsTr("Payment amount %1").arg(text)
                    }
                }

                ColumnLayout {
                    visible: root.billing.payCurrency.length > 0
                    spacing: Metrics.spacing2xs

                    Text {
                        text: qsTr("Currency")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        text: root.billing.payCurrency
                        color: Colors.foreground
                        font: Theme.fontMono
                        textFormat: Text.PlainText
                        Accessible.name: qsTr("Payment currency %1").arg(text)
                    }
                }

                ColumnLayout {
                    visible: root.billing.network.length > 0
                    spacing: Metrics.spacing2xs

                    Text {
                        text: qsTr("Network")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        text: root.billing.network
                        color: Colors.foreground
                        font: Theme.fontMono
                        textFormat: Text.PlainText
                        Accessible.name: qsTr("Payment network %1").arg(text)
                    }
                }

                Item {
                    Layout.fillWidth: true
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.billing.cryptoStatus.length > 0
                text: qsTr("Provider status: %1").arg(root.billing.cryptoStatus)
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                TextField {
                    id: payAddressField

                    objectName: "billingPaymentAddress"
                    Layout.fillWidth: true
                    text: root.billing.payAddress
                    readOnly: true
                    font: Theme.fontMonoSmall
                    accessibleName: qsTr("Provider payment address")
                    accessibleDescription: qsTr("Read-only payment destination supplied by the billing service")
                }

                SecondaryButton {
                    objectName: "billingCopyPaymentAddressButton"
                    text: qsTr("Copy")
                    onClicked: {
                        payAddressField.forceActiveFocus()
                        payAddressField.selectAll()
                        payAddressField.copy()
                        payAddressField.deselect()
                        root.app.notify(qsTr("Payment address copied."), "info")
                    }
                }
            }
        }

        ErrorState {
            Layout.fillWidth: true
            visible: root.billing.hasPaymentError
            framed: false
            title: qsTr("Payment service error")
            message: root.billing.paymentError.length > 0 ? root.billing.paymentError : qsTr("The billing service rejected the request.")
            showRetry: root.billing.paymentErrorRetryable
            retryBusy: root.billing.orderBusy
            onRetry: root.retryRequested()
        }

        Text {
            Layout.fillWidth: true
            visible: root.billing.paymentErrorCode.length > 0 || root.billing.paymentErrorStatus > 0
                    || root.billing.paymentErrorOperationId > 0
            text: qsTr("Error code %1%2%3").arg(root.billing.paymentErrorCode.length > 0 ? root.billing.paymentErrorCode : qsTr("unknown"))
                    .arg(root.billing.paymentErrorStatus > 0 ? qsTr(" · HTTP %1").arg(root.billing.paymentErrorStatus) : "")
                    .arg(root.billing.paymentErrorOperationId > 0 ? qsTr(" · Operation %1").arg(root.billing.paymentErrorOperationId) : "")
            color: Colors.mutedForeground
            font: Theme.fontMonoSmall
            wrapMode: Text.WrapAnywhere
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        ErrorState {
            Layout.fillWidth: true
            visible: root.checkoutError.length > 0
            framed: false
            title: qsTr("Browser checkout unavailable")
            message: root.checkoutError
            showRetry: false
        }

        Text {
            Layout.fillWidth: true
            visible: root.billing.paymentPending && root.providerSettled
            text: qsTr("The billing service has already received this payment. Cancellation is no longer available; verification continues automatically.")
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Flow {
            Layout.fillWidth: true
            spacing: Metrics.spacingSm

            PrimaryButton {
                objectName: "billingOpenCheckoutButton"
                visible: root.checkoutActionAvailable
                text: qsTr("Open secure checkout")
                onClicked: root.openCheckoutRequested()
            }

            SecondaryButton {
                objectName: "billingVerifyOrderButton"
                visible: root.billing.paymentPending
                text: qsTr("Verify payment")
                enabled: root.billing.canVerify && !root.billing.pollInFlight
                busy: root.stateName === "verifying"
                onClicked: root.verifyRequested()
            }

            SecondaryButton {
                objectName: "billingPollOrderButton"
                visible: root.billing.paymentPending
                text: root.billing.pollExhausted ? qsTr("Restart status checks") : qsTr("Check status now")
                enabled: !root.billing.orderBusy
                busy: root.billing.pollInFlight
                onClicked: root.pollRequested()
            }

            GhostButton {
                objectName: "billingCancelOrderButton"
                visible: root.billing.paymentPending && root.cancelActionAvailable
                text: qsTr("Cancel order")
                enabled: root.billing.canCancel && !root.billing.orderBusy
                busy: root.stateName === "cancelling"
                accessibleDescription: qsTr("Ask the billing service to cancel this pending order")
                onClicked: root.cancelRequested()
            }

            SecondaryButton {
                objectName: "billingDismissOrderButton"
                visible: root.terminalState || (!root.billing.paymentPending && (root.billing.hasPaymentError || root.checkoutError.length > 0))
                text: root.successState ? qsTr("Done") : qsTr("Dismiss")
                onClicked: root.dismissRequested()
            }
        }
    }
}
