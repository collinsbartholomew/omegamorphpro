import OmegaMorph
import QtMultimedia
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window

Dialog {
    id: root

    objectName: "watermarkDialog"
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
    readonly property string requestStatus: {
        if (!root.status)
            return "";
        const request = root.status.request;
        if (request !== undefined && request !== null && request.status !== undefined && request.status !== null)
            return String(request.status).trim().toLowerCase();
        if (root.status.requestStatus !== undefined && root.status.requestStatus !== null)
            return String(root.status.requestStatus).trim().toLowerCase();
        return "";
    }
    readonly property bool grandfathered: root.boolValue(root.status ? root.status.grandfathered : false)
    readonly property bool watermarkActive: root.boolValue(root.status ? root.status.active : false)
    readonly property bool statusLoading: root.loading || root.boolValue(root.status ? root.status.isLoading : false)
    readonly property bool requestPending: root.requestStatus === "pending"
    readonly property bool requestDeclined: root.requestStatus === "declined"
    readonly property bool requestRevoked: root.requestStatus === "revoked"
    readonly property bool requestResolved: root.requestPending || root.requestDeclined || root.requestRevoked
    // Mirrors the upstream five-state disclosure: grandfathered wins over the
    // request status, then pending / declined / revoked, then the default
    // watermark-active state.
    readonly property string watermarkState: root.grandfathered
            ? "grandfathered"
            : root.requestPending ? "pending"
            : root.requestDeclined ? "declined"
            : root.requestRevoked ? "revoked"
            : "active"
    readonly property string titleText: root.grandfathered
            ? qsTr("WATERMARK TURNS ON JUNE 8, 2026")
            : root.requestPending ? qsTr("WATERMARK REMOVAL REQUEST UNDER REVIEW.")
            : root.requestDeclined ? qsTr("YOUR WATERMARK REMOVAL REQUEST WAS DECLINED.")
            : root.requestRevoked ? qsTr("YOUR WATERMARK REMOVAL WAS REVOKED.")
            : qsTr("YOUR REALTIME OUTPUT CARRIES A WATERMARK")
    readonly property string descriptionText: root.grandfathered
            ? qsTr("STARTING JUNE 8, 2026, OMEGAMORPH'S \"AI GENERATED\" WATERMARK APPLIES TO NEW REALTIME SESSIONS. YOU CAN APPLY FOR REMOVAL NOW TO SKIP IT.")
            : root.requestPending ? qsTr("WE'LL LET YOU KNOW ONCE IT'S REVIEWED.")
            : root.requestDeclined ? qsTr("YOU CAN RESUBMIT WITH MORE DETAILS.")
            : root.requestRevoked ? qsTr("REAPPLY FOR REMOVAL IN A COUPLE OF CLICKS.")
            : qsTr("REALTIME OUTPUT FROM YOUR ACCOUNT IS MARKED WITH AN \"AI GENERATED\" LABEL IN THE CORNERS. YOU CAN APPLY TO HAVE IT REMOVED.")
    readonly property string continueButtonText: root.grandfathered || root.requestResolved
            ? qsTr("GOT IT") : qsTr("CONTINUE WITH WATERMARK")
    readonly property string applyButtonText: root.requestPending
            ? qsTr("VIEW STATUS")
            : root.requestDeclined ? qsTr("RESUBMIT")
            : root.requestRevoked ? qsTr("REAPPLY")
            : root.grandfathered ? qsTr("APPLY NOW")
            : qsTr("APPLY TO REMOVE")
    readonly property string applyButtonDescription: root.grandfathered
            ? qsTr("APPLY NOW TO KEEP YOUR OUTPUT WATERMARK-FREE.")
            : root.watermarkActive && !root.requestResolved
              ? qsTr("APPLY FOR REMOVAL IN A COUPLE OF CLICKS.")
              : qsTr("OPENS THE CONTACT FORM SO OUR TEAM CAN REVIEW THIS REQUEST.")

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
        // No self-service watermark-removal endpoint exists in the backend
        // contract, so every apply / view / resubmit / reapply affordance hands
        // the request to the existing support flow instead of faking a result.
        App.openDialog("contact", { "topic": "watermark-removal" });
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
                            objectName: "watermarkTitle"
                            Layout.fillWidth: true
                            text: root.titleText
                            color: Colors.foreground
                                font: Theme.fontTitle
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WrapAnywhere
                            Accessible.role: Accessible.Heading
                            Accessible.name: text
                            textFormat: Text.PlainText
                        }

                        Text {
                            objectName: "watermarkDescription"
                            Layout.fillWidth: true
                            text: root.descriptionText
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            lineHeight: Theme.leadingNormal
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                        }
                    }

                    Item {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: Math.min(320, bodyColumn.width)
                        Layout.preferredHeight: width * 9 / 16
                        Accessible.role: Accessible.Graphic
                        Accessible.name: qsTr("WATERMARK EXAMPLE")
                        Accessible.description: qsTr("EXAMPLE REALTIME OUTPUT WITH AN AI GENERATED LABEL IN THE CORNER.")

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
                                    text: qsTr("AI GENERATED")
                                    color: Colors.whiteMuted
                                    Accessible.ignored: true
                                    font.family: Theme.fontSmall.family
                                    font.pixelSize: Theme.fontSizeSmall
                                    font.weight: Theme.fontWeightMedium
                                    font.letterSpacing: 0.25
                                    textFormat: Text.PlainText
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
                    Accessible.name: root.continueButtonText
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
                        text: root.continueButtonText
                        color: Colors.foreground
                        font.family: Theme.fontBody.family
                        font.pixelSize: Theme.fontBody.pixelSize
                        font.weight: Theme.fontWeightMedium
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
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
                    Accessible.name: root.applyButtonText
                    Accessible.description: root.applyButtonDescription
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
                        text: root.applyButtonText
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
