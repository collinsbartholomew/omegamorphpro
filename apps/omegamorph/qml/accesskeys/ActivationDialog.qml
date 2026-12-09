pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts

Controls.Dialog {
    id: root

    property var platformServices: Platform
    property var licenseController: License
    property bool busy: false
    property string errorText: ""
    property string viewMode: "entry"
    property bool validationRequested: false
    property string copyStatus: ""
    property string copyStatusKind: ""
    property Item focusReturnItem: null
    property Item previousFocusItem: null

    readonly property Item dialogHost: Controls.Overlay.overlay
    readonly property real maximumWidth: Math.max(0, (dialogHost ? dialogHost.width : Metrics.windowWidth) - Metrics.spacing2xl)
    readonly property real maximumHeight: Math.max(0, (dialogHost ? dialogHost.height : Metrics.windowHeight) - Metrics.spacing2xl)
    readonly property bool compact: width < Metrics.dialogWidthSmall
    readonly property bool succeeded: viewMode === "success"
    readonly property string visibleValidationError: errorText.length > 0
            ? errorText : validationRequested && !succeeded ? validationError(secretField.text) : ""

    signal activationRequested(string key)
    signal cancelled()
    signal copySucceeded()

    function normalizedSecret(value) {
        return String(value).trim().toUpperCase()
    }

    function validationError(value) {
        const raw = String(value)
        const normalized = raw.trim()
        if (normalized.length === 0)
            return qsTr("Enter a product license key.")
        if (normalized.length > 256)
            return qsTr("A license key cannot exceed 256 characters.")
        if (/\s/.test(normalized))
            return qsTr("Enter the key as one continuous value without spaces.")
        for (let index = 0; index < normalized.length; ++index) {
            const code = normalized.charCodeAt(index)
            if (code < 33 || code > 126)
                return qsTr("Use only printable ASCII letters, numbers, and key separators.")
        }
        return ""
    }

    function submit() {
        if (root.busy || root.succeeded)
            return
        root.validationRequested = true
        root.errorText = ""
        const error = validationError(secretField.text)
        if (error.length > 0) {
            secretField.forceActiveFocus()
            secretField.selectAll()
            return
        }
        root.activationRequested(normalizedSecret(secretField.text))
    }

    function presentSuccess() {
        root.errorText = ""
        root.copyStatus = ""
        root.copyStatusKind = ""
        root.viewMode = "success"
        secretField.text = ""
        if (root.opened) {
            Qt.callLater(function() {
                doneButton.forceActiveFocus()
            })
        }
    }

    function copySecret() {
        root.copyStatus = ""
        root.copyStatusKind = ""
        if (!root.succeeded || !root.licenseController.activationSecretAvailable) {
            root.copyStatusKind = "error"
            root.copyStatus = qsTr("The activation key is no longer available for copying.")
            return
        }
        const copied = root.licenseController.copyActivationSecretToClipboard()
        if (copied === true) {
            root.copyStatusKind = "success"
            root.copyStatus = qsTr("License key copied to the system clipboard.")
            root.copySucceeded()
            return
        }
        root.copyStatusKind = "error"
        const nativeError = root.licenseController.activationError
        root.copyStatus = nativeError.length > 0 ? nativeError : qsTr("The system clipboard did not accept the license key.")
    }

    objectName: "accessKeysActivationDialog"
    title: succeeded ? qsTr("License activated") : qsTr("Activate product license")
    modal: true
    focus: true
    closePolicy: root.busy ? Controls.Popup.NoAutoClose : Controls.Popup.CloseOnEscape
    anchors.centerIn: Controls.Overlay.overlay
    width: Math.min(Metrics.dialogWidth, maximumWidth)
    height: Math.max(0, Math.min(implicitHeight, maximumHeight))
    padding: Metrics.spacingXl
    standardButtons: Controls.Dialog.NoButton
    header: null
    onAboutToShow: {
        previousFocusItem = focusReturnItem
        root.errorText = ""
        root.copyStatus = ""
        root.copyStatusKind = ""
        root.validationRequested = false
    }

    onOpened: Qt.callLater(function() {
        if (root.succeeded)
            doneButton.forceActiveFocus()
        else
            secretField.forceActiveFocus()
    })

    onRejected: root.cancelled()

    onClosed: {
        root.licenseController.clearActivationSecret()
        secretField.text = ""
        root.viewMode = "entry"
        root.validationRequested = false
        root.errorText = ""
        root.copyStatus = ""
        root.copyStatusKind = ""
        const item = focusReturnItem ? focusReturnItem : previousFocusItem
        previousFocusItem = null
        if (item) {
            Qt.callLater(function() {
                if (item && item.visible && item.enabled)
                    item.forceActiveFocus()
            })
        }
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

    contentItem: Item {
        id: dialogContent

        implicitWidth: Metrics.dialogWidthSmall
        implicitHeight: Math.min(contentColumn.implicitHeight,
                Math.max(0, root.maximumHeight - root.topPadding - root.bottomPadding))
        Accessible.role: Accessible.Dialog
        Accessible.name: root.title
        Accessible.description: root.succeeded
                ? root.licenseController.activationSecretAvailable
                  ? qsTr("Activation succeeded. Copy the key now; unconsumed plaintext is cleared when this dialog closes.")
                  : qsTr("Activation succeeded. The one-time plaintext has been consumed or cleared.")
                : qsTr("Enter a product license key to bind it to this account and device.")
        Accessible.focusable: true

        Flickable {
            id: scroller

            anchors.fill: parent
            contentWidth: width
            contentHeight: contentColumn.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            interactive: contentHeight > height
            activeFocusOnTab: interactive
            focusPolicy: activeFocusOnTab ? Qt.StrongFocus : Qt.NoFocus

            Accessible.role: Accessible.LayeredPane
            Accessible.focusable: activeFocusOnTab

            Keys.onUpPressed: function(event) {
                contentY = Math.max(0, contentY - Metrics.minimumTouchTarget)
                event.accepted = interactive
            }
            Keys.onDownPressed: function(event) {
                contentY = Math.max(0, Math.min(contentHeight - height, contentY + Metrics.minimumTouchTarget))
                event.accepted = interactive
            }
            Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Home) {
                    contentY = 0
                    event.accepted = interactive
                } else if (event.key === Qt.Key_End) {
                    contentY = Math.max(0, contentHeight - height)
                    event.accepted = interactive
                } else {
                    event.accepted = false
                }
            }

            ColumnLayout {
                id: contentColumn

                width: scroller.width
                spacing: Metrics.spacingLg

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.rightMargin: Metrics.minimumTouchTarget + Metrics.spacingSm
                    spacing: Metrics.spacingSm

                    Text {
                        Layout.fillWidth: true
                        text: root.title
                        color: Colors.foreground
                        font: Theme.fontTitle
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.succeeded
                                ? root.licenseController.activationSecretAvailable
                                  ? qsTr("The server activated this license and returned the current plan and credits. Copy the key now with the native clipboard service. Unconsumed plaintext is cleared when this dialog closes; the page displays only its masked identity.")
                                  : qsTr("The server activated this license and returned the current plan and credits. One-time plaintext is unavailable or already consumed; only the masked identity of the submitted key is shown on the page.")
                                : qsTr("Activate a license issued for this product. Activation binds the key to your account and this device; a key bound elsewhere cannot be transferred from this screen.")
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        lineHeight: Theme.leadingNormal
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingXs

                    Text {
                        text: qsTr("License key")
                        color: Colors.foreground
                        font: Theme.fontLabel
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    TextField {
                        id: secretField

                        objectName: "accessKeysSecretField"
                        Layout.fillWidth: true
                        Layout.minimumHeight: Metrics.inputHeight
                        implicitHeight: Metrics.inputHeight
                        placeholderText: qsTr("Enter your product license key")
                        accessibleName: qsTr("License key")
                        visible: !root.succeeded
                        accessibleDescription: root.visibleValidationError.length > 0
                                ? root.visibleValidationError : qsTr("The license key is masked")
                        echoMode: TextInput.Password
                        readOnly: root.busy || root.succeeded
                        inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText | Qt.ImhSensitiveData
                        KeyNavigation.tab: cancelButton
                        KeyNavigation.backtab: closeButton
                        onAccepted: root.submit()
                        onTextChanged: {
                            root.errorText = ""
                            root.copyStatus = ""
                            root.copyStatusKind = ""
                        }
                    }

                    Text {
                        objectName: "accessKeysMaskedSecret"
                        Layout.fillWidth: true
                        visible: root.succeeded
                        text: root.licenseController.maskedSecret
                        color: Colors.foreground
                        font: Theme.fontBody
                        textFormat: Text.PlainText
                        Accessible.name: qsTr("Masked license key")
                        Accessible.description: root.licenseController.maskedSecret
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: root.visibleValidationError.length > 0
                        text: root.visibleValidationError
                        color: Colors.destructive
                        font: Theme.fontSmall
                        lineHeight: Theme.leadingNormal
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.role: Accessible.AlertMessage
                        Accessible.name: text
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: !root.succeeded && root.visibleValidationError.length === 0
                        text: qsTr("The key is sent only to the configured product API. It is not written to application settings.")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        lineHeight: Theme.leadingNormal
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                GridLayout {
                    Layout.fillWidth: true
                    columns: root.compact ? 1 : 2
                    columnSpacing: Metrics.spacingSm
                    rowSpacing: Metrics.spacingSm

                    SecondaryButton {
                        id: copyButton

                        objectName: "accessKeysCopyButton"
                        Layout.fillWidth: true
                        Layout.minimumHeight: Metrics.minimumTouchTarget
                        visible: root.succeeded
                        text: qsTr("Copy key")
                        enabled: root.succeeded && root.licenseController.activationSecretAvailable
                        accessibleDescription: qsTr("Copy the license key with the native system clipboard service")
                        KeyNavigation.tab: doneButton
                        KeyNavigation.backtab: closeButton
                        onClicked: root.copySecret()
                    }
                }

                Text {
                    Layout.fillWidth: true
                    visible: root.copyStatus.length > 0
                    text: root.copyStatus
                    color: root.copyStatusKind === "error" ? Colors.destructive : Colors.success
                    font: Theme.fontSmall
                    lineHeight: Theme.leadingNormal
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: root.copyStatusKind === "error" ? Accessible.AlertMessage : Accessible.StatusBar
                    Accessible.name: text
                }

                GridLayout {
                    Layout.fillWidth: !root.compact
                    Layout.alignment: root.compact ? Qt.AlignLeft : Qt.AlignRight
                    columns: root.compact ? 1 : 2
                    columnSpacing: Metrics.spacingSm
                    rowSpacing: Metrics.spacingSm

                    SecondaryButton {
                        id: cancelButton

                        objectName: "accessKeysCancelButton"
                        Layout.fillWidth: root.compact
                        Layout.minimumHeight: Metrics.minimumTouchTarget
                        visible: !root.succeeded
                        text: qsTr("Cancel")
                        enabled: !root.busy
                        KeyNavigation.tab: activateButton
                        KeyNavigation.backtab: secretField
                        onClicked: root.reject()
                    }

                    PrimaryButton {
                        id: activateButton

                        objectName: "accessKeysConfirmActivationButton"
                        Layout.fillWidth: root.compact
                        Layout.minimumHeight: Metrics.minimumTouchTarget
                        visible: !root.succeeded
                        text: qsTr("Activate license")
                        busy: root.busy
                        accessibleDescription: qsTr("Validate and bind this license with the product API")
                        KeyNavigation.tab: closeButton
                        KeyNavigation.backtab: cancelButton
                        onClicked: root.submit()
                    }

                    PrimaryButton {
                        id: doneButton

                        objectName: "accessKeysDoneButton"
                        Layout.fillWidth: root.compact
                        Layout.minimumHeight: Metrics.minimumTouchTarget
                        visible: root.succeeded
                        text: qsTr("Done")
                        accessibleDescription: qsTr("Close and clear the plaintext license key")
                        KeyNavigation.tab: closeButton
                        KeyNavigation.backtab: copyButton
                        onClicked: root.accept()
                    }
                }
            }
        }

        IconButton {
            id: closeButton

            objectName: "accessKeysCloseButton"
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: -Metrics.spacingSm
            anchors.rightMargin: -Metrics.spacingSm
            width: Metrics.minimumTouchTarget
            height: Metrics.minimumTouchTarget
            iconText: "×"
            iconSize: Metrics.iconLg
            enabled: !root.busy
            accessibleName: qsTr("Close activation dialog")
            accessibleDescription: qsTr("Close and clear the license key")
            KeyNavigation.tab: root.succeeded ? copyButton : secretField
            KeyNavigation.backtab: root.succeeded ? doneButton : activateButton
            onClicked: root.reject()
        }
    }
}
