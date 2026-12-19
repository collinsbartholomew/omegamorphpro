import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window

Dialog {
    id: root

    property string dialogId: "deepfake-disclosure"
    property bool acknowledged: Config.value("session/deepfakeDisclosureAcknowledged", false) === true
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
            if (root.opened && item && item.visible && item.enabled) {
                item.forceActiveFocus();
                flick.ensureVisible(item);
            }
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
        if (App.activeDialog === root.dialogId) {
            if (root.acknowledged) {
                App.closeDialog(root.dialogId);
                return;
            }
            if (!root.opened)
                root.open();
        } else if (root.opened) {
            root.close();
        }
    }

    function acknowledge() {
        if (!acknowledgement.checked)
            return;
        if (!Config.setValue("session/deepfakeDisclosureAcknowledged", true))
            return;
        root.acknowledged = true;
        root.accept();
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId);
    }

    onAboutToShow: {
        returnFocusTimer.stop();
        returnFocusTimer.targetItem = null;
        root.previousFocusItem = root.focusReturnItem;
        if (!root.previousFocusItem && flick.Window.window)
            root.previousFocusItem = flick.Window.window.activeFocusItem;
    }
    onOpened: {
        acknowledgement.checked = false;
        initialFocusTimer.targetItem = acknowledgement;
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
    Component.onCompleted: {
        if (App.activeDialog === root.dialogId)
            root.syncDialog();
        else if (root.autoPresent && !root.acknowledged && App.activeDialog.length === 0)
            root.open();
    }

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
        Accessible.name: qsTr("DEEPFAKE DISCLOSURE NOTICE")
        Accessible.description: qsTr("ACKNOWLEDGEMENT IS REQUIRED BEFORE CONTINUING.")
        Accessible.focusable: true
        implicitHeight: Math.min(dialogColumn.implicitHeight, Math.max(1, root.dialogAvailableHeight - Metrics.spacing2xl - root.topPadding - root.bottomPadding))
        clip: true

        ColumnLayout {
            id: dialogColumn

            anchors.fill: parent
            spacing: Metrics.spacingLg

            Flickable {
                id: flick

                function ensureVisible(item) {
                    if (!item || contentHeight <= height)
                        return;
                    const point = item.mapToItem(flick, 0, 0);
                    if (point.y < 0)
                        contentY = Math.max(0, contentY + point.y);
                    else if (point.y + item.height > height)
                        contentY = Math.min(contentHeight - height, contentY + point.y + item.height - height);
                }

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
                            text: qsTr("DEEPFAKE DISCLOSURE NOTICE")
                            color: Colors.foreground
                            font: Theme.fontTitle
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WrapAnywhere
                            Accessible.role: Accessible.Heading
                            Accessible.name: text
                            textFormat: Text.PlainText
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("STARTING 2 AUGUST 2026, APPLICABLE LAW MAY REQUIRE DISCLOSURE WHEN AI-GENERATED OR MANIPULATED IMAGE, AUDIO OR VIDEO CONTENT CONSTITUTES A DEEPFAKE.")
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacingLg

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("DEEPFAKE CONTENT GENERALLY MEANS REALISTIC AI-GENERATED OR MANIPULATED CONTENT THAT RESEMBLES AN EXISTING PERSON, OBJECT, PLACE, ORGANIZATION OR EVENT AND COULD APPEAR AUTHENTIC OR TRUTHFUL.")
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("YOU ARE RESPONSIBLE FOR DETERMINING AND APPLYING ANY DISCLOSURE REQUIRED FOR YOUR CONTENT. DO NOT REMOVE, HIDE OR INTERFERE WITH ANY AI LABEL, WATERMARK OR MACHINE-READABLE MARKER APPLIED BY OMEGAMORPH.")
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Metrics.spacingMd

                            CheckBox {
                                id: acknowledgement

                                Layout.alignment: Qt.AlignTop
                                Layout.topMargin: Metrics.spacing2xs
                                implicitWidth: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                                implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                                padding: 0
                                spacing: Metrics.spacingNone
                                activeFocusOnTab: true
                                onActiveFocusChanged: {
                                    if (activeFocus)
                                        flick.ensureVisible(acknowledgement);
                                }
                                Accessible.name: qsTr("I ACKNOWLEDGE THIS NOTICE.")
                                KeyNavigation.tab: acceptButton
                                KeyNavigation.backtab: acceptButton

                                indicator: Rectangle {
                                    anchors.centerIn: parent
                                    width: Metrics.iconSm
                                    height: Metrics.iconSm
                                    radius: Metrics.radiusSm
                                    color: acknowledgement.checked ? Colors.primary : Colors.background
                                    border.color: acknowledgement.activeFocus ? Colors.accent : (acknowledgement.checked ? Colors.primary : Colors.inputBorder)
                                    border.width: acknowledgement.activeFocus ? Metrics.borderWidthStrong2 : Metrics.borderWidth

                                    Text {
                                        anchors.centerIn: parent
                                        visible: acknowledgement.checked
                                        text: "✓"
                                        color: Colors.textOnPrimary
                                        font.family: Theme.fontBody.family
                                        font.pixelSize: Theme.fontSizeBody
                                        font.weight: Theme.fontWeightMedium
                                        Accessible.ignored: true
                                        textFormat: Text.PlainText
                                    }
                                }

                                contentItem: Item {
                                    implicitWidth: 0
                                    implicitHeight: 0
                                }
                            }

                            Flow {
                                Layout.fillWidth: true
                                Layout.preferredHeight: implicitHeight
                                spacing: Metrics.spacingNone

                                Text {
                                    width: Math.min(implicitWidth, parent.width)
                                    height: Math.max(Metrics.badgeHeight, implicitHeight)
                                    text: qsTr("I ACKNOWLEDGE THIS NOTICE")
                                    color: Colors.foreground
                                    Accessible.ignored: true
                                    font: Theme.fontBody
                                    verticalAlignment: Text.AlignVCenter
                                    wrapMode: Text.WordWrap
                                    textFormat: Text.PlainText
                                }

                                Text {
                                    width: Math.min(implicitWidth, parent.width)
                                    height: Math.max(Metrics.badgeHeight, implicitHeight)
                                    text: qsTr(".")
                                    color: Colors.foreground
                                    Accessible.ignored: true
                                    font: Theme.fontBody
                                    verticalAlignment: Text.AlignVCenter
                                    wrapMode: Text.WordWrap
                                    textFormat: Text.PlainText
                                }
                            }
                        }
                    }
                }
            }

            Item {
                Layout.fillWidth: true
                implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.rowHeightCompact

                Button {
                    id: acceptButton

                    x: root.compact ? 0 : parent.width - width
                    width: root.compact ? parent.width : Math.min(parent.width, Math.max(156, acceptText.implicitWidth + Metrics.spacing2xl))
                    height: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.rowHeightCompact
                    enabled: acknowledgement.checked
                    opacity: enabled ? 1 : Theme.disabledOpacity
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("ACCEPT AND CONTINUE")
                    KeyNavigation.tab: acknowledgement
                    KeyNavigation.backtab: acknowledgement
                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat && acceptButton.enabled) {
                            root.acknowledge();
                            event.accepted = true;
                        } else {
                            event.accepted = acceptButton.enabled;
                        }
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat && acceptButton.enabled) {
                            root.acknowledge();
                            event.accepted = true;
                        } else {
                            event.accepted = acceptButton.enabled;
                        }
                    }
                    onClicked: root.acknowledge()

                    background: Rectangle {
                        radius: Metrics.radiusFull
                        color: acceptButton.pressed ? Colors.accent : (acceptButton.hovered ? Colors.whiteMuted : Colors.accent)
                        border.color: acceptButton.activeFocus ? Colors.foreground : Colors.accent
                        border.width: acceptButton.activeFocus ? Metrics.borderWidthStrong2 : 0
                    }

                    contentItem: Text {
                        id: acceptText
                        text: qsTr("ACCEPT AND CONTINUE")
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
