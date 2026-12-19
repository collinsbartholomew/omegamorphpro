pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../billing"

Item {
    id: root

    property var billingModel: Billing
    property var appController: App
    property var platform: Platform
    property bool autoRefresh: true
    property string checkoutError: ""
    property string lastCheckoutOrderId: ""
    property alias balanceCard: balanceCard
    property alias packageSelector: packageSelector
    property alias paymentStatusCard: paymentStatusCard
    property alias transactionHistory: transactionHistory
    property alias contractLimitsCard: contractLimitsCard
    property var addCreditsDialog: null
    property Item addCreditsReturnFocus: null
    property bool addCreditsFocusPending: false
    readonly property bool windowCompact: App.windowWidth < Metrics.mobileBreakpoint
    readonly property int pagePadding: windowCompact ? Metrics.pagePaddingMobile : App.windowWidth >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide : Metrics.pagePadding
    readonly property bool addCreditsActive: appController.activeDialog === "add-credits"
    readonly property bool checkoutActionAvailable: billingModel.paymentPending
            && (billingModel.orderStateName === "pending" || billingModel.orderStateName === "returning"
                || billingModel.orderStateName === "error")
    readonly property string addCreditsMessage: {
        const data = appController.dialogData
        return data && data.message !== undefined ? String(data.message) : ""
    }

    objectName: "billingPage"
    implicitWidth: Metrics.contentWidthWide
    implicitHeight: Metrics.windowHeight
    clip: true

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("BILLING")
    Accessible.description: qsTr("SERVER-PROVIDED CREDIT BALANCE, PACKAGES, PAYMENT ORDERS, AND TRANSACTION HISTORY")
    Accessible.focusable: false

    function focusPage() {
        pageHeading.forceActiveFocus(Qt.OtherFocusReason)
    }

    function refresh() {
        return billingModel.refreshAll()
    }

    function requestAddCredits() {
        addCreditsReturnFocus = root.Window.window ? root.Window.window.activeFocusItem : null
        addCreditsFocusPending = true
        appController.openDialog("add-credits", addCreditsMessage.length > 0 ? { "message": addCreditsMessage } : {})
    }

    function restoreAddCreditsFocus() {
        if (!addCreditsFocusPending)
            return
        const item = addCreditsReturnFocus
        addCreditsReturnFocus = null
        addCreditsFocusPending = false
        Qt.callLater(function() {
            if (!root.Window.window)
                return
            if (item && item.visible && item.enabled && item.Window.window)
                item.forceActiveFocus(Qt.OtherFocusReason)
            else if (headerAddCreditsButton.enabled)
                headerAddCreditsButton.forceActiveFocus(Qt.OtherFocusReason)
            else
                root.focusPage()
        })
    }

    function startCheckout(flutterwaveCard) {
        checkoutError = ""
        // Flutterwave v4 charges the card as the order is created (no hosted
        // checkout), so the card fields are required for that rail only; every
        // other provider ignores the empty map. The backend encrypts them
        // server-side.
        return billingModel.checkout(billingModel.selectedProvider, billingModel.currency, "",
                                     flutterwaveCard ? flutterwaveCard : ({}))
    }

    function ensureOrderPolling() {
        if (!billingModel.paymentPending || billingModel.pollExhausted)
            return false
        if (billingModel.polling)
            return true
        if (billingModel.orderBusy)
            return false
        return billingModel.startPolling()
    }

    function launchCheckout(manual) {
        if (!checkoutActionAvailable)
            return false
        const url = String(billingModel.authorizationUrl || "")
        if (url.length === 0) {
            if (manual)
                checkoutError = qsTr("THIS ORDER DOES NOT INCLUDE A BROWSER CHECKOUT LINK. USE THE PROVIDER PAYMENT DETAILS OR THE VERIFICATION CONTROLS INSTEAD.")
            return false
        }
        const orderId = String(billingModel.currentOrderId || "")
        if (!manual && orderId.length > 0 && lastCheckoutOrderId === orderId)
            return true
        const opened = platform.openExternal(url)
        if (!opened) {
            const platformError = String(platform.lastError || "")
            checkoutError = platformError.length > 0 ? platformError
                    : qsTr("THE SYSTEM BROWSER COULD NOT BE OPENED. THE ORDER IS STILL PENDING; USE THE PROVIDER DETAILS OR VERIFICATION CONTROLS, AND DO NOT CREATE A DUPLICATE ORDER.")
            return false
        }
        lastCheckoutOrderId = orderId
        checkoutError = ""
        appController.notify(qsTr("CHECKOUT OPENED IN YOUR SYSTEM BROWSER. RETURN HERE TO VERIFY OR CHECK THE PAYMENT STATUS."), "info")
        return true
    }

    function openExternalCheckout() {
        return launchCheckout(true)
    }

    function verifyOrder() {
        if (billingModel.pollInFlight)
            return false
        return billingModel.verifyOrder(billingModel.currentOrderId, billingModel.pendingProviderRef)
    }

    function pollOrder() {
        if (!billingModel.paymentPending || billingModel.orderBusy)
            return false
        if (billingModel.pollExhausted || !billingModel.polling)
            return billingModel.startPolling()
        return billingModel.pollNow()
    }

    function cancelOrder() {
        if (billingModel.orderBusy)
            return false
        return billingModel.cancelOrder(billingModel.currentOrderId)
    }

    function retryPaymentRequest() {
        if (billingModel.paymentPending)
            return verifyOrder()
        return startCheckout()
    }

    function dismissPaymentNotice() {
        checkoutError = ""
        if (!billingModel.paymentPending && billingModel.orderStateName !== "idle") {
            billingModel.clearCompletedOrder()
            lastCheckoutOrderId = ""
        } else {
            billingModel.clearPaymentError()
        }
    }

    function handlePaymentReturn(orderIdOrUrl, reference) {
        checkoutError = ""
        return billingModel.handlePaymentReturn(orderIdOrUrl, reference === undefined ? "" : reference)
    }

    Component.onCompleted: {
        if (autoRefresh)
            Qt.callLater(refresh)
        Qt.callLater(ensureOrderPolling)
    }

    Flickable {
        id: flickable

        anchors.fill: parent
        contentWidth: width
        contentHeight: contentColumn.y + contentColumn.implicitHeight + root.pagePadding
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("BILLING VERTICAL SCROLL BAR")
        }

        ColumnLayout {
            id: contentColumn

            x: Math.max(root.pagePadding, (flickable.width - width) / 2)
            y: root.pagePadding
            width: Math.max(0, Math.min(Metrics.contentWidthWide, flickable.width - 2 * root.pagePadding))
            spacing: Metrics.contentGap

            GridLayout {
                Layout.fillWidth: true
                columns: root.windowCompact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingMd

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacing2xs

                    Text {
                        id: pageHeading

                        Layout.fillWidth: true
                        activeFocusOnTab: false
                        text: qsTr("BILLING")
                        color: Colors.foreground
                        font: Theme.fontHeadline
                        wrapMode: Text.WordWrap
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                        Accessible.focusable: true
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("CREDIT PURCHASES, PAYMENT STATUS, AND SERVER-RECORDED BALANCE CHANGES.")
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: pageActions.height

                    Row {
                        id: pageActions

                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Metrics.spacingSm

                        SecondaryButton {
                            objectName: "billingRefreshAllButton"
                            height: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                            text: qsTr("REFRESH ALL")
                            compact: true
                            busy: root.billingModel.balanceLoading || root.billingModel.packagesLoading || root.billingModel.ledgerLoading
                            accessibleName: qsTr("REFRESH BALANCE, PACKAGES, AND TRANSACTION HISTORY")
                            accessibleDescription: qsTr("FETCH THE LATEST SERVER-PROVIDED BILLING INFORMATION")
                            onClicked: root.refresh()
                        }

                        PrimaryButton {
                            id: headerAddCreditsButton

                            objectName: "billingHeaderAddCreditsButton"
                            height: root.windowCompact ? Metrics.minimumTouchTarget : implicitHeight
                            text: qsTr("ADD CREDITS")
                            compact: true
                            enabled: !root.billingModel.paymentPending
                            accessibleDescription: qsTr("CHOOSE A CREDIT PACKAGE AND PAYMENT PROVIDER")
                            onClicked: root.requestAddCredits()
                        }
                    }
                }
            }

            BalanceCard {
                id: balanceCard

                Layout.fillWidth: true
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
                onAddCreditsRequested: root.requestAddCredits()
            }

            PaymentStatusCard {
                id: paymentStatusCard

                Layout.fillWidth: true
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
                app: root.appController
                checkoutError: root.checkoutError
                onOpenCheckoutRequested: root.openExternalCheckout()
                onVerifyRequested: root.verifyOrder()
                onPollRequested: root.pollOrder()
                onCancelRequested: root.cancelOrder()
                onRetryRequested: root.retryPaymentRequest()
                onDismissRequested: root.dismissPaymentNotice()
            }

            PackageSelector {
                id: packageSelector

                Layout.fillWidth: true
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
                onCheckoutRequested: function(flutterwaveCard) {
                    root.startCheckout(flutterwaveCard)
                }
            }

            TransactionHistory {
                id: transactionHistory

                Layout.fillWidth: true
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
            }

            ContractLimitsCard {
                id: contractLimitsCard

                Layout.fillWidth: true
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
            }

            AutoTopUpCard {
                id: autoTopUpCard

                Layout.fillWidth: true
                visible: root.billingModel.autoTopUpSupported
                contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
            }

            Loader {
                id: refundRowLoader

                active: root.billingModel.refundsSupported
                Layout.fillWidth: true

                sourceComponent: Component {
                    RowLayout {
                        Layout.fillWidth: true

                        Item {
                            Layout.fillWidth: true
                        }

                        SecondaryButton {
                            id: refundButton

                            objectName: "billingRefundButton"
                            text: qsTr("REQUEST A REFUND")
                            accessibleDescription: qsTr("OPEN THE REFUND REQUEST FORM")
                            onClicked: refundDialogLoader.item && refundDialogLoader.item.open()
                        }
                    }
                }
            }
        }
    }

    Loader {
        id: refundDialogLoader

        active: root.billingModel.refundsSupported
        asynchronous: true

        sourceComponent: Component {
            RefundDialog {
                id: refundDialog

                billing: root.billingModel
                orderId: root.billingModel.currentOrderId
            }
        }
    }

    Connections {
        target: root.appController

        function onDialogClosed(dialogId) {
            if (dialogId === "add-credits")
                root.restoreAddCreditsFocus()
        }
    }

    Connections {
        target: root.billingModel

        function onOrderCreated(order) {
            root.checkoutError = ""
            root.ensureOrderPolling()
            if (!root.addCreditsActive)
                root.launchCheckout(false)
        }

        function onOrderUpdated(order) {
            root.ensureOrderPolling()
        }

        function onOrderProvisioned(order) {
            root.checkoutError = ""
            root.lastCheckoutOrderId = ""
            root.appController.notify(qsTr("PAYMENT CONFIRMED. YOUR CREDIT BALANCE AND TRANSACTION HISTORY ARE BEING REFRESHED."), "success")
        }

        function onOrderCancelled(order) {
            root.checkoutError = ""
            root.appController.notify(qsTr("THE PENDING PAYMENT ORDER WAS CANCELLED."), "info")
        }

        function onCheckoutRequested(authorizationUrl) {
            Qt.callLater(function() {
                root.ensureOrderPolling()
                if (!root.addCreditsActive)
                    root.launchCheckout(false)
            })
        }

        function onPaymentReturnHandled(orderId) {
            root.checkoutError = ""
        }
    }
}
