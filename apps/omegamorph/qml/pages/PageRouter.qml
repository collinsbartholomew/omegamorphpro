pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick

Item {
    id: root

    readonly property string route: App.currentRoute
    readonly property string pageSource: {
        switch (root.route) {
        case "/":
            return "HomePage.qml"
        case "/models/lucy":
            return "LucyModelPage.qml"
        case "/models/lucy-restyle":
            return "RestyleModelPage.qml"
        case "/models/lucy-vton":
            return "TryOnModelPage.qml"
        case "/studio":
            return "PresetLibraryPage.qml"
        case "/api-keys":
            return "AccessKeysPage.qml"
        case "/usage":
            return "UsagePage.qml"
        case "/billing":
            return "BillingPage.qml"
        case "/auth":
            return "AuthPage.qml"
        default:
            return ""
        }
    }
    property alias pageItem: pageLoader.item
    property alias pageStatus: pageLoader.status
    property string loadedPageSource: ""
    property bool teardownStarted: false
    property bool focusAfterDialog: false
    property bool focusAfterDrawer: false
    readonly property bool pageAvailable: root.pageSource.length > 0
    readonly property bool pageLoading: pageLoader.active && pageLoader.status === Loader.Loading
    readonly property bool pageError: pageLoader.status === Loader.Error

    // Loader.item is statically typed; route the dynamic page contract through
    // an untyped parameter so qmllint does not resolve against QObject.
    function attachBatchEditor(item) {
        if (item && item.batchComponent !== undefined)
            item.batchComponent = batchEditorComponent
    }

    function loadPage() {
        const source = root.pageSource
        const shouldBeActive = source.length > 0
        if (source === root.loadedPageSource && pageLoader.active === shouldBeActive)
            return

        pageFocusTimer.stop()
        if (App.activeDialog !== undefined && App.activeDialog.length > 0)
            root.focusAfterDialog = true
        if (App.mobileSidebarOpen)
            root.focusAfterDrawer = true
        if (!shouldBeActive) {
            pageLoader.active = false
            pageLoader.source = ""
            root.loadedPageSource = ""
            return
        }
        pageLoader.source = source
        pageLoader.active = true
    }

    function retryPage() {
        root.loadedPageSource = ""
        pageLoader.source = ""
        root.loadPage()
    }

    function focusLoadedPage(item) {
        if (root.teardownStarted)
            return
        if (item === null || item !== pageLoader.item || !item.visible || !item.enabled
                || App.activeDialog !== undefined && App.activeDialog.length > 0
                || App.mobileSidebarOpen)
            return
        if (typeof item.focusPage === "function")
            item.focusPage()
        else
            item.forceActiveFocus(Qt.OtherFocusReason)
    }

    onPageSourceChanged: root.loadPage()
    Component.onCompleted: root.loadPage()
    Component.onDestruction: {
        pageFocusTimer.stop()
        root.teardownStarted = true
        root.focusAfterDialog = false
        root.focusAfterDrawer = false
    }

    Component {
        id: batchEditorComponent

        BatchEditor {
        }
    }

    Loader {
        id: pageLoader

        anchors.fill: parent
        active: false
        asynchronous: false
        onLoaded: {
            const item = pageLoader.item
            root.loadedPageSource = root.pageSource
            root.attachBatchEditor(item)
            if (App.activeDialog !== undefined && App.activeDialog.length > 0)
                root.focusAfterDialog = true
            if (App.mobileSidebarOpen)
                root.focusAfterDrawer = true
            pageFocusTimer.restart()
        }
    }

    Connections {
        target: App

        function onActiveDialogChanged() {
            if (root.teardownStarted || App.activeDialog.length > 0 || !root.focusAfterDialog)
                return
            root.focusAfterDialog = false
            pageFocusTimer.restart()
        }

        function onMobileSidebarOpenChanged() {
            if (root.teardownStarted || App.mobileSidebarOpen || !root.focusAfterDrawer)
                return
            root.focusAfterDrawer = false
            pageFocusTimer.restart()
        }
    }

    Timer {
        id: pageFocusTimer

        interval: 0
        repeat: false
        onTriggered: root.focusLoadedPage(pageLoader.item)
    }
}
