import OmegaMorph
import QtQuick

Item {
    id: root

    property bool open: App.mobileSidebarOpen
    property bool mobile: true
    property Item previousFocusItem: null

    function captureFocus() {
        if (App.activeDialog.length > 0)
            return
        if (!root.previousFocusItem && root.Window.window)
            root.previousFocusItem = root.Window.window.activeFocusItem
        initialFocusTimer.restart()
    }

    function completeClose() {
        initialFocusTimer.stop()
        const item = root.previousFocusItem
        if (App.activeDialog.length > 0)
            return
        root.previousFocusItem = null
        if (item && item.visible && item.enabled)
            item.forceActiveFocus(Qt.OtherFocusReason)
    }

    visible: root.mobile
    enabled: root.open && root.mobile
    clip: true
    Accessible.role: Accessible.Dialog
    Accessible.name: qsTr("Navigation")
    Accessible.ignored: !root.open || !root.mobile
    Accessible.focusable: root.open && root.mobile

    onOpenChanged: {
        if (root.open)
            root.captureFocus()
        else
            root.completeClose()
    }
    onMobileChanged: {
        if (!root.mobile) {
            initialFocusTimer.stop()
            root.previousFocusItem = null
        }
    }
    Component.onCompleted: {
        if (root.open)
            root.captureFocus()
    }
    Component.onDestruction: initialFocusTimer.stop()

    Rectangle {
        id: scrim

        anchors.fill: parent
        visible: root.open && root.mobile
        color: Colors.scrimSoft

        MouseArea {
            anchors.fill: parent
            enabled: root.open && root.mobile
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Close navigation")
            Accessible.onPressAction: App.closeMobileSidebar()
            onClicked: App.closeMobileSidebar()
        }
    }

    Rectangle {
        id: panel

        width: Math.max(0, Math.min(288, root.width - Platform.safeAreaInsets.left - Platform.safeAreaInsets.right))
        height: Math.max(0, root.height - Platform.safeAreaInsets.top - Platform.safeAreaInsets.bottom)
        x: root.open ? Platform.safeAreaInsets.left : Platform.safeAreaInsets.left - width
        y: Platform.safeAreaInsets.top
        color: Colors.sidebar
        Accessible.ignored: !root.open || !root.mobile

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onClicked: function(mouse) { mouse.accepted = true }
        }

        Sidebar {
            id: mobileSidebar

            anchors.fill: parent
            z: Theme.zRaised
            mobile: true
            collapsed: false
            currentRoute: App.currentRoute
            onCloseRequested: App.closeMobileSidebar()
            Keys.onEscapePressed: function(event) {
                App.closeMobileSidebar()
                event.accepted = true
            }
        }

        Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            width: 1
            color: Colors.border
            z: Theme.zSticky
        }
    }

    Timer {
        id: initialFocusTimer

        interval: 0
        repeat: false
        onTriggered: {
            if (root.open && root.mobile && App.activeDialog.length === 0)
                mobileSidebar.focusInitialItem()
        }
    }
}
