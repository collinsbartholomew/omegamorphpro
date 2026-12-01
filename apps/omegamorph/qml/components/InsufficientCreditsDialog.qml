import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls

ConfirmDialog {
    id: root

    property string dialogId: "insufficient-credits"
    readonly property string reasonMessage: {
        const data = App.dialogData
        if (App.activeDialog === root.dialogId && data !== null && data !== undefined
                && data.message !== undefined && String(data.message).trim().length > 0)
            return String(data.message).trim()
        return qsTr("This action needs more credits than your current balance provides.")
    }
    readonly property bool authenticationRequested: {
        const data = App.dialogData
        if (data !== null && data !== undefined) {
            if (data.requiresAuth === true || data.requiresAuthentication === true || data.authRequired === true)
                return true
            const action = data.action === undefined ? "" : String(data.action).toLowerCase()
            if (action === "auth" || action === "login" || action === "sign-in")
                return true
        }
        return !Auth.authenticated
    }
    readonly property string destination: root.authenticationRequested ? "auth" : "add-credits"

    signal addCreditsRouteRequested(string message)
    signal authRouteRequested()

    function syncDialog() {
        if (App.activeDialog === root.dialogId) {
            if (!root.opened)
                root.open()
        } else if (root.opened) {
            root.close()
        }
    }

    function formatCredits(value) {
        const numeric = Number(value)
        if (!isFinite(numeric))
            return "0"
        const rounded = Math.round(numeric * 100) / 100
        return rounded.toLocaleString(Qt.locale(), "f", Math.abs(rounded % 1) > 0 ? 2 : 0)
    }

    function continueAction() {
        const message = root.reasonMessage
        const destination = root.destination
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId)
        root.close()
        if (destination === "auth") {
            root.authRouteRequested()
            App.openAuth()
        } else {
            root.addCreditsRouteRequested(message)
            App.openDialog("add-credits", { "message": message })
        }
    }

    objectName: "insufficientCreditsDialog"
    title: root.authenticationRequested ? qsTr("Sign in to continue") : qsTr("Not enough credits")
    message: root.reasonMessage
            + (Billing.balanceLoaded ? "\n\n" + qsTr("Available balance: %1 credits.").arg(root.formatCredits(Billing.totalCredits)) : "")
            + (root.authenticationRequested ? "\n" + qsTr("Sign in to restore your account balance and purchase credits.") : "")
    confirmText: root.authenticationRequested ? qsTr("Sign in") : qsTr("Add credits")
    cancelText: qsTr("Not now")
    closePolicy: Controls.Popup.CloseOnEscape
    Component.onCompleted: root.syncDialog()
    onConfirmed: root.continueAction()
    onClosed: {
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId)
    }

    Connections {
        target: App
        function onActiveDialogChanged() {
            root.syncDialog()
        }
    }
}
