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
            root.lastError = qsTr("No update download address is available.")
            root.announceError(root.lastError)
            root.updateOpenFailed(root.lastError)
            return false
        }
        if (!root.platform.openExternal(App.updateUrl)) {
            root.lastError = root.platform.lastError.length > 0 ? root.platform.lastError
                    : qsTr("The system browser could not open the update download.")
            root.announceError(root.lastError)
            root.updateOpenFailed(root.lastError)
            return false
        }
        return true
    }

    objectName: "updateDialog"
    title: root.hasUpdate ? qsTr("Update available") : qsTr("Software update")
    message: {
        let text = ""
        if (!root.hasUpdate) {
            text = qsTr("OmegaMorph %1 is the current version on this device.").arg(App.appVersion)
        } else {
            const version = root.availableVersion.length > 0 ? root.availableVersion : qsTr("unspecified")
            if (!root.hasDownloadAddress)
                text = qsTr("Version %1 is available, but the update service did not supply a download address. Try again later.").arg(version)
            else
                text = qsTr("Version %1 is available. You are using version %2. The native browser service validates the download address before opening it.").arg(version, App.appVersion)
        }
        return root.lastError.length > 0 ? text + "\n\n" + root.lastError : text
    }
    autoCloseOnConfirm: false
    showCloseButton: root.hasDownloadAddress
    confirmText: root.hasDownloadAddress ? qsTr("Download update") : qsTr("Not now")
    cancelText: root.hasDownloadAddress ? qsTr("Not now") : ""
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
