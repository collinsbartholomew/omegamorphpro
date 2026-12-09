import OmegaMorph
import QtMultimedia
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window

Dialog {
    id: root

    property string dialogId: "watermark-disclosure"
    property var status: App.dialogData
    property bool loading: false
    property bool acknowledged: Config.value("session/watermarkDisclosureAcknowledged", false) === true
    property bool autoPresent: true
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
    readonly property real dialogAvailableWidth: Overlay.overlay ? Overlay.overlay.width : (parent ? parent.width : Metrics.windowWidth)
    readonly property real dialogAvailableHeight: Overlay.overlay ? Overlay.overlay.height : (parent ? parent.height : Metrics.windowHeight)
    readonly property bool compact: root.dialogAvailableWidth < Metrics.breakpointSm
    readonly property real actionHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.rowHeightCompact
    readonly property bool grandfathered: root.boolValue(root.status ? root.status.grandfathered : false)
    readonly property bool watermarkActive: root.boolValue(root.status ? root.status.active : false)
    readonly property bool statusLoading: root.loading || root.boolValue(root.status ? root.status.isLoading : false)
    readonly property string titleText: root.grandfathered ? qsTr("Watermark turns on June 8, 2026") : qsTr("Your realtime output carries a watermark")
    readonly property string descriptionText: root.grandfathered ? qsTr("Starting June 8, 2026, OmegaMorph's \"AI generated\" watermark applies to new realtime sessions. You can apply for removal now to skip it.") : qsTr("Realtime output from your account is marked with an \"AI generated\" label in the corners. You can apply to have it removed.")

    signal applyRequested

    modal: true
    closePolicy: Popup.NoAutoClose
    anchors.centerIn: Overlay.overlay ? Overlay.overlay : parent
    width: Math.min(Metrics.dialogWidth, Math.max(1, root.dialogAvailableWidth - Metrics.spacing2xl))
    height: Math.max(1, Math.min(implicitHeight, Math.max(1, root.dialogAvailableHeight - Metrics.spacing2xl)))
    padding: Metrics.spacingXl
    Overlay.modal: Rectangle {
        color: Colors.scrimSoft
    }

    function boolValue(value) {
        return value === true || value === 1 || value === "1" || value === "true";
    }

    function textValue(value) {
        return value === undefined || value === null ? "" : String(value);
    }

    function exemptionResolved() {
        if (!root.status)
            return false;
        return root.textValue(root.status.exemptReason) === "approved";
    }

    function persistAcknowledgement() {
        if (root.acknowledged)
            return true;
        if (!Config.setValue("session/watermarkDisclosureAcknowledged", true))
            return false;
        root.acknowledged = true;
        return true;
    }

    function closeNativeDialog() {
        root.close();
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId);
    }

    function syncDialog() {
        if (App.activeDialog.length > 0 && App.activeDialog !== root.dialogId) {
            if (root.opened)
                root.close();
            return;
        }
        if (root.statusLoading)
            return;
        if (root.exemptionResolved()) {
            if (root.persistAcknowledgement())
                root.closeNativeDialog();
            return;
        }
        if (App.activeDialog === root.dialogId) {
            if (root.acknowledged) {
                App.closeDialog(root.dialogId);
                return;
            }
            if (!root.opened)
                root.open();
            return;
        }
        if (root.opened) {
            root.close();
            return;
        }
        if (root.autoPresent && !root.acknowledged && (root.watermarkActive || root.grandfathered) && App.activeDialog.length === 0)
            root.open();
    }

    function acknowledge() {
        if (root.statusLoading)
            return false;
        if (!root.persistAcknowledgement())
            return false;
        root.accept();
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId);
        return true;
    }

    function applyForRemoval() {
        if (!root.acknowledge())
            return;
        root.applyRequested();
        App.openDialog("contact");
    }

    onStatusChanged: root.syncDialog()
    onLoadingChanged: root.syncDialog()
    onStatusLoadingChanged: {
        if (root.opened && !root.statusLoading) {
            initialFocusTimer.targetItem = continueButton;
            initialFocusTimer.restart();
        }
    }
    onAboutToShow: {
        returnFocusTimer.stop();
        returnFocusTimer.targetItem = null;
        root.previousFocusItem = root.focusReturnItem;
        if (!root.previousFocusItem && dialogContent.Window.window)
            root.previousFocusItem = dialogContent.Window.window.activeFocusItem;
    }
    onOpened: {
        preview.play();
        initialFocusTimer.targetItem = continueButton;
        initialFocusTimer.restart();
    }
    onClosed: {
        preview.stop();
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

    background: Rectangle {
        color: Colors.popover
        border.color: Colors.border
        border.width: Metrics.borderWidth
        radius: Metrics.radiusBase
        clip: true
    }

    contentItem: Item {
        id: dialogContent

        focus: true
        Keys.onEscapePressed: function (event) {
            event.accepted = true;
        }
        Accessible.role: Accessible.Dialog
        Accessible.name: root.titleText
        Accessible.description: root.descriptionText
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
                            text: root.titleText
                            color: Colors.foreground
                                font: Theme.fontTitle
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WrapAnywhere
                            Accessible.role: Accessible.Heading
                            Accessible.name: text
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.descriptionText
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WordWrap
                        }
                    }

                    Item {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: Math.min(320, bodyColumn.width)
                        Layout.preferredHeight: width * 9 / 16
                        Accessible.role: Accessible.Graphic
                        Accessible.name: qsTr("Watermark example")
                        Accessible.description: qsTr("Example realtime output with an AI generated label in the corner.")

                        Rectangle {
                            anchors.fill: parent
                            color: Colors.black
                            border.color: Colors.border
                            border.width: Metrics.borderWidth
                            radius: Metrics.radiusMd
                            clip: true

                            Video {
                                id: preview
                                anchors.fill: parent
                                source: "qrc:/models/about/lucy-restyle/01.mp4"
                                loops: MediaPlayer.Infinite
                                muted: true
                                autoPlay: false
                                fillMode: VideoOutput.PreserveAspectCrop
                                Accessible.ignored: true
                            }

                            Rectangle {
                                x: Metrics.spacingSm
                                y: Metrics.spacingSm
                                width: watermarkText.implicitWidth + 2 * Metrics.spacingSm
                                height: Metrics.watermarkChipHeight
                                radius: Metrics.radiusMd - Metrics.radiusXs
                                color: Colors.blackSoftMuted
                                border.color: Colors.pressedOverlay
                                border.width: Metrics.borderWidth

                                Text {
                                    id: watermarkText
                                    anchors.centerIn: parent
                                    text: qsTr("AI generated")
                                    color: Colors.whiteMuted
                                    Accessible.ignored: true
                                    font.family: Theme.fontSmall.family
                                    font.pixelSize: Theme.fontSizeSmall
                                    font.weight: Theme.fontWeightMedium
                                    font.letterSpacing: 0.25
                                }
                            }
                        }
                    }
                }
            }

            Item {
                Layout.fillWidth: true
                implicitHeight: root.compact ? 2 * root.actionHeight + Metrics.spacingSm : root.actionHeight

                BusyIndicator {
                    anchors.centerIn: parent
                    visible: root.statusLoading
                    running: visible
                    size: Metrics.iconLg
                }

                Button {
                    id: continueButton

                    x: root.compact ? 0 : parent.width - applyButton.width - width - Metrics.spacingSm
                    y: root.compact ? root.actionHeight + Metrics.spacingSm : 0
                    width: root.compact ? parent.width : Math.min(Math.max(0, (parent.width - Metrics.spacingSm) / 2), Math.max(136, continueText.implicitWidth + Metrics.spacing2xl))
                    height: root.actionHeight
                    visible: !root.statusLoading
                    enabled: !root.statusLoading
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: root.grandfathered ? qsTr("Got it") : qsTr("Continue with watermark")
                    KeyNavigation.tab: applyButton
                    KeyNavigation.backtab: applyButton
                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat && continueButton.enabled)
                            continueButton.clicked();
                        event.accepted = continueButton.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat && continueButton.enabled)
                            continueButton.clicked();
                        event.accepted = continueButton.enabled;
                    }
                    onClicked: root.acknowledge()

                    background: Rectangle {
                        radius: Metrics.radiusFull
                        color: continueButton.hovered || continueButton.pressed ? Colors.mutedSurface : Colors.background
                        border.color: continueButton.activeFocus ? Colors.accent : Colors.inputBorder
                        border.width: continueButton.activeFocus ? Metrics.borderWidthStrong2 : Metrics.borderWidth
                    }

                    contentItem: Text {
                        id: continueText
                        text: root.grandfathered ? qsTr("Got it") : qsTr("Continue with watermark")
                        color: Colors.foreground
                        font.family: Theme.fontBody.family
                        font.pixelSize: Theme.fontBody.pixelSize
                        font.weight: Theme.fontWeightMedium
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                }

                Button {
                    id: applyButton

                    x: root.compact ? 0 : parent.width - width
                    y: 0
                    width: root.compact ? parent.width : Math.min(Math.max(0, (parent.width - Metrics.spacingSm) / 2), Math.max(116, applyText.implicitWidth + Metrics.spacing2xl))
                    height: root.actionHeight
                    visible: !root.statusLoading
                    enabled: !root.statusLoading
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: root.grandfathered ? qsTr("Apply now") : qsTr("Apply to remove")
                    KeyNavigation.tab: continueButton
                    KeyNavigation.backtab: continueButton
                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat && applyButton.enabled)
                            applyButton.clicked();
                        event.accepted = applyButton.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat && applyButton.enabled)
                            applyButton.clicked();
                        event.accepted = applyButton.enabled;
                    }
                    onClicked: root.applyForRemoval()

                    background: Rectangle {
                        radius: Metrics.radiusFull
                        color: applyButton.pressed ? Colors.accent : (applyButton.hovered ? Colors.whiteMuted : Colors.accent)
                        border.color: applyButton.activeFocus ? Colors.foreground : Colors.accent
                        border.width: applyButton.activeFocus ? Metrics.borderWidthStrong2 : 0
                    }

                    contentItem: Text {
                        id: applyText
                        text: root.grandfathered ? qsTr("Apply now") : qsTr("Apply to remove")
                        color: Colors.textOnAccent
                        font.family: Theme.fontBody.family
                        font.pixelSize: Theme.fontBody.pixelSize
                        font.weight: Theme.fontWeightMedium
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }
}
