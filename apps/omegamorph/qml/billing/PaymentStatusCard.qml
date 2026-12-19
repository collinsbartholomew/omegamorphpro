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
        case "creating": return qsTr("CREATING PAYMENT ORDER")
        case "pending": return qsTr("PAYMENT PENDING")
        case "returning": return qsTr("PAYMENT RETURN RECEIVED")
        case "verifying": return qsTr("VERIFYING PAYMENT")
        case "paid": return qsTr("PAYMENT RECEIVED")
        case "provisioning": return qsTr("ADDING CREDITS")
        case "provisioned": return qsTr("PAYMENT COMPLETE")
        case "cancelling": return qsTr("CANCELLING PAYMENT")
        case "cancelled": return qsTr("PAYMENT CANCELLED")
        case "failed": return qsTr("PAYMENT FAILED")
        case "expired": return qsTr("PAYMENT EXPIRED")
        case "refunded": return qsTr("PAYMENT REFUNDED")
        case "error": return qsTr("PAYMENT NEEDS ATTENTION")
        default: return qsTr("PAYMENT UPDATE")
        }
    }
    readonly property string bodyText: {
        if (stateName === "creating")
            return qsTr("THE BILLING SERVICE IS CREATING YOUR ORDER. NO BROWSER CHECKOUT HAS BEEN OPENED YET.")
        if (stateName === "pending" && root.billing.authorizationUrl.length > 0)
            return qsTr("COMPLETE THE PAYMENT IN YOUR SYSTEM BROWSER. THE APP WILL CHECK THE ORDER WITH THE BILLING SERVICE; YOUR BALANCE CHANGES ONLY AFTER THE SERVER PROVISIONS THE CREDITS.")
        if (stateName === "pending" && root.billing.payAddress.length > 0)
            return qsTr("SEND THE EXACT PROVIDER AMOUNT USING THE PAYMENT DETAILS BELOW. THE APP CHECKS THE BILLING SERVICE FOR CONFIRMATION AND PROVISIONING.")
        if (stateName === "pending")
            return qsTr("THE ORDER IS PENDING. USE VERIFY PAYMENT AFTER THE PROVIDER CONFIRMS IT, OR CHECK THE CURRENT STATUS WITH THE BILLING SERVICE.")
        if (stateName === "returning")
            return qsTr("A NATIVE PAYMENT RETURN WAS RECEIVED. THE APP IS CHECKING THE SERVER BEFORE TREATING THE ORDER AS PAID OR CHANGING YOUR BALANCE.")
        if (stateName === "verifying")
            return qsTr("THE BILLING SERVICE IS VERIFYING THE PROVIDER REFERENCE. KEEP THIS ORDER PENDING UNTIL THE SERVER RETURNS A FINAL STATE.")
        if (stateName === "paid")
            return qsTr("THE PROVIDER REPORTS THAT PAYMENT WAS RECEIVED. THE BILLING SERVICE HAS NOT FINISHED PROVISIONING THE CREDITS YET.")
        if (stateName === "provisioning")
            return qsTr("PAYMENT IS CONFIRMED AND THE BILLING SERVICE IS ADDING THE ORDER CREDITS. STATUS CHECKS CONTINUE UNTIL PROVISIONING FINISHES.")
        if (stateName === "provisioned")
            return qsTr("THE BILLING SERVICE CONFIRMED THIS ORDER AND PROVISIONED ITS CREDITS. YOUR BALANCE AND TRANSACTION HISTORY ARE REFRESHED FROM THE SERVER AUTOMATICALLY.")
        if (stateName === "cancelling")
            return qsTr("THE BILLING SERVICE IS PROCESSING THE CANCELLATION REQUEST FOR THIS PENDING ORDER.")
        if (stateName === "cancelled")
            return qsTr("THE BILLING SERVICE MARKED THIS ORDER AS CANCELLED. AUTOMATIC STATUS CHECKS HAVE STOPPED.")
        if (stateName === "failed" || stateName === "expired" || stateName === "refunded")
            return qsTr("THE BILLING SERVICE MARKED THIS ORDER AS %1. AUTOMATIC STATUS CHECKS HAVE STOPPED.").arg(stateName)
        if (stateName === "error")
            return root.billing.paymentPending
                    ? qsTr("THE LAST PAYMENT REQUEST FAILED. THE ORDER REMAINS PENDING; VERIFY IT OR CHECK ITS STATUS BEFORE STARTING ANOTHER ORDER.")
                    : qsTr("THE PAYMENT REQUEST DID NOT COMPLETE. REVIEW THE ERROR BELOW BEFORE TRYING AGAIN.")
        return qsTr("PAYMENT STATE IS SUPPLIED BY THE BILLING SERVICE.")
    }
    readonly property string statusTone: successState ? "success"
            : stateName === "failed" || stateName === "expired" || stateName === "error" ? "failed"
            : stateName === "cancelled" || stateName === "refunded" ? "idle" : "pending"
    readonly property string pollingText: {
        if (root.billing.pollInFlight)
            return qsTr("CHECKING PAYMENT STATUS WITH THE BILLING SERVICE.")
        if (root.billing.pollExhausted)
            return qsTr("AUTOMATIC CHECKS STOPPED AFTER %1 ATTEMPTS. VERIFY THE PAYMENT OR START ANOTHER STATUS CHECK.").arg(root.billing.pollCount)
        if (root.billing.polling && root.billing.nextPollDelayMs > 0)
            return qsTr("AUTOMATIC STATUS CHECKS ARE ENABLED. CHECKS MADE: %1 OF %2. NEXT DELAY: %3 SECONDS.")
                    .arg(root.billing.pollCount).arg(root.billing.maxPollAttempts).arg(Math.ceil(root.billing.nextPollDelayMs / 1000))
        if (root.billing.polling)
            return qsTr("AUTOMATIC STATUS CHECKS ARE ENABLED. CHECKS MADE: %1 OF %2.")
                    .arg(root.billing.pollCount).arg(root.billing.maxPollAttempts)
        if (root.billing.paymentPending && !root.billing.orderBusy)
            return qsTr("AUTOMATIC STATUS CHECKS ARE PAUSED. VERIFICATION AND MANUAL STATUS CHECKS REMAIN AVAILABLE.")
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
                    text: qsTr("ORDER %1").arg(root.billing.currentOrderId)
                    color: Colors.mutedForeground
                    font: Theme.fontMonoSmall
                    elide: Text.ElideMiddle
                    textFormat: Text.PlainText
                    Accessible.name: qsTr("PAYMENT ORDER IDENTIFIER %1").arg(root.billing.currentOrderId)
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
            text: qsTr("RETURN STATE: THE NATIVE APP SUPPLIED THIS ORDER TO BILLINGMODEL. A RETURN LINK ALONE NEVER MARKS A PAYMENT AS SUCCESSFUL.")
            color: Colors.info
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Text {
            Layout.fillWidth: true
            visible: root.billing.pendingOrderRestored && root.billing.paymentPending
            text: qsTr("THIS PENDING ORDER WAS RESTORED FROM THIS DEVICE. VERIFY ITS CURRENT SERVER STATE BEFORE PAYING AGAIN.")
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
            text: root.stateName === "creating" ? qsTr("CREATING ORDER")
                    : root.stateName === "verifying" ? qsTr("VERIFYING PAYMENT")
                    : root.stateName === "cancelling" ? qsTr("CANCELLING ORDER") : qsTr("CHECKING PAYMENT STATUS")
        }

        ColumnLayout {
            Layout.fillWidth: true
            visible: root.billing.payAddress.length > 0 && root.billing.paymentPending
            spacing: Metrics.spacingSm

            Text {
                text: qsTr("PROVIDER PAYMENT DETAILS")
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
                        text: qsTr("AMOUNT")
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
                        Accessible.name: qsTr("PAYMENT AMOUNT %1").arg(text)
                    }
                }

                ColumnLayout {
                    visible: root.billing.payCurrency.length > 0
                    spacing: Metrics.spacing2xs

                    Text {
                        text: qsTr("CURRENCY")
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
                        Accessible.name: qsTr("PAYMENT CURRENCY %1").arg(text)
                    }
                }

                ColumnLayout {
                    visible: root.billing.network.length > 0
                    spacing: Metrics.spacing2xs

                    Text {
                        text: qsTr("NETWORK")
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
                        Accessible.name: qsTr("PAYMENT NETWORK %1").arg(text)
                    }
                }

                Item {
                    Layout.fillWidth: true
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.billing.cryptoStatus.length > 0
                text: qsTr("PROVIDER STATUS: %1").arg(root.billing.cryptoStatus)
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
                    accessibleName: qsTr("PROVIDER PAYMENT ADDRESS")
                    accessibleDescription: qsTr("READ-ONLY PAYMENT DESTINATION SUPPLIED BY THE BILLING SERVICE")
                }

                SecondaryButton {
                    objectName: "billingCopyPaymentAddressButton"
                    text: qsTr("COPY")
                    onClicked: {
                        payAddressField.forceActiveFocus()
                        payAddressField.selectAll()
                        payAddressField.copy()
                        payAddressField.deselect()
                        root.app.notify(qsTr("PAYMENT ADDRESS COPIED."), "info")
                    }
                }
            }
        }

        ErrorState {
            Layout.fillWidth: true
            visible: root.billing.hasPaymentError
            framed: false
            title: qsTr("PAYMENT SERVICE ERROR")
            message: root.billing.paymentError.length > 0 ? root.billing.paymentError : qsTr("THE BILLING SERVICE REJECTED THE REQUEST.")
            showRetry: root.billing.paymentErrorRetryable
            retryBusy: root.billing.orderBusy
            onRetry: root.retryRequested()
        }

        Text {
            Layout.fillWidth: true
            visible: root.billing.paymentErrorCode.length > 0 || root.billing.paymentErrorStatus > 0
                    || root.billing.paymentErrorOperationId > 0
            text: qsTr("ERROR CODE %1%2%3").arg(root.billing.paymentErrorCode.length > 0 ? root.billing.paymentErrorCode : qsTr("UNKNOWN"))
                    .arg(root.billing.paymentErrorStatus > 0 ? qsTr(" · HTTP %1").arg(root.billing.paymentErrorStatus) : "")
                    .arg(root.billing.paymentErrorOperationId > 0 ? qsTr(" · OPERATION %1").arg(root.billing.paymentErrorOperationId) : "")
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
            title: qsTr("BROWSER CHECKOUT UNAVAILABLE")
            message: root.checkoutError
            showRetry: false
        }

        Text {
            Layout.fillWidth: true
            visible: root.billing.paymentPending && root.providerSettled
            text: qsTr("THE BILLING SERVICE HAS ALREADY RECEIVED THIS PAYMENT. CANCELLATION IS NO LONGER AVAILABLE; VERIFICATION CONTINUES AUTOMATICALLY.")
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
                text: qsTr("OPEN SECURE CHECKOUT")
                onClicked: root.openCheckoutRequested()
            }

            SecondaryButton {
                objectName: "billingVerifyOrderButton"
                visible: root.billing.paymentPending
                text: qsTr("VERIFY PAYMENT")
                enabled: root.billing.canVerify && !root.billing.pollInFlight
                busy: root.stateName === "verifying"
                onClicked: root.verifyRequested()
            }

            SecondaryButton {
                objectName: "billingPollOrderButton"
                visible: root.billing.paymentPending
                text: root.billing.pollExhausted ? qsTr("RESTART STATUS CHECKS") : qsTr("CHECK STATUS NOW")
                enabled: !root.billing.orderBusy
                busy: root.billing.pollInFlight
                onClicked: root.pollRequested()
            }

            GhostButton {
                objectName: "billingCancelOrderButton"
                visible: root.billing.paymentPending && root.cancelActionAvailable
                text: qsTr("CANCEL ORDER")
                enabled: root.billing.canCancel && !root.billing.orderBusy
                busy: root.stateName === "cancelling"
                accessibleDescription: qsTr("ASK THE BILLING SERVICE TO CANCEL THIS PENDING ORDER")
                onClicked: root.cancelRequested()
            }

            SecondaryButton {
                objectName: "billingDismissOrderButton"
                visible: root.terminalState || (!root.billing.paymentPending && (root.billing.hasPaymentError || root.checkoutError.length > 0))
                text: root.successState ? qsTr("DONE") : qsTr("DISMISS")
                onClicked: root.dismissRequested()
            }
        }
    }
}
