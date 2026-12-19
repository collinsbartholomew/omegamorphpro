import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window

Dialog {
    id: root

    property string dialogId: "idle-disconnect"
    property Item focusReturnItem: null
    property Item previousFocusItem: null
    property var initialFocusTimer: Timer {
        property Item targetItem: null
        interval: 0
        repeat: false
        onTriggered: {
            const item = targetItem;
            targetItem = null;
            if (root.opened && item && item.visible && item.enabled)
                item.forceActiveFocus();
        }
    }
    property var returnFocusTimer: Timer {
        property Item targetItem: null
        interval: 0
        repeat: false
        onTriggered: {
            const item = targetItem;
            targetItem = null;
            if (App.activeDialog.length > 0)
                return;
            if (item && item.visible && item.enabled && item.Window.window)
                item.forceActiveFocus();
        }
    }
    readonly property int secondsRemaining: Session.idleConfirmationOpen ? Math.max(0, Math.min(30, Session.idleSecondsRemaining)) : 30
    readonly property real dialogAvailableWidth: Overlay.overlay ? Overlay.overlay.width : (parent ? parent.width : Metrics.windowWidth)
    readonly property real dialogAvailableHeight: Overlay.overlay ? Overlay.overlay.height : (parent ? parent.height : Metrics.windowHeight)
    readonly property bool compact: root.dialogAvailableWidth < Metrics.breakpointSm
    readonly property string countdownText: qsTr("YOUR SESSION WILL DISCONNECT IN %1 SECONDS DUE TO INACTIVITY. THIS HELPS PREVENT UNNECESSARY CREDIT USAGE.").arg(root.secondsRemaining)

    signal confirmed

    modal: true
    closePolicy: Popup.NoAutoClose
    anchors.centerIn: Overlay.overlay ? Overlay.overlay : parent
    width: Math.min(512, Math.max(1, root.dialogAvailableWidth - Metrics.spacing2xl))
    height: Math.max(1, Math.min(implicitHeight, Math.max(1, root.dialogAvailableHeight - Metrics.spacing2xl)))
    padding: Metrics.spacingXl
    Overlay.modal: Rectangle {
        color: Colors.scrimSoft
    }

    function syncDialog() {
        if (Session.idleConfirmationOpen || App.activeDialog === root.dialogId) {
            if (!root.opened)
                root.open();
        } else if (root.opened) {
            root.close();
        }
    }

    function stayActive() {
        Session.confirmActive();
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId);
        root.close();
        root.confirmed();
    }

    onAboutToShow: {
        returnFocusTimer.stop();
        returnFocusTimer.targetItem = null;
        root.previousFocusItem = root.focusReturnItem;
        if (!root.previousFocusItem && flick.Window.window)
            root.previousFocusItem = flick.Window.window.activeFocusItem;
    }
    onOpened: {
        initialFocusTimer.targetItem = stayActiveButton;
        initialFocusTimer.restart();
    }
    onClosed: {
        initialFocusTimer.stop();
        initialFocusTimer.targetItem = null;
        const item = root.focusReturnItem ? root.focusReturnItem : root.previousFocusItem;
        root.previousFocusItem = null;
        returnFocusTimer.targetItem = item;
        if (item)
            returnFocusTimer.restart();
    }
    Component.onCompleted: root.syncDialog()

    Connections {
        target: App
        function onActiveDialogChanged() {
            root.syncDialog();
        }
    }

    Connections {
        target: Session
        function onIdleConfirmationChanged() {
            root.syncDialog();
        }
        function onActiveChanged() {
            if (!Session.active && root.opened)
                root.close();
        }
    }

    background: Rectangle {
        color: Colors.popover
        border.color: Colors.border
        border.width: Metrics.borderWidth
        radius: Metrics.radiusBase
        clip: true

        // Hex-tech corner frame (signature motif from the original panels).
        CornerTicks {
            anchors.fill: parent
            inset: Metrics.spacingMd
            tickSize: 10
            thickness: 1
            color: Qt.rgba(Colors.accent.r, Colors.accent.g, Colors.accent.b, 0.4)
            Accessible.ignored: true
        }
    }

    contentItem: Item {
        id: dialogContent

        focus: true
        Keys.onEscapePressed: function (event) {
            event.accepted = true;
        }
        Accessible.role: Accessible.Dialog
        Accessible.name: qsTr("ARE YOU STILL THERE?")
        Accessible.description: root.countdownText
        Accessible.focusable: true
        implicitHeight: Math.min(dialogColumn.implicitHeight, Math.max(1, root.dialogAvailableHeight - Metrics.spacing2xl - root.topPadding - root.bottomPadding))
        clip: true

        ColumnLayout {
            id: dialogColumn

            anchors.fill: parent
            spacing: Metrics.spacingLg

            Flickable {
                id: flick

                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredHeight: bodyColumn.implicitHeight
                implicitHeight: bodyColumn.implicitHeight
                contentWidth: width
                contentHeight: bodyColumn.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                interactive: contentHeight > height
                ScrollBar.vertical: StyledScrollBar {}

                ColumnLayout {
                    id: bodyColumn

                    width: flick.width
                    spacing: Metrics.spacingLg

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacingSm

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("ARE YOU STILL THERE?")
                            color: Colors.foreground
                                font: Theme.fontTitle
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WrapAnywhere
                            Accessible.role: Accessible.Heading
                            Accessible.name: text
                            textFormat: Text.PlainText
                        }

                        Flow {
                            Layout.fillWidth: true
                            Layout.preferredHeight: implicitHeight
                            spacing: Metrics.spacingNone

                            Text {
                                width: Math.min(implicitWidth, parent.width)
                                height: Math.max(Metrics.badgeHeight, implicitHeight)
                                text: qsTr("YOUR SESSION WILL DISCONNECT IN ")
                                color: Colors.mutedForeground
                                font: Theme.fontBody
                                verticalAlignment: Text.AlignVCenter
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                            }

                            Text {
                                width: Math.min(implicitWidth, parent.width)
                                height: Math.max(Metrics.badgeHeight, implicitHeight)
                                text: root.secondsRemaining
                                color: Colors.mutedForeground
                                font.family: Theme.fontBody.family
                                font.pixelSize: Theme.fontBody.pixelSize
                                font.weight: Theme.fontWeightSemibold
                                verticalAlignment: Text.AlignVCenter
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                            }

                            Text {
                                width: Math.min(implicitWidth, parent.width)
                                height: Math.max(Metrics.badgeHeight, implicitHeight)
                                text: qsTr(" SECONDS DUE TO INACTIVITY. ")
                                color: Colors.mutedForeground
                                font: Theme.fontBody
                                verticalAlignment: Text.AlignVCenter
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                            }

                            Text {
                                width: Math.min(implicitWidth, parent.width)
                                height: Math.max(Metrics.badgeHeight, implicitHeight)
                                text: qsTr("THIS HELPS PREVENT UNNECESSARY CREDIT USAGE.")
                                color: Colors.mutedForeground
                                font: Theme.fontBody
                                verticalAlignment: Text.AlignVCenter
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                            }
                        }
                    }
                }
            }

            Item {
                Layout.fillWidth: true
                implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.rowHeightCompact

                Button {
                    id: stayActiveButton

                    x: root.compact ? 0 : parent.width - width
                    width: root.compact ? parent.width : Math.min(parent.width, Math.max(116, stayActiveText.implicitWidth + Metrics.spacing2xl))
                    height: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.rowHeightCompact
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("YES, I'M HERE")
                    Accessible.description: root.countdownText
                    KeyNavigation.tab: stayActiveButton
                    KeyNavigation.backtab: stayActiveButton
                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat && stayActiveButton.enabled)
                            stayActiveButton.clicked();
                        event.accepted = stayActiveButton.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat && stayActiveButton.enabled)
                            stayActiveButton.clicked();
                        event.accepted = stayActiveButton.enabled;
                    }
                    onClicked: root.stayActive()

                    background: Rectangle {
                        radius: Metrics.radiusFull
                        color: stayActiveButton.pressed ? Colors.accent : (stayActiveButton.hovered ? Colors.whiteMuted : Colors.accent)
                        border.color: stayActiveButton.activeFocus ? Colors.foreground : Colors.accent
                        border.width: stayActiveButton.activeFocus ? Metrics.borderWidthStrong2 : 0
                    }

                    contentItem: Text {
                        id: stayActiveText
                        text: qsTr("YES, I'M HERE")
                        color: Colors.textOnAccent
                        font.family: Theme.fontBody.family
                        font.pixelSize: Theme.fontBody.pixelSize
                        font.weight: Theme.fontWeightMedium
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                    }
                }
            }
        }
    }
}
