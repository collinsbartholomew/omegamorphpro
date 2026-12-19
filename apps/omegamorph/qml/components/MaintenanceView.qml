import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import QtQuick.Window

Item {
    id: root

    readonly property bool maintenanceActive: App.maintenanceMode
    readonly property string messageText: String(App.maintenanceMessage).trim().length > 0
            ? String(App.maintenanceMessage).trim()
            : qsTr("OMEGAMORPH IS TEMPORARILY UNAVAILABLE. PLEASE TRY AGAIN LATER.")
    readonly property string untilText: String(App.maintenanceUntil).trim()
    property Item previousFocusItem: null
    property var initialFocusTimer: Timer {
        property Item targetItem: null
        interval: 0
        repeat: false
        onTriggered: {
            const item = targetItem
            targetItem = null
            if (root.maintenanceActive && item && item.visible && item.enabled)
                item.forceActiveFocus()
        }
    }
    property var returnFocusTimer: Timer {
        property Item targetItem: null
        interval: 0
        repeat: false
        onTriggered: {
            const item = targetItem
            targetItem = null
            if (item && item.visible && item.enabled && item.Window.window)
                item.forceActiveFocus()
        }
    }

    function containsItem(item) {
        for (let current = item; current !== null && current !== undefined; current = current.parent) {
            if (current === root)
                return true
        }
        return false
    }

    function captureFocus() {
        const window = root.Window.window
        const activeItem = window ? window.activeFocusItem : null
        if (activeItem && !root.containsItem(activeItem))
            root.previousFocusItem = activeItem
    }

    function scheduleQuitFocus() {
        initialFocusTimer.targetItem = quitButton
        initialFocusTimer.restart()
    }

    objectName: "maintenanceView"
    anchors.fill: parent
    visible: root.maintenanceActive
    enabled: root.maintenanceActive
    z: Theme.zLock
    focus: root.maintenanceActive
    Accessible.role: Accessible.Dialog
    Accessible.name: qsTr("MAINTENANCE IN PROGRESS")
    Accessible.description: root.untilText.length > 0
            ? qsTr("%1 EXPECTED AVAILABILITY: %2").arg(root.messageText, root.untilText)
            : root.messageText
    Accessible.focusable: root.maintenanceActive
    Accessible.ignored: !root.maintenanceActive
    Keys.onEscapePressed: function(event) {
        event.accepted = true
    }
    onMaintenanceActiveChanged: {
        if (root.maintenanceActive) {
            returnFocusTimer.stop()
            returnFocusTimer.targetItem = null
            root.captureFocus()
            root.scheduleQuitFocus()
        } else {
            initialFocusTimer.stop()
            initialFocusTimer.targetItem = null
            const item = root.previousFocusItem
            root.previousFocusItem = null
            returnFocusTimer.targetItem = item
            if (item)
                returnFocusTimer.restart()
        }
    }
    Component.onCompleted: {
        if (root.maintenanceActive) {
            root.captureFocus()
            root.scheduleQuitFocus()
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Colors.background
        Accessible.ignored: true
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        hoverEnabled: true
        onPressed: function(mouse) {
            mouse.accepted = true
        }
        onWheel: function(wheel) {
            wheel.accepted = true
        }
        Accessible.ignored: true
    }

    Flickable {
        id: flickable

        anchors.fill: parent
        contentWidth: width
        contentHeight: Math.max(height, layout.implicitHeight + 2 * Metrics.spacingXl)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        Controls.ScrollBar.vertical: StyledScrollBar {
            id: maintenanceScrollBar

            thin: true
            accessibleName: qsTr("MAINTENANCE MESSAGE SCROLL BAR")
            KeyNavigation.tab: quitButton
            KeyNavigation.backtab: quitButton
        }

        ColumnLayout {
            id: layout

            x: Math.max(Metrics.spacingXl, (flickable.width - width) / 2)
            y: Math.max(Metrics.spacingXl, (flickable.height - implicitHeight) / 2)
            width: Math.min(Metrics.contentWidthNarrow, Math.max(0, flickable.width - 2 * Metrics.spacingXl))
            spacing: Metrics.spacingLg

            Text {
                Layout.fillWidth: true
                text: qsTr("MAINTENANCE IN PROGRESS")
                color: Colors.foreground
                font: Theme.fontHeadline
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.role: Accessible.Heading
                Accessible.name: text
            }

            Text {
                Layout.fillWidth: true
                text: root.messageText
                color: Colors.mutedForeground
                font: Theme.fontBody
                lineHeight: 1.4
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Text {
                Layout.fillWidth: true
                visible: root.untilText.length > 0
                text: qsTr("EXPECTED AVAILABILITY: %1").arg(root.untilText)
                color: Colors.mutedForeground
                font: Theme.fontBody
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            SecondaryButton {
                id: quitButton

                objectName: "maintenanceQuitButton"
                Layout.fillWidth: true
                Layout.minimumHeight: Metrics.minimumTouchTarget
                text: qsTr("QUIT OMEGAMORPH")
                KeyNavigation.tab: maintenanceScrollBar.activeFocusOnTab ? maintenanceScrollBar : quitButton
                KeyNavigation.backtab: maintenanceScrollBar.activeFocusOnTab ? maintenanceScrollBar : quitButton
                onClicked: App.quitApp()
            }
        }
    }

}
