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

    signal termsRequested
    signal acceptableUseRequested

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
    }

    contentItem: Item {
        id: dialogContent

        focus: true
        Keys.onEscapePressed: function (event) {
            event.accepted = true;
        }
        Accessible.role: Accessible.Dialog
        Accessible.name: qsTr("Deepfake disclosure notice")
        Accessible.description: qsTr("Acknowledgement is required before continuing.")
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
                            text: qsTr("Deepfake disclosure notice")
                            color: Colors.foreground
                            font: Theme.fontTitle
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WrapAnywhere
                            Accessible.role: Accessible.Heading
                            Accessible.name: text
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Starting 2 August 2026, applicable law may require disclosure when AI-generated or manipulated image, audio or video content constitutes a deepfake.")
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WordWrap
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacingLg

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Deepfake content generally means realistic AI-generated or manipulated content that resembles an existing person, object, place, organization or event and could appear authentic or truthful.")
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WordWrap
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("You are responsible for determining and applying any disclosure required for your content. Do not remove, hide or interfere with any AI label, watermark or machine-readable marker applied by OmegaMorph.")
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WordWrap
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
                                Accessible.name: qsTr("I acknowledge this notice and agree to the updated Terms of Service and Acceptable Use Policy.")
                                KeyNavigation.tab: termsLink
                                KeyNavigation.backtab: acceptButton.enabled ? acceptButton : policyLink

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
                                    text: qsTr("I acknowledge this notice ")
                                    color: Colors.foreground
                                    Accessible.ignored: true
                                    font: Theme.fontBody
                                    verticalAlignment: Text.AlignVCenter
                                    wrapMode: Text.WordWrap
                                }

                                Text {
                                    width: Math.min(implicitWidth, parent.width)
                                    height: Math.max(Metrics.badgeHeight, implicitHeight)
                                    text: qsTr("and agree to the updated ")
                                    color: Colors.foreground
                                    Accessible.ignored: true
                                    font: Theme.fontBody
                                    verticalAlignment: Text.AlignVCenter
                                    wrapMode: Text.WordWrap
                                }

                                AbstractButton {
                                    id: termsLink

                                    implicitWidth: Math.min(termsText.implicitWidth, parent.width)
                                    implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                                    width: Math.min(implicitWidth, parent.width)
                                    height: implicitHeight
                                    padding: 0
                                    activeFocusOnTab: true
                                    onActiveFocusChanged: {
                                        if (activeFocus)
                                            flick.ensureVisible(termsLink);
                                    }
                                    Accessible.role: Accessible.Link
                                    Accessible.name: qsTr("Terms of Service")
                                    KeyNavigation.tab: policyLink
                                    KeyNavigation.backtab: acknowledgement
                                    Keys.onReturnPressed: function(event) {
                                        if (!event.isAutoRepeat && termsLink.enabled)
                                            termsLink.clicked();
                                        event.accepted = termsLink.enabled;
                                    }
                                    Keys.onEnterPressed: function(event) {
                                        if (!event.isAutoRepeat && termsLink.enabled)
                                            termsLink.clicked();
                                        event.accepted = termsLink.enabled;
                                    }
                                    onClicked: root.termsRequested()

                                    background: Rectangle {
                                        color: Colors.transparent
                                        border.color: Colors.accent
                                        border.width: termsLink.activeFocus ? Metrics.borderWidth : 0
                                        radius: Metrics.radiusXs
                                    }

                                    contentItem: Text {
                                        id: termsText
                                        text: qsTr("Terms of Service")
                                        color: Colors.foreground
                                        font.family: Theme.fontBody.family
                                        font.pixelSize: Theme.fontBody.pixelSize
                                        font.weight: Theme.fontBody.weight
                                        font.underline: true
                                        verticalAlignment: Text.AlignVCenter
                                        elide: Text.ElideRight
                                    }
                                }

                                Text {
                                    width: Math.min(implicitWidth, parent.width)
                                    height: Math.max(Metrics.badgeHeight, implicitHeight)
                                    text: qsTr(" and ")
                                    color: Colors.foreground
                                    Accessible.ignored: true
                                    font: Theme.fontBody
                                    verticalAlignment: Text.AlignVCenter
                                    wrapMode: Text.WordWrap
                                }

                                AbstractButton {
                                    id: policyLink

                                    implicitWidth: Math.min(policyText.implicitWidth, parent.width)
                                    implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                                    width: Math.min(implicitWidth, parent.width)
                                    height: implicitHeight
                                    padding: 0
                                    activeFocusOnTab: true
                                    onActiveFocusChanged: {
                                        if (activeFocus)
                                            flick.ensureVisible(policyLink);
                                    }
                                    Accessible.role: Accessible.Link
                                    Accessible.name: qsTr("Acceptable Use Policy")
                                    KeyNavigation.tab: acceptButton.enabled ? acceptButton : acknowledgement
                                    KeyNavigation.backtab: termsLink
                                    onClicked: root.acceptableUseRequested()

                                    background: Rectangle {
                                        color: Colors.transparent
                                        border.color: Colors.accent
                                        border.width: policyLink.activeFocus ? Metrics.borderWidth : 0
                                        radius: Metrics.radiusXs
                                    }

                                    contentItem: Text {
                                        id: policyText
                                        text: qsTr("Acceptable Use Policy")
                                        color: Colors.foreground
                                        font.family: Theme.fontBody.family
                                        font.pixelSize: Theme.fontBody.pixelSize
                                        font.weight: Theme.fontBody.weight
                                        font.underline: true
                                        verticalAlignment: Text.AlignVCenter
                                        elide: Text.ElideRight
                                    }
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
                    Accessible.name: qsTr("Accept and continue")
                    KeyNavigation.tab: acknowledgement
                    KeyNavigation.backtab: policyLink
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
                        text: qsTr("Accept and continue")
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
