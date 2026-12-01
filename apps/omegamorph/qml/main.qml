pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls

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
        if (!root.mobileLayout)
            App.closeMobileSidebar()
    }

    function loadDialog(loader, source, initialProperties) {
        const focusReturn = root.mobileLayout ? mobileDrawer.previousFocusItem : null
        if (focusReturn)
            mobileDrawer.previousFocusItem = null
        if (String(loader.source).length > 0) {
            if (loader.item && focusReturn)
                loader.item.focusReturnItem = focusReturn
            else if (loader.item && !loader.item.opened)
                loader.item.focusReturnItem = null
            return
        }
        if (initialProperties === undefined) {
            if (focusReturn)
                loader.setSource(source, { "focusReturnItem": focusReturn })
            else
                loader.source = source
        } else {
            initialProperties.focusReturnItem = focusReturn
            loader.setSource(source, initialProperties)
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
            compact: root.mobileLayout
        }
    }

    Rectangle {
        id: contentSurface

        anchors.top: headerLoader.bottom
        anchors.left: root.mobileLayout ? parent.left : desktopSidebar.right
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.mobileLayout ? Platform.safeAreaInsets.left : 0
        anchors.rightMargin: Platform.safeAreaInsets.right
        anchors.bottomMargin: Platform.safeAreaInsets.bottom
        color: Colors.background
        clip: true

        Loader {
            id: contentLoader

            anchors.fill: parent
            active: root.contentSource.length > 0
            asynchronous: false
            source: root.contentSource
        }

        Text {
            anchors.centerIn: parent
            visible: root.pageItem === null
            text: App.currentRoute
            color: Colors.mutedForeground
            font: Theme.fontBody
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
            } else {
                App.toggleSidebar()
            }
        }
    }

    Shortcut {
        sequence: "Escape"
        context: Qt.ApplicationShortcut
        onActivated: App.requestEscape()
    }
}
