pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ApplicationWindow {
    id: root

    property bool mobileLayout: width < Metrics.mobileBreakpoint
    property bool mobilePlatform: Platform.mobile
    property string contentSource: "pages/PageRouter.qml"
    property alias headerItem: headerLoader.item
    property alias routerItem: contentLoader.item
    readonly property var pageItem: contentLoader.item ? contentLoader.item["pageItem"] : null
    property alias sidebarItem: desktopSidebar
    property bool teardownStarted: false

    visible: true
    width: root.mobilePlatform ? Screen.width : Metrics.windowWidth
    height: root.mobilePlatform ? Screen.height : Metrics.windowHeight
    minimumWidth: root.mobilePlatform ? Metrics.mobileWindowMinWidth : Metrics.windowMinWidth
    minimumHeight: root.mobilePlatform ? Metrics.mobileWindowMinHeight : Metrics.windowMinHeight
    title: qsTr("OmegaMorph")
    color: Colors.background
    font: Theme.fontBody

    palette.window: Colors.background
    palette.windowText: Colors.foreground
    palette.base: Colors.card
    palette.text: Colors.foreground

    onMobileLayoutChanged: {
        if (root.mobileLayout)
            return
        App.closeMobileSidebar()
        // The mobile rail disappears with the drawer, so focus has to move to a
        // control that survives the resize instead of staying on the hidden
        // mobile menu button.
        Qt.callLater(root.focusDesktopSidebar)
    }

    function focusDesktopSidebar() {
        const sidebar = desktopSidebar
        if (sidebar === null || typeof sidebar.focusInitialItem !== "function")
            return
        if (!sidebar.visible)
            return
        sidebar.focusInitialItem()
    }

    function loadDialog(loader, source, initialProperties) {
        // The opener is the item that had focus when the dialog was requested,
        // on any layout; the drawer only keeps a snapshot for the mobile case.
        let focusReturn = mobileDrawer.previousFocusItem
        if (!focusReturn)
            focusReturn = root.activeFocusItem
        if (focusReturn)
            mobileDrawer.previousFocusItem = null
        if (String(loader.source).length > 0)
            return
        if (initialProperties === undefined) {
            if (focusReturn)
                loader.setSource(source, { "focusReturnItem": focusReturn })
            else
                loader.source = source
        } else {
            const properties = Object.assign({}, initialProperties)
            properties.focusReturnItem = focusReturn
            loader.setSource(source, properties)
        }
    }

    function closeInactiveDialog(loader, dialogId) {
        const dialog = loader.item
        if (dialog && dialog.opened && App.activeDialog !== dialogId)
            dialog.close()
    }

    function closeInactiveDialogs() {
        root.closeInactiveDialog(contactDialog, "contact")
        root.closeInactiveDialog(enterpriseDialog, "enterprise")
        root.closeInactiveDialog(addCreditsDialog, "add-credits")
        root.closeInactiveDialog(updateDialog, "update-available")
        root.closeInactiveDialog(documentationDialog, "documentation")
        root.closeInactiveDialog(libraryFolderDialog, "library-folder")
        root.closeInactiveDialog(logoutAllDialog, "logout-all")
        root.closeInactiveDialog(insufficientCreditsDialog, "insufficient-credits")
        root.closeInactiveDialog(presetEditorDialog, "preset-editor")
        root.closeInactiveDialog(savePresetDialog, "save-preset")
        root.closeInactiveDialog(presetDeleteDialog, "preset-delete")
        root.closeInactiveDialog(presetVersionHistoryDialog, "preset-version-history")
        root.closeInactiveDialog(previewComparisonDialog, "preview-comparison")
        root.closeInactiveDialog(deepfakeDialog, "deepfake-disclosure")
        root.closeInactiveDialog(watermarkDialog, "watermark-disclosure")
        if (!Session.idleConfirmationOpen)
            root.closeInactiveDialog(idleDisconnectDialog, "idle-disconnect")
    }

    function syncLocalDialogs() {
        if (App.activeDialog === "contact")
            root.loadDialog(contactDialog, "components/ContactDialog.qml")
        else if (App.activeDialog === "enterprise")
            root.loadDialog(enterpriseDialog, "components/EnterpriseDialog.qml")

        const contact = contactDialog.item
        const enterprise = enterpriseDialog.item
        if (App.activeDialog !== "contact" && contact && contact.opened)
            contact.close()
        if (App.activeDialog !== "enterprise" && enterprise && enterprise.opened)
            enterprise.close()
        if (App.activeDialog === "contact" && contact && !contact.opened)
            contact.open()
        else if (App.activeDialog === "enterprise" && enterprise && !enterprise.opened)
            enterprise.open()
    }

    function syncDialogs() {
        if (root.teardownStarted)
            return
        if (App.activeDialog.length > 0 && App.mobileSidebarOpen)
            App.closeMobileSidebar()
        if (Session.idleConfirmationOpen && App.activeDialog !== "idle-disconnect") {
            App.openDialog("idle-disconnect")
            return
        }
        root.closeInactiveDialogs()
        switch (App.activeDialog) {
        case "add-credits":
            root.loadDialog(addCreditsDialog, "billing/AddCreditsDialog.qml")
            break
        case "update-available":
            root.loadDialog(updateDialog, "components/UpdateDialog.qml")
            break
        case "documentation":
            root.loadDialog(documentationDialog, "components/DocumentationDialog.qml")
            break
        case "library-folder":
            root.loadDialog(libraryFolderDialog, "studio/LibraryFolderDialog.qml")
            break
        case "logout-all":
            root.loadDialog(logoutAllDialog, "components/ConfirmDialog.qml", {
                "title": qsTr("Sign out on all devices?"),
                "message": qsTr("This ends every active session for your account, including this one. You will need your password to sign in again."),
                "confirmText": qsTr("Sign out everywhere"),
                "cancelText": qsTr("Keep sessions"),
                "destructive": true
            })
            break
        case "insufficient-credits":
            root.loadDialog(insufficientCreditsDialog, "components/InsufficientCreditsDialog.qml")
            break
        case "preset-editor":
            root.loadDialog(presetEditorDialog, "studio/PresetEditorDialog.qml")
            break
        case "save-preset":
            root.loadDialog(savePresetDialog, "studio/SavePresetDialog.qml")
            break
        case "preset-delete":
            root.loadDialog(presetDeleteDialog, "studio/PresetDeleteDialog.qml")
            break
        case "preset-version-history":
            root.loadDialog(presetVersionHistoryDialog, "studio/PresetVersionHistoryDialog.qml")
            break
        case "preview-comparison":
            root.loadDialog(previewComparisonDialog, "studio/PreviewComparison.qml")
            break
        case "deepfake-disclosure":
            root.loadDialog(deepfakeDialog, "components/DeepfakeDialog.qml", { "autoPresent": false })
            break
        case "watermark-disclosure":
            root.loadDialog(watermarkDialog, "components/WatermarkDialog.qml", { "autoPresent": false })
            break
        case "idle-disconnect":
            root.loadDialog(idleDisconnectDialog, "components/IdleDisconnectDialog.qml")
            break
        }
        if (Session.idleConfirmationOpen)
            root.loadDialog(idleDisconnectDialog, "components/IdleDisconnectDialog.qml")
        root.syncLocalDialogs()
    }

    Component.onCompleted: root.syncDialogs()
    Component.onDestruction: root.teardownStarted = true

    Connections {
        target: deepfakeDialog.item

        function onTermsRequested() {
            App.openDialog("documentation")
        }

        function onAcceptableUseRequested() {
            App.openDialog("documentation")
        }
    }

    Connections {
        target: watermarkDialog.item

        function onApplyRequested() {
            App.openDialog("contact")
        }
    }

    Sidebar {
        id: desktopSidebar

        anchors.top: parent.top
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.topMargin: Platform.safeAreaInsets.top
        anchors.leftMargin: Platform.safeAreaInsets.left
        anchors.bottomMargin: Platform.safeAreaInsets.bottom
        visible: !root.mobileLayout
        currentRoute: App.currentRoute
        collapsed: App.sidebarCollapsed
        mobile: false
        z: Theme.zSidebar
    }

    Loader {
        id: headerLoader

        anchors.top: parent.top
        anchors.left: root.mobileLayout ? parent.left : desktopSidebar.right
        anchors.right: parent.right
        anchors.topMargin: Platform.safeAreaInsets.top
        anchors.leftMargin: root.mobileLayout ? Platform.safeAreaInsets.left : 0
        anchors.rightMargin: Platform.safeAreaInsets.right
        height: Metrics.headerHeight
        active: true
        asynchronous: false
        z: Theme.zHeader
        sourceComponent: AppHeader {
            route: App.currentRoute
            mobileLayout: root.mobileLayout
        }
    }

    // Window-level payment-in-flight strip: an order stays visible from every
    // screen so a checkout the user left in the browser is never orphaned.
    // Collapsed to zero height when no order is pending so the shell layout
    // below is untouched.
    Rectangle {
        id: paymentBanner

        objectName: "paymentBanner"

        readonly property bool paymentActive: Billing.paymentPending
        readonly property string orderId: String(Billing.currentOrderId || "")
        readonly property string statusText: {
            const providerStatus = String(Billing.cryptoStatus || "")
            if (providerStatus.length > 0)
                return providerStatus
            switch (String(Billing.orderStatus || "").toLowerCase()) {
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
            }
            return qsTr("Payment in progress")
        }

        property int elapsedSec: 0

        function elapsedText() {
            const minutes = Math.floor(paymentBanner.elapsedSec / 60)
            const seconds = paymentBanner.elapsedSec % 60
            return (minutes < 10 ? "0" : "") + minutes + ":" + (seconds < 10 ? "0" : "") + seconds
        }

        function openBillingRoute() {
            if (typeof App.openBilling === "function")
                App.openBilling()
            else
                App.navigateTo("/billing")
        }

        visible: paymentBanner.paymentActive
        height: paymentBanner.paymentActive
               ? ((root.mobileLayout || Platform.mobile) ? Metrics.minimumTouchTarget
                                                         : Metrics.rowHeightCompact)
               : Metrics.spacingNone
        anchors.top: headerLoader.bottom
        anchors.left: root.mobileLayout ? parent.left : desktopSidebar.right
        anchors.right: parent.right
        anchors.topMargin: Metrics.spacingNone
        anchors.leftMargin: root.mobileLayout ? Platform.safeAreaInsets.left : Metrics.spacingNone
        anchors.rightMargin: Platform.safeAreaInsets.right
        color: Colors.card
        border.width: paymentBanner.paymentActive ? Metrics.borderWidth : Metrics.spacingNone
        border.color: Colors.borderSubtle
        z: Theme.zSticky
        clip: true

        Accessible.role: Accessible.StaticText
        Accessible.name: paymentBanner.statusText

        onPaymentActiveChanged: {
            if (paymentBanner.paymentActive) {
                paymentBanner.elapsedSec = 0
                elapsedTimer.restart()
            } else {
                elapsedTimer.stop()
                paymentBanner.elapsedSec = 0
            }
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Metrics.spacingMd
            anchors.rightMargin: Metrics.spacingSm
            spacing: Metrics.spacingSm

            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                text: paymentBanner.statusText
                color: Colors.foreground
                font.family: Theme.fontBody.family
                font.pixelSize: Theme.fontSizeMono
                font.weight: Theme.fontWeightMedium
                elide: Text.ElideRight
                maximumLineCount: 1
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                visible: paymentBanner.orderId.length > 0
                text: qsTr("Order %1").arg(paymentBanner.orderId)
                color: Colors.mutedForeground
                font.family: Theme.fontMono.family
                font.pixelSize: Theme.fontSizeMonoSmall
                elide: Text.ElideMiddle
                maximumLineCount: 1
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Text {
                Layout.alignment: Qt.AlignVCenter
                text: paymentBanner.elapsedText()
                color: Colors.mutedForeground
                font.family: Theme.fontMono.family
                font.pixelSize: Theme.fontSizeMonoSmall
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            SecondaryButton {
                Layout.alignment: Qt.AlignVCenter
                compact: true
                text: qsTr("Resume")
                accessibleName: qsTr("Resume payment")
                accessibleDescription: qsTr("Open billing to finish this payment")
                onClicked: paymentBanner.openBillingRoute()
            }
        }

        Timer {
            id: elapsedTimer

            running: paymentBanner.paymentActive
            interval: 1000
            repeat: true
            onTriggered: paymentBanner.elapsedSec += 1
        }
    }

    Rectangle {
        id: contentSurface

        anchors.top: paymentBanner.bottom
        anchors.left: root.mobileLayout ? parent.left : desktopSidebar.right
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.mobileLayout ? Platform.safeAreaInsets.left : 0
        anchors.rightMargin: Platform.safeAreaInsets.right
        anchors.bottomMargin: Platform.safeAreaInsets.bottom
        color: Colors.background
        clip: true
        enabled: !(root.mobileLayout && App.mobileSidebarOpen)

        Loader {
            id: contentLoader

            anchors.fill: parent
            active: root.contentSource.length > 0
            asynchronous: false
            source: root.contentSource
        }

        ColumnLayout {
            anchors.centerIn: parent
            spacing: Metrics.spacingSm
            visible: root.pageItem === null

            Text {
                Layout.alignment: Qt.AlignHCenter
                horizontalAlignment: Text.AlignHCenter
                text: {
                    const router = root.routerItem
                    if (router === null || router.pageAvailable)
                        return router !== null && router.pageError ? qsTr("This screen could not be loaded.") : qsTr("Loading…")
                    return qsTr("This page is not available.")
                }
                color: Colors.mutedForeground
                font: Theme.fontBody
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            SecondaryButton {
                Layout.alignment: Qt.AlignHCenter
                visible: root.routerItem !== null && root.routerItem.pageError
                text: qsTr("Try again")
                accessibleName: text
                accessibleDescription: qsTr("Retry loading this screen")
                onClicked: root.routerItem.retryPage()
            }

            SecondaryButton {
                Layout.alignment: Qt.AlignHCenter
                visible: root.routerItem !== null && !root.routerItem.pageAvailable
                text: qsTr("Go to Home")
                accessibleName: text
                accessibleDescription: qsTr("Return to the home screen")
                onClicked: App.goHome()
            }
        }
    }

    MobileDrawer {
        id: mobileDrawer

        anchors.fill: parent
        mobile: root.mobileLayout
        open: App.mobileSidebarOpen
        z: Theme.zDrawer
    }

    Loader {
        id: contactDialog

        asynchronous: false
    }

    Connections {
        target: contactDialog.item

        function onEnterpriseRequested() {
            App.openDialog("enterprise")
        }

        function onClosed() {
            if (App.activeDialog === "contact")
                App.closeDialog("contact")
        }
    }

    Loader {
        id: enterpriseDialog

        asynchronous: false
    }

    Connections {
        target: enterpriseDialog.item

        function onClosed() {
            if (App.activeDialog === "enterprise")
                App.closeDialog("enterprise")
        }
    }

    Loader {
        id: addCreditsDialog

        asynchronous: false
    }

    Loader {
        id: updateDialog

        asynchronous: false
    }

    Loader {
        id: libraryFolderDialog

        asynchronous: false
    }

    Connections {
        target: libraryFolderDialog.item

        function onSucceeded(message) {
            App.notify(message, "success")
        }

        function onClosed() {
            if (App.activeDialog === "library-folder")
                App.closeDialog("library-folder")
        }
    }


    Loader {
        id: documentationDialog

        asynchronous: false
    }

    Loader {
        id: insufficientCreditsDialog

        asynchronous: false
    }

    Loader {
        id: presetEditorDialog

        asynchronous: false
    }

    Connections {
        target: presetEditorDialog.item

        function onDeleteRequested(presetId) {
            if (root.pageItem && typeof root.pageItem.requestDelete === "function") {
                root.pageItem.requestDelete(presetId)
            } else {
                const context = App.dialogData
                App.openDialog("preset-delete", {
                    presetId: String(presetId),
                    preset: context && context.preset !== undefined ? context.preset : ({}),
                    serverId: context && context.serverId !== undefined ? context.serverId : "",
                    canRequestServerDelete: context && context.serverId !== undefined && String(context.serverId).length > 0,
                    canDeleteLocal: true,
                    storageScope: "local"
                })
            }
        }

        function onVersionHistoryRequested(presetId) {
            if (root.pageItem && typeof root.pageItem.openVersionHistory === "function") {
                root.pageItem.openVersionHistory(presetId, false)
            } else {
                const context = App.dialogData
                App.openDialog("preset-version-history", {
                    mode: "history",
                    presetId: String(presetId),
                    preset: context && context.preset !== undefined ? context.preset : ({}),
                    canRollback: true,
                    storageScope: "local"
                })
            }
        }

        function onCompareRequested(presetId) {
            if (root.pageItem && typeof root.pageItem.openComparison === "function") {
                root.pageItem.openComparison(presetId)
            } else {
                App.openDialog("preview-comparison", { presetId: String(presetId) })
            }
        }
    }

    Loader {
        id: savePresetDialog

        asynchronous: false
    }

    Loader {
        id: presetDeleteDialog

        asynchronous: false
    }

    Loader {
        id: presetVersionHistoryDialog

        asynchronous: false
    }

    Loader {
        id: previewComparisonDialog

        asynchronous: false
    }

    Loader {
        id: deepfakeDialog

        asynchronous: false
    }

    Loader {
        id: watermarkDialog

        asynchronous: false
    }

    Loader {
        id: logoutAllDialog

        asynchronous: false
    }

    Connections {
        target: logoutAllDialog.item

        function onConfirmed() {
            if (root.pageItem && typeof root.pageItem.logoutAll === "function")
                root.pageItem.logoutAll()
            else
                Auth.logoutAll()
        }

        function onClosed() {
            if (App.activeDialog === "logout-all")
                App.closeDialog("logout-all")
        }
    }

    Loader {
        id: idleDisconnectDialog

        asynchronous: false
    }

    Connections {
        target: idleDisconnectDialog.item

        function onClosed() {
            if (App.activeDialog === "idle-disconnect" && !Session.idleConfirmationOpen)
                App.closeDialog("idle-disconnect")
        }
    }

    ToastHost {
        id: toastHost

        parent: contentSurface
    }

    MaintenanceView {
    }

    Connections {
        target: App

        function onActiveDialogChanged() {
            if (App.activeDialog === "update-available")
                toastHost.clear()
            root.syncDialogs()
        }

        function onDialogDataChanged() {
            if (App.activeDialog !== "library-folder")
                return
            const dialog = libraryFolderDialog.item
            if (!dialog)
                return
            const context = App.dialogData
            dialog.presetModel = context && context.presetModel !== undefined ? context.presetModel : null
            if (context && context.mode !== undefined && String(context.mode).length > 0)
                dialog.present(String(context.mode),
                               String(context.folderId !== undefined ? context.folderId : ""),
                               String(context.name !== undefined ? context.name : ""))
        }

        function onNotification(message, type) {
            if (App.activeDialog !== "update-available")
                toastHost.show(message, type)
        }

        function onMobileSidebarOpenChanged() {
            if (!root.teardownStarted && App.mobileSidebarOpen && App.activeDialog.length > 0)
                App.closeMobileSidebar()
        }
    }

    Connections {
        target: Session

        function onIdleConfirmationChanged() {
            root.syncDialogs()
        }
    }

    Shortcut {
        sequence: "Ctrl+B"
        context: Qt.ApplicationShortcut
        onActivated: {
            if (root.mobileLayout) {
                if (App.activeDialog.length === 0)
                    App.toggleMobileSidebar()
            } else if (App.activeDialog.length === 0) {
                App.toggleSidebar()
            }
        }
    }

    Shortcut {
        sequence: "Escape"
        context: Qt.ApplicationShortcut
        // One funnel for the whole close stack, top-most first: the dialog
        // stack (the top dialog), then the mobile drawer, then any page-level
        // overlay the shell reaches through App's escape signal.
        onActivated: App.requestEscape()
    }
}
