import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls

ConfirmDialog {
    id: root

    property string dialogId: "update-available"
    property var platform: Platform
    property string lastError: ""
    readonly property bool hasUpdate: App.updateAvailable
    readonly property bool hasDownloadAddress: root.hasUpdate && String(App.updateUrl).trim().length > 0
    readonly property string availableVersion: String(App.updateVersion).trim()

    signal updateOpenFailed(string message)

    function syncDialog() {
        if (App.activeDialog === root.dialogId) {
            if (!root.opened) {
                root.lastError = ""
                root.open()
            }
        } else if (root.opened) {
            root.close()
        }
    }

    function openUpdate() {
        root.lastError = ""
        if (!root.hasDownloadAddress) {
            root.lastError = qsTr("NO UPDATE DOWNLOAD ADDRESS IS AVAILABLE.")
            root.announceError(root.lastError)
            root.updateOpenFailed(root.lastError)
            return false
        }
        if (!root.platform.openExternal(App.updateUrl)) {
            root.lastError = root.platform.lastError.length > 0 ? root.platform.lastError
                    : qsTr("THE SYSTEM BROWSER COULD NOT OPEN THE UPDATE DOWNLOAD.")
            root.announceError(root.lastError)
            root.updateOpenFailed(root.lastError)
            return false
        }
        return true
    }

    objectName: "updateDialog"
    title: root.hasUpdate ? qsTr("UPDATE AVAILABLE") : qsTr("SOFTWARE UPDATE")
    message: {
        let text = ""
        if (!root.hasUpdate) {
            text = qsTr("OMEGAMORPH %1 IS THE CURRENT VERSION ON THIS DEVICE.").arg(App.appVersion)
        } else {
            const version = root.availableVersion.length > 0 ? root.availableVersion : qsTr("UNSPECIFIED")
            if (!root.hasDownloadAddress)
                text = qsTr("VERSION %1 IS AVAILABLE, BUT THE UPDATE SERVICE DID NOT SUPPLY A DOWNLOAD ADDRESS. TRY AGAIN LATER.").arg(version)
            else
                text = qsTr("VERSION %1 IS AVAILABLE. YOU ARE USING VERSION %2. THE NATIVE BROWSER SERVICE VALIDATES THE DOWNLOAD ADDRESS BEFORE OPENING IT.").arg(version, App.appVersion)
        }
        return root.lastError.length > 0 ? text + "\n\n" + root.lastError : text
    }
    autoCloseOnConfirm: false
    showCloseButton: root.hasDownloadAddress
    confirmText: root.hasDownloadAddress ? qsTr("DOWNLOAD UPDATE") : qsTr("NOT NOW")
    cancelText: root.hasDownloadAddress ? qsTr("NOT NOW") : ""
    closePolicy: Controls.Popup.CloseOnEscape
    Component.onCompleted: root.syncDialog()
    onConfirmed: {
        if (!root.hasDownloadAddress) {
            root.close()
            return
        }
        if (root.openUpdate())
            root.close()
    }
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
