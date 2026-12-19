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
    Accessible.name: qsTr("NAVIGATION")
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

    // Escape belongs to the drawer as a whole so a focused panel, scrim, or
    // destination all dismiss it through the shell's single escape funnel.
    Keys.onEscapePressed: function(event) {
        App.requestEscape()
        event.accepted = true
    }

    Rectangle {
        id: scrim

        anchors.fill: parent
        visible: root.open && root.mobile
        color: Colors.scrimSoft

        MouseArea {
            anchors.fill: parent
            enabled: root.open && root.mobile
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("CLOSE NAVIGATION")
            Accessible.onPressAction: App.closeMobileSidebar()
            onClicked: App.closeMobileSidebar()
        }
    }

    Rectangle {
        id: panel

        width: Math.max(0, Math.min(Metrics.drawerWidthCompact, root.width - Platform.safeAreaInsets.left - Platform.safeAreaInsets.right))
        height: Math.max(0, root.height - Platform.safeAreaInsets.top - Platform.safeAreaInsets.bottom)
        x: root.open ? Platform.safeAreaInsets.left : Platform.safeAreaInsets.left - width
        y: Platform.safeAreaInsets.top
        color: Colors.sidebar
        Accessible.ignored: !root.open || !root.mobile

        // Hex-tech corner frame (signature motif from the original drawer).
        CornerTicks {
            anchors.fill: parent
            inset: Metrics.spacingMd
            tickSize: 10
            thickness: 1
            color: Qt.rgba(Colors.accent.r, Colors.accent.g, Colors.accent.b, 0.4)
            z: Theme.zSticky
            Accessible.ignored: true
        }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            Accessible.ignored: true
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
        }

        Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            width: Metrics.dividerHeight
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
