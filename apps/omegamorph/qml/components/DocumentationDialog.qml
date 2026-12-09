pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import QtQuick.Window

Controls.Dialog {
    id: root

    property string dialogId: "documentation"
    property Item focusReturnItem: null
    property Item previousFocusItem: null
    property var initialFocusTimer: Timer {
        property Item targetItem: null
        interval: 0
        repeat: false
        onTriggered: {
            const item = targetItem
            targetItem = null
            if (root.opened && item && item.visible && item.enabled) {
                item.forceActiveFocus()
                flickable.ensureVisible(item)
            }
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
    readonly property real dialogAvailableWidth: Controls.Overlay.overlay ? Controls.Overlay.overlay.width : Metrics.windowWidth
    readonly property real dialogAvailableHeight: Controls.Overlay.overlay ? Controls.Overlay.overlay.height : Metrics.windowHeight

    function syncDialog() {
        if (App.activeDialog === root.dialogId) {
            if (!root.opened)
                root.open()
        } else if (root.opened) {
            root.close()
        }
    }

    function closeForNavigation() {
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId)
        root.close()
    }

    function openApiWorkspace() {
        root.closeForNavigation()
        App.openModel("lucy")
        App.setCurrentSurface("api")
    }

    function openLicenseManager() {
        root.closeForNavigation()
        App.openAccessKeys()
    }

    objectName: "documentationDialog"
    title: qsTr("Native API quickstart")
    modal: true
    focus: true
    closePolicy: Controls.Popup.CloseOnEscape
    anchors.centerIn: Controls.Overlay.overlay
    width: Math.min(Metrics.dialogWidthLarge, Math.max(1, root.dialogAvailableWidth - Metrics.spacing2xl))
    height: Math.max(1, Math.min(implicitHeight, root.dialogAvailableHeight - Metrics.spacing2xl))
    padding: Metrics.spacingXl
    standardButtons: Controls.Dialog.NoButton
    header: null
    Component.onCompleted: root.syncDialog()
    onAboutToShow: {
        returnFocusTimer.stop()
        returnFocusTimer.targetItem = null
        previousFocusItem = focusReturnItem
        if (!previousFocusItem && contentItem.Window.window)
            previousFocusItem = contentItem.Window.window.activeFocusItem
    }
    onOpened: {
        initialFocusTimer.targetItem = closeButton
        initialFocusTimer.restart()
    }
    onClosed: {
        initialFocusTimer.stop()
        initialFocusTimer.targetItem = null
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId)
        const item = focusReturnItem ? focusReturnItem : previousFocusItem
        previousFocusItem = null
        returnFocusTimer.targetItem = item
        if (item)
            returnFocusTimer.restart()
    }

    Controls.Overlay.modal: Rectangle {
        color: Colors.scrimSoft
    }

    background: Rectangle {
        color: Colors.popover
        border.color: Colors.border
        border.width: Metrics.borderWidth
        radius: Metrics.radiusBase
        clip: true
    }

    Connections {
        target: App
        function onActiveDialogChanged() {
            root.syncDialog()
        }
    }

    component GuideSection: ColumnLayout {
        id: section

        property string heading: ""
        property string body: ""
        property string code: ""

        spacing: Metrics.spacingSm
        Accessible.role: Accessible.Grouping
        Accessible.name: section.heading
        Accessible.description: section.body + (section.code.length > 0 ? "\n" + section.code : "")

        Text {
            Layout.fillWidth: true
            text: section.heading
            color: Colors.foreground
            font: Theme.fontTitle
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }

        Text {
            Layout.fillWidth: true
            text: section.body
            color: Colors.mutedForeground
            font: Theme.fontBody
            lineHeight: Theme.leadingNormal
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Rectangle {
            Layout.fillWidth: true
            visible: section.code.length > 0
            implicitHeight: codeText.implicitHeight + 2 * Metrics.spacingMd
            color: Colors.background
            border.color: Colors.border
            border.width: Metrics.borderWidth
            radius: Metrics.radiusSm
            Accessible.ignored: true

            Text {
                id: codeText

                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Metrics.spacingMd
                text: section.code
                color: Colors.foreground
                font: Theme.fontMonoSmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
            }
        }
    }

    contentItem: Flickable {
        id: flickable

        function ensureVisible(item) {
            if (!item || contentHeight <= height)
                return
            const point = item.mapToItem(flickable, 0, 0)
            if (point.y < 0)
                contentY = Math.max(0, contentY + point.y)
            else if (point.y + item.height > height)
                contentY = Math.min(contentHeight - height, contentY + point.y + item.height - height)
        }

        implicitWidth: Metrics.dialogWidthLarge - 2 * root.padding
        implicitHeight: Math.min(column.implicitHeight, Math.max(1, root.dialogAvailableHeight - Metrics.spacing2xl - root.topPadding - root.bottomPadding))
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        Accessible.role: Accessible.Dialog
        Accessible.name: root.title
        Accessible.description: qsTr("Local API setup and native workspace actions")
        Accessible.focusable: true
        Controls.ScrollBar.vertical: StyledScrollBar {
            id: documentationScrollBar

            thin: true
            accessibleName: qsTr("API quickstart scroll bar")
            KeyNavigation.tab: documentationOpenApiButton
            KeyNavigation.backtab: closeButton
        }

        ColumnLayout {
            id: column

            width: flickable.width
            spacing: Metrics.spacingLg

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                Text {
                    Layout.fillWidth: true
                    text: root.title
                    color: Colors.foreground
                    font: Theme.fontHeadline
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                GhostButton {
                    id: closeButton

                    objectName: "documentationCloseButton"
                    text: qsTr("×")
                    accessibleName: qsTr("Close API quickstart")
                    onActiveFocusChanged: {
                        if (activeFocus)
                            flickable.ensureVisible(closeButton)
                    }
                    KeyNavigation.tab: documentationScrollBar.activeFocusOnTab ? documentationScrollBar : documentationOpenApiButton
                    KeyNavigation.backtab: documentationLicenseButton
                    onClicked: root.close()
                }
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("This guide is stored in the app and uses only your native configuration. Use the API origin already configured on this device; every path below is relative to that origin. Product ID: %1.").arg(Config.productId)
                color: Colors.mutedForeground
                font: Theme.fontBody
                lineHeight: Theme.leadingNormal
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            GuideSection {
                Layout.fillWidth: true
                heading: qsTr("1. Authenticate locally")
                body: qsTr("Sign in through the native account screen. Send the resulting access token as a bearer token together with the configured product and device identifiers. A product license key is not a bearer token, and provider or engine secrets never belong in client code.")
                code: "Authorization: Bearer <access-token>\nX-Frontend-Id: <product-id>\nX-Client-Product: <product-id>\nX-Device-Id: <device-id>"
            }

            GuideSection {
                Layout.fillWidth: true
                heading: qsTr("2. Declare a realtime session")
                body: qsTr("Choose a model from the native registry and declare the session intent before connecting media. Use standard or HD only when that tier is enabled for the selected model.")
                code: "POST /api/v1/streaming/session-start\n{\n  \"model\": \"<model-id>\",\n  \"character_id\": \"<character-id>\",\n  \"tier\": \"standard\"\n}"
            }

            GuideSection {
                Layout.fillWidth: true
                heading: qsTr("3. Connect and send input")
                body: qsTr("Use the returned realtime address and session identifier for the native signaling flow. The workspace handles SDP, ICE, bounded media, prompts, reference images, reconnection, and credit telemetry without embedding an engine credential.")
                code: "{\"type\":\"prompt\",\"prompt\":\"<prompt>\",\"enhance_prompt\":false}\n{\"type\":\"set_image\",\"image_data\":\"<bounded-base64>\",\"enhance_prompt\":false}"
            }

            GuideSection {
                Layout.fillWidth: true
                heading: qsTr("4. End the session")
                body: qsTr("Stop local capture and playback, close signaling, and then end the declared session. The server remains authoritative for session cleanup and credit billing.")
                code: "POST /api/v1/streaming/end\n{\n  \"session_id\": \"<session-id>\",\n  \"reason\": \"client\"\n}"
            }

            GuideSection {
                Layout.fillWidth: true
                heading: qsTr("5. Handle credits and errors")
                body: qsTr("Read packages and balances from the billing service. Create orders natively, use only validated checkout state, and verify or poll until the server provisions credits. Preserve server error codes and operation identifiers; never treat a browser return alone as payment success.")
                code: "GET /api/v1/payments/packages\nPOST /api/v1/payments/orders\nPOST /api/v1/payments/orders/verify\nGET /api/v1/payments/orders/<order-id>"
            }

            GridLayout {
                Layout.fillWidth: true
                columns: width < Metrics.contentWidthNarrow ? 1 : 2
                columnSpacing: Metrics.spacingSm
                rowSpacing: Metrics.spacingSm

                PrimaryButton {
                    id: documentationOpenApiButton

                    objectName: "documentationOpenApiButton"
                    Layout.fillWidth: true
                    Layout.minimumHeight: Metrics.minimumTouchTarget
                    text: qsTr("Open API workspace")
                    onActiveFocusChanged: {
                        if (activeFocus)
                            flickable.ensureVisible(documentationOpenApiButton)
                    }
                    KeyNavigation.tab: documentationLicenseButton
                    KeyNavigation.backtab: documentationScrollBar.activeFocusOnTab ? documentationScrollBar : closeButton
                    onClicked: root.openApiWorkspace()
                }

                SecondaryButton {
                    id: documentationLicenseButton

                    objectName: "documentationLicenseButton"
                    Layout.fillWidth: true
                    Layout.minimumHeight: Metrics.minimumTouchTarget
                    text: qsTr("Manage license")
                    onActiveFocusChanged: {
                        if (activeFocus)
                            flickable.ensureVisible(documentationLicenseButton)
                    }
                    KeyNavigation.tab: closeButton
                    KeyNavigation.backtab: documentationOpenApiButton
                    onClicked: root.openLicenseManager()
                }
            }
        }
    }

}
