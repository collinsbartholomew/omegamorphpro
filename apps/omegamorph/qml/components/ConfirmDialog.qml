import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window

Dialog {
    id: root

    property string message: ""
    property string heading: ""
    readonly property string effectiveTitle: heading.length > 0 ? heading : qsTr("CONFIRM")
    property string confirmText: qsTr("CONFIRM")
    property string cancelText: qsTr("CANCEL")
    property bool destructive: false
    property bool busy: false
    property bool autoCloseOnConfirm: true
    property bool showCloseButton: true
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

    readonly property Item dialogHost: Overlay.overlay
    readonly property real maximumWidth: Math.max(0, (dialogHost ? dialogHost.width : Metrics.windowWidth) - Metrics.spacing2xl)
    readonly property real maximumHeight: Math.max(0, (dialogHost ? dialogHost.height : Metrics.windowHeight) - Metrics.spacing2xl)
    readonly property bool compactActions: width < 480

    signal confirmed
    signal cancelled

    function announceError(message) {
        if (dialogContent)
            dialogContent.announceError(message);
    }

    function requestConfirmation() {
        if (root.autoCloseOnConfirm)
            root.accept();
        else
            root.confirmed();
    }

    function activateFromKeyboard(button) {
        if (!button.enabled)
            return false;
        button.clicked();
        return true;
    }

    function scheduleInitialFocus() {
        initialFocusTimer.targetItem = cancelButton.enabled ? cancelButton : dialogContent;
        initialFocusTimer.restart();
    }

    modal: true
    focus: true
    closePolicy: root.busy ? Popup.NoAutoClose : Popup.CloseOnEscape
    anchors.centerIn: Overlay.overlay
    width: Math.min(512, maximumWidth)
    height: Math.max(0, Math.min(implicitHeight, maximumHeight))
    padding: Metrics.spacingXl
    standardButtons: Dialog.NoButton
    header: null

    Overlay.modal: Rectangle {
        color: Colors.scrimSoft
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

    onAboutToShow: {
        returnFocusTimer.stop();
        returnFocusTimer.targetItem = null;
        previousFocusItem = focusReturnItem;
        if (!previousFocusItem && dialogContent.Window.window)
            previousFocusItem = dialogContent.Window.window.activeFocusItem;
    }

    onOpened: root.scheduleInitialFocus()

    onBusyChanged: {
        if (root.opened)
            root.scheduleInitialFocus();
    }

    onClosed: {
        initialFocusTimer.stop();
        initialFocusTimer.targetItem = null;
        const item = focusReturnItem ? focusReturnItem : previousFocusItem;
        previousFocusItem = null;
        returnFocusTimer.targetItem = item;
        if (item)
            returnFocusTimer.restart();
    }

    onAccepted: root.confirmed()
    onRejected: root.cancelled()

    contentItem: Item {
        id: dialogContent

        function announceError(message) {
            if (message.length > 0)
                Accessible.announce(message, Accessible.Assertive);
        }

        focus: true
        Accessible.role: Accessible.Dialog
        Accessible.name: root.effectiveTitle
        Accessible.description: root.message
        Accessible.focusable: true
        implicitWidth: Metrics.dialogWidth
        implicitHeight: Math.min(contentColumn.implicitHeight, Math.max(0, root.maximumHeight - root.topPadding - root.bottomPadding))

        ColumnLayout {
            id: contentColumn

            anchors.fill: parent
            spacing: Metrics.spacingLg

            Flickable {
                id: scroller

                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredHeight: textColumn.implicitHeight
                implicitHeight: textColumn.implicitHeight
                contentWidth: width
                contentHeight: textColumn.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                flickableDirection: Flickable.VerticalFlick
                interactive: contentHeight > height
                ScrollBar.vertical: StyledScrollBar {
                    id: confirmScrollBar

                    KeyNavigation.tab: cancelButton.visible ? cancelButton : confirmButton
                    KeyNavigation.backtab: root.showCloseButton ? closeButton : confirmButton
                }

                ColumnLayout {
                    id: textColumn

                    width: scroller.width
                    spacing: Metrics.spacingSm

                    Text {
                        Layout.fillWidth: true
                        Layout.rightMargin: root.showCloseButton ? Metrics.minimumTouchTarget + Metrics.spacingSm : 0
                        text: root.effectiveTitle
                        color: Colors.foreground
                        font: Theme.fontTitle
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: root.message.length > 0
                        text: root.message
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        lineHeight: Theme.leadingNormal
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }
            }

            GridLayout {
                id: actionGrid

                Layout.fillWidth: root.compactActions
                Layout.alignment: root.compactActions ? Qt.AlignHCenter : Qt.AlignRight
                columns: root.compactActions ? 1 : 2
                columnSpacing: Metrics.spacingSm
                rowSpacing: Metrics.spacingSm

                Button {
                    id: cancelButton

                    visible: root.cancelText.length > 0
                    enabled: !root.busy
                    implicitWidth: Math.min(220, Math.max(88, cancelLabel.implicitWidth + Metrics.spacing2xl))
                    implicitHeight: Metrics.minimumTouchTarget
                    padding: 0
                    focusPolicy: Qt.StrongFocus
                    Layout.row: root.compactActions ? 1 : 0
                    Layout.column: 0
                    Layout.fillWidth: root.compactActions
                    Layout.preferredWidth: Math.min(cancelButton.implicitWidth, root.compactActions ? contentColumn.width : Math.max(0, (contentColumn.width - Metrics.spacingSm) / 2))
                    Layout.maximumWidth: root.compactActions ? contentColumn.width : Math.max(0, (contentColumn.width - Metrics.spacingSm) / 2)
                    Layout.minimumHeight: Metrics.minimumTouchTarget
                    KeyNavigation.tab: confirmButton
                    KeyNavigation.backtab: confirmScrollBar.activeFocusOnTab ? confirmScrollBar
                            : root.showCloseButton ? closeButton : confirmButton
                    Accessible.role: Accessible.Button
                    Accessible.name: root.cancelText

                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat)
                            event.accepted = root.activateFromKeyboard(cancelButton);
                        else
                            event.accepted = cancelButton.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat)
                            event.accepted = root.activateFromKeyboard(cancelButton);
                        else
                            event.accepted = cancelButton.enabled;
                    }

                    background: Rectangle {
                        color: !cancelButton.enabled ? Colors.mutedSurface : cancelButton.down || cancelButton.hovered ? Colors.secondary : Colors.background
                        border.color: cancelButton.activeFocus ? Colors.foreground : Colors.inputBorder
                        border.width: cancelButton.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                        radius: Metrics.radiusFull
                    }

                    contentItem: Text {
                        id: cancelLabel

                        text: root.cancelText
                        color: cancelButton.enabled ? Colors.foreground : Colors.mutedForeground
                        font: Theme.fontButton
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                    }

                    onClicked: root.reject()
                }

                Button {
                    id: confirmButton

                    enabled: !root.busy
                    implicitWidth: Math.min(220, Math.max(88, confirmLabel.implicitWidth + Metrics.spacing2xl))
                    implicitHeight: Metrics.minimumTouchTarget
                    padding: 0
                    focusPolicy: Qt.StrongFocus
                    Layout.row: 0
                    Layout.column: root.compactActions ? 0 : 1
                    Layout.fillWidth: root.compactActions
                    Layout.preferredWidth: Math.min(confirmButton.implicitWidth, root.compactActions ? contentColumn.width : Math.max(0, (contentColumn.width - Metrics.spacingSm) / 2))
                    Layout.maximumWidth: root.compactActions ? contentColumn.width : Math.max(0, (contentColumn.width - Metrics.spacingSm) / 2)
                    Layout.minimumHeight: Metrics.minimumTouchTarget
                    KeyNavigation.tab: root.showCloseButton ? closeButton
                            : confirmScrollBar.activeFocusOnTab ? confirmScrollBar : cancelButton
                    KeyNavigation.backtab: cancelButton
                    Accessible.role: Accessible.Button
                    Accessible.name: root.confirmText

                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat)
                            event.accepted = root.activateFromKeyboard(confirmButton);
                        else
                            event.accepted = confirmButton.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat)
                            event.accepted = root.activateFromKeyboard(confirmButton);
                        else
                            event.accepted = confirmButton.enabled;
                    }

                    background: Rectangle {
                        color: {
                            if (!confirmButton.enabled)
                                return Colors.mutedSurface;
                            if (root.destructive)
                                return (confirmButton.down || confirmButton.hovered ? Colors.destructiveStrongMuted : Colors.destructiveSoftMuted);
                            return confirmButton.down || confirmButton.hovered ? Colors.accentHover : Colors.accent;
                        }
                        border.color: confirmButton.activeFocus ? Colors.foreground : root.destructive ? Colors.destructive : Colors.accent
                        border.width: confirmButton.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                        radius: Metrics.radiusFull
                    }

                    contentItem: Text {
                        id: confirmLabel

                        text: root.confirmText
                        color: confirmButton.enabled ? root.destructive ? Colors.foreground : Colors.textOnAccent : Colors.mutedForeground
                        font: Theme.fontButton
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                    }

                    onClicked: root.requestConfirmation()
                }
            }
        }

        Button {
            id: closeButton

            visible: root.showCloseButton
            enabled: !root.busy
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: -Metrics.spacingSm
            anchors.rightMargin: 0
            width: Metrics.minimumTouchTarget
            height: Metrics.minimumTouchTarget
            padding: 0
            focusPolicy: Qt.StrongFocus
            KeyNavigation.tab: confirmScrollBar.activeFocusOnTab ? confirmScrollBar : cancelButton
            KeyNavigation.backtab: confirmButton
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("CLOSE")

            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat)
                    event.accepted = root.activateFromKeyboard(closeButton);
                else
                    event.accepted = closeButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat)
                    event.accepted = root.activateFromKeyboard(closeButton);
                else
                    event.accepted = closeButton.enabled;
            }

            background: Rectangle {
                color: closeButton.down || closeButton.hovered ? Colors.secondary : Colors.transparent
                border.color: closeButton.activeFocus ? Colors.foreground : Colors.transparent
                border.width: closeButton.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                radius: Metrics.radiusSm
            }

            contentItem: Item {
                implicitWidth: Metrics.iconSm
                implicitHeight: Metrics.iconSm

                Rectangle {
                    anchors.centerIn: parent
                    width: Metrics.iconSm
                    height: Metrics.borderWidthStrong
                    radius: Metrics.radiusXs
                    rotation: 45
                    color: closeButton.enabled ? Colors.mutedForeground : Colors.textDim
                }

                Rectangle {
                    anchors.centerIn: parent
                    width: Metrics.iconSm
                    height: Metrics.borderWidthStrong
                    radius: Metrics.radiusXs
                    rotation: -45
                    color: closeButton.enabled ? Colors.mutedForeground : Colors.textDim
                }
            }

            onClicked: root.reject()
        }
    }
}
