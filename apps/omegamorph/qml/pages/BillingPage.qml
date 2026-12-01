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
    property url addCreditsDialogSource: Qt.resolvedUrl("../billing/AddCreditsDialog.qml")
    property string checkoutError: ""
    property string lastCheckoutOrderId: ""
    property alias balanceCard: balanceCard
    property alias packageSelector: packageSelector
    property alias paymentStatusCard: paymentStatusCard
    property alias transactionHistory: transactionHistory
    property alias contractLimitsCard: contractLimitsCard
    property alias addCreditsDialog: addCreditsLoader.item
    property Item addCreditsReturnFocus: null
    property bool addCreditsFocusPending: false
    readonly property bool compact: width < Metrics.mobileBreakpoint
    readonly property int pagePadding: compact ? Metrics.pagePaddingMobile : width >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide : Metrics.pagePadding
    readonly property bool addCreditsActive: appController.activeDialog === "add-credits"
    readonly property bool checkoutActionAvailable: billingModel.paymentPending
            && (billingModel.orderStateName === "pending" || billingModel.orderStateName === "returning"
                || billingModel.orderStateName === "error")
    readonly property string addCreditsMessage: {
        const data = appController.dialogData
        return data && data.message !== undefined ? String(data.message) : ""
    }

    signal refreshRequested()
    signal addCreditsRequested()
    signal checkoutRequested()

    objectName: "billingPage"
    implicitWidth: Metrics.contentWidthWide
    implicitHeight: Metrics.windowHeight
    clip: true

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Billing")
    Accessible.description: qsTr("Server-provided credit balance, packages, payment orders, and transaction history")
    Accessible.focusable: false

    function focusPage() {
        pageHeading.forceActiveFocus(Qt.OtherFocusReason)
    }

    function refresh() {
        refreshRequested()
        return billingModel.refreshAll()
    }

    function requestAddCredits() {
        addCreditsReturnFocus = root.Window.window ? root.Window.window.activeFocusItem : null
        addCreditsFocusPending = true
        addCreditsRequested()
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

    function startCheckout() {
        checkoutError = ""
        checkoutRequested()
        return billingModel.checkout(billingModel.selectedProvider, billingModel.currency, "")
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
                checkoutError = qsTr("This order does not include a browser checkout link. Use the provider payment details or the verification controls instead.")
            return false
        }
        const orderId = String(billingModel.currentOrderId || "")
        if (!manual && orderId.length > 0 && lastCheckoutOrderId === orderId)
            return true
        const opened = platform.openExternal(url)
        if (!opened) {
            const platformError = String(platform.lastError || "")
            checkoutError = platformError.length > 0 ? platformError
                    : qsTr("The system browser could not be opened. The order is still pending; use the provider details or verification controls, and do not create a duplicate order.")
            return false
        }
        lastCheckoutOrderId = orderId
        checkoutError = ""
        appController.notify(qsTr("Checkout opened in your system browser. Return here to verify or check the payment status."), "info")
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

    function dialogValue(dialog, propertyName) {
        return dialog[propertyName]
    }

    function setDialogValue(dialog, propertyName, value) {
        dialog[propertyName] = value
    }

    function invokeDialog(dialog, methodName) {
        dialog[methodName]()
    }

    function applyAddCreditsContext() {
        const dialog = addCreditsLoader.item
        if (!dialog)
            return
        if (dialogValue(dialog, "reason") !== undefined)
            setDialogValue(dialog, "reason", addCreditsMessage)
        else if (dialogValue(dialog, "message") !== undefined)
            setDialogValue(dialog, "message", addCreditsMessage)
    }

    function syncAddCreditsDialog() {
        const dialog = addCreditsLoader.item
        if (!dialog)
            return
        applyAddCreditsContext()
        if (addCreditsActive && !dialogValue(dialog, "opened"))
            invokeDialog(dialog, "open")
        else if (!addCreditsActive && dialogValue(dialog, "opened"))
            invokeDialog(dialog, "close")
    }

    Component.onCompleted: {
        if (autoRefresh)
            Qt.callLater(refresh)
        Qt.callLater(ensureOrderPolling)
        Qt.callLater(syncAddCreditsDialog)
    }

    Flickable {
        id: flickable

        anchors.fill: parent
        contentWidth: width
        contentHeight: contentColumn.y + contentColumn.implicitHeight + root.pagePadding
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("Billing vertical scroll bar")
        }

        ColumnLayout {
            id: contentColumn

            x: Math.max(root.pagePadding, (flickable.width - width) / 2)
            y: root.pagePadding
            width: Math.max(0, Math.min(Metrics.contentWidthWide, flickable.width - root.pagePadding * 2))
            spacing: Metrics.contentGap

            GridLayout {
                Layout.fillWidth: true
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingMd

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacing2xs

                    Text {
                        id: pageHeading

                        Layout.fillWidth: true
                        activeFocusOnTab: false
                        text: qsTr("Billing")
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
                        text: qsTr("Credit purchases, payment status, and server-recorded balance changes.")
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                Flow {
                    Layout.fillWidth: true
                    Layout.alignment: root.compact ? Qt.AlignLeft : Qt.AlignRight
                    spacing: Metrics.spacingSm

                    SecondaryButton {
                        objectName: "billingRefreshAllButton"
                        width: Math.min(implicitWidth, parent.width)
                        height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                        text: qsTr("Refresh all")
                        compact: true
                        busy: root.billingModel.balanceLoading || root.billingModel.packagesLoading || root.billingModel.ledgerLoading
                        accessibleName: qsTr("Refresh balance, packages, and transaction history")
                        accessibleDescription: qsTr("Fetch the latest server-provided billing information")
                        onClicked: root.refresh()
                    }

                    PrimaryButton {
                        id: headerAddCreditsButton

                        objectName: "billingHeaderAddCreditsButton"
                        width: Math.min(implicitWidth, parent.width)
                        height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                        text: qsTr("Add credits")
                        compact: true
                        enabled: !root.billingModel.paymentPending
                        accessibleDescription: qsTr("Choose a credit package and payment provider")
                        onClicked: root.requestAddCredits()
                    }
                }
            }

            BalanceCard {
                id: balanceCard

                Layout.fillWidth: true
                contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
                onAddCreditsRequested: root.requestAddCredits()
            }

            PaymentStatusCard {
                id: paymentStatusCard

                Layout.fillWidth: true
                contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
                app: root.appController
                checkoutError: root.checkoutError
                onOpenCheckoutRequested: root.openExternalCheckout()
                onVerifyRequested: root.verifyOrder()
                onPollRequested: root.pollOrder()
                onCancelRequested: root.cancelOrder()
                onDismissRequested: root.dismissPaymentNotice()
            }

            PackageSelector {
                id: packageSelector

                Layout.fillWidth: true
                contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
                onCheckoutRequested: root.startCheckout()
            }

            TransactionHistory {
                id: transactionHistory

                Layout.fillWidth: true
                contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
            }

            ContractLimitsCard {
                id: contractLimitsCard

                Layout.fillWidth: true
                contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
                billing: root.billingModel
            }
        }
    }

    Loader {
        id: addCreditsLoader

        objectName: "addCreditsDialogLoader"
        active: root.addCreditsActive
        asynchronous: false
        source: root.addCreditsDialogSource
        onLoaded: {
            root.applyAddCreditsContext()
            if (root.addCreditsActive && !root.dialogValue(item, "opened"))
                root.invokeDialog(item, "open")
        }
    }

    Connections {
        target: addCreditsLoader.item

        function onClosed() {
            if (root.appController.activeDialog === "add-credits")
                root.appController.closeDialog("add-credits")
        }
    }

    Connections {
        target: root.appController

        function onActiveDialogChanged() {
            root.syncAddCreditsDialog()
        }

        function onDialogDataChanged() {
            root.applyAddCreditsContext()
        }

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
            root.appController.notify(qsTr("Payment confirmed. Your credit balance and transaction history are being refreshed."), "success")
        }

        function onOrderCancelled(order) {
            root.checkoutError = ""
            root.appController.notify(qsTr("The pending payment order was cancelled."), "info")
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
