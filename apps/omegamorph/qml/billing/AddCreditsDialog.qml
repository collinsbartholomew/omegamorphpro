pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import QtQuick.Window

Controls.Dialog {
    id: root

    property string dialogId: "add-credits"
    property var billing: Billing
    property var platform: Platform
    property string checkoutError: ""
    property Item focusReturnItem: null
    property Item previousFocusItem: null
    readonly property real dialogAvailableWidth: Controls.Overlay.overlay ? Controls.Overlay.overlay.width : Metrics.windowWidth
    readonly property real dialogAvailableHeight: Controls.Overlay.overlay ? Controls.Overlay.overlay.height : Metrics.windowHeight
    readonly property string contextMessage: {
        const data = App.dialogData
        return App.activeDialog === root.dialogId && data !== null && data !== undefined
                && data.message !== undefined ? String(data.message) : ""
    }

    function syncDialog() {
        if (App.activeDialog === root.dialogId) {
            if (!root.opened)
                root.open()
        } else if (root.opened) {
            root.close()
        }
    }

    function createOrder(flutterwaveCard) {
        root.checkoutError = ""
        // Flutterwave v4 charges the card as the order is created (no hosted
        // checkout), so the card fields are required for that rail only; every
        // other provider ignores the empty map. The backend encrypts them
        // server-side.
        return root.billing.createOrder("", "", "", flutterwaveCard ? flutterwaveCard : ({}))
    }

    function retryPaymentRequest() {
        if (root.billing.paymentPending && root.billing.canVerify)
            return root.billing.verifyOrder()
        return root.createOrder()
    }

    function pollOrder() {
        if (!root.billing.paymentPending || root.billing.orderBusy)
            return false
        if (root.billing.pollExhausted || !root.billing.polling)
            return root.billing.startPolling()
        return root.billing.pollNow()
    }

    function openCheckout() {
        const state = String(root.billing.orderStateName)
        if (!root.billing.paymentPending || root.billing.authorizationUrl.length === 0
                || (state !== "pending" && state !== "returning" && state !== "error"))
            return false
        root.checkoutError = ""
        if (!root.platform.openExternal(root.billing.authorizationUrl)) {
            root.checkoutError = root.platform.lastError.length > 0 ? root.platform.lastError
                    : qsTr("THE SYSTEM BROWSER COULD NOT OPEN THE VALIDATED CHECKOUT ADDRESS.")
            return false
        }
        App.notify(qsTr("CHECKOUT OPENED IN YOUR SYSTEM BROWSER. RETURN HERE TO VERIFY OR CHECK THE PAYMENT STATUS."), "info")
        return true
    }

    function dismissOrder() {
        const completed = root.billing.orderStateName === "provisioned"
        root.billing.clearCompletedOrder()
        root.checkoutError = ""
        if (completed)
            root.close()
    }

    objectName: "addCreditsDialog"
    title: qsTr("ADD CREDITS")
    modal: true
    focus: true
    closePolicy: Controls.Popup.CloseOnEscape
    anchors.centerIn: Controls.Overlay.overlay
    width: Math.min(Metrics.dialogWidthLarge, Math.max(1, root.dialogAvailableWidth - Metrics.spacing2xl))
    height: Math.max(1, Math.min(implicitHeight, root.dialogAvailableHeight - Metrics.spacing2xl))
    padding: Metrics.spacingXl
    standardButtons: Controls.Dialog.NoButton
    header: null
    Component.onCompleted: root.syncDialog()
    onAboutToShow: {
        previousFocusItem = focusReturnItem
        if (!previousFocusItem && contentItem.Window.window)
            previousFocusItem = contentItem.Window.window.activeFocusItem
    }
    onOpened: {
        if (!root.billing.packagesLoaded && !root.billing.packagesLoading)
            root.billing.refreshPackages()
        Qt.callLater(closeButton.forceActiveFocus)
    }
    onClosed: {
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId)
        const item = focusReturnItem ? focusReturnItem : previousFocusItem
        previousFocusItem = null
        if (item)
            Qt.callLater(function() {
                if (App.activeDialog.length > 0)
                    return;
                if (item && item.visible && item.enabled)
                    item.forceActiveFocus()
            })
    }

    Controls.Overlay.modal: Rectangle {
        color: Colors.scrimSoft
    }

    background: Rectangle {
        color: Colors.popover
        border.color: Colors.border
        border.width: Metrics.borderWidth
        radius: Metrics.radiusBase
        clip: true
    }

    Connections {
        target: App
        function onActiveDialogChanged() {
            root.syncDialog()
        }
    }

    Connections {
        target: root.billing
        function onOrderCreated(order) {
            const orderId = String(order.order_id || order.id || "")
            Qt.callLater(function() {
                if (root.billing.currentOrderId === orderId && root.billing.authorizationUrl.length > 0)
                    root.openCheckout()
            })
        }

        function onPaymentReturnHandled(orderId) {
            root.checkoutError = ""
        }
    }

    contentItem: Flickable {
        id: flickable

        implicitWidth: Metrics.dialogWidthLarge - 2 * root.padding
        implicitHeight: Math.min(column.implicitHeight, Math.max(1, root.dialogAvailableHeight - Metrics.spacing2xl - root.topPadding - root.bottomPadding))
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        Accessible.role: Accessible.Dialog
        Accessible.name: root.title
        Accessible.description: qsTr("CHOOSE A SERVER-PROVIDED CREDIT PACKAGE AND PAYMENT PROVIDER")
        Accessible.focusable: true
        Controls.ScrollBar.vertical: StyledScrollBar {
            thin: true
            accessibleName: qsTr("ADD CREDITS SCROLL BAR")
        }

        ColumnLayout {
            id: column

            width: flickable.width
            spacing: Metrics.spacingLg

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                Text {
                    Layout.fillWidth: true
                    text: root.title
                    color: Colors.foreground
                    font: Theme.fontHeadline
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                GhostButton {
                    id: closeButton

                    objectName: "addCreditsCloseButton"
                    text: qsTr("×")
                    accessibleName: qsTr("CLOSE ADD CREDITS")
                    onClicked: root.close()
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.contextMessage.length > 0
                text: root.contextMessage
                color: Colors.warning
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            PaymentStatusCard {
                Layout.fillWidth: true
                billing: root.billing
                checkoutError: root.checkoutError
                onOpenCheckoutRequested: root.openCheckout()
                onVerifyRequested: root.billing.verifyOrder()
                onPollRequested: root.pollOrder()
                onCancelRequested: root.billing.cancelOrder()
                onRetryRequested: root.retryPaymentRequest()
                onDismissRequested: root.dismissOrder()
            }

            PackageSelector {
                Layout.fillWidth: true
                billing: root.billing
                enabled: !root.billing.paymentPending && !root.billing.orderBusy
                onCheckoutRequested: function(flutterwaveCard) {
                    root.createOrder(flutterwaveCard)
                }
            }
        }
    }
}
