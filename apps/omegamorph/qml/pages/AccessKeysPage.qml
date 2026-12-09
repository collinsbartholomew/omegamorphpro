pragma ComponentBehavior: Bound
import "../accesskeys" as AccessKeys
import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts

Item {
    id: root

    property var licenseController: License
    property var authSession: Auth
    property var platformServices: Platform
    property bool autoRefresh: true
    property bool initialized: false
    property var currentStateItem: stateLoader.item
    property alias activationDialogItem: activationDialog
    property var license: licenseController.license
    property var creditSnapshot: licenseController.creditSnapshot
    property bool preferCreditSnapshot: licenseController.preferCreditSnapshot
    property string maskedSecret: licenseController.maskedSecret
    property string pendingActivationMask: licenseController.pendingActivationMask
    property bool activationCompleted: licenseController.activationCompleted
    property bool revealConsumed: licenseController.revealConsumed
    property var statusOperation: licenseController.statusOperation
    property var activationOperation: licenseController.activationOperation
    property bool statusLoaded: licenseController.statusLoaded
    property string statusError: licenseController.statusError
    property Item activationReturnFocus: null

    readonly property bool authenticated: {
        if (!root.authSession || root.authSession.authenticated === undefined)
            return true
        return root.authSession.authenticated === true
    }
    readonly property bool authPending: root.authSession && root.authSession.ready === false
    readonly property bool statusLoading: root.statusOperation !== 0
    readonly property bool activating: root.activationOperation !== 0
    readonly property bool licenseFound: root.license.found === true
    readonly property bool licenseValid: root.licenseFound && root.license.valid === true
            && root.license.expired !== true && root.license.reason !== "device_mismatch"
    readonly property bool creditsLoading: root.licenseController.creditsLoading
    readonly property bool creditsAvailable: root.licenseController.creditsAvailable
    readonly property bool windowCompact: App.windowWidth < Metrics.mobileBreakpoint
    readonly property int pagePadding: windowCompact ? Metrics.pagePaddingMobile : App.windowWidth >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide : Metrics.pagePadding
    readonly property string planText: root.license.plan && root.license.plan.length > 0
            ? root.license.plan : qsTr("Product license")
    readonly property string statusKind: {
        if (root.license.reason === "device_mismatch")
            return "error"
        if (root.license.expired === true)
            return "warning"
        if (root.licenseValid)
            return "active"
        if (root.licenseFound)
            return "warning"
        return "idle"
    }
    readonly property string statusText: {
        if (root.license.reason === "device_mismatch")
            return qsTr("Wrong device")
        if (root.license.expired === true)
            return qsTr("Expired")
        if (root.licenseValid)
            return qsTr("Active")
        if (root.licenseFound)
            return qsTr("Inactive")
        return qsTr("Not activated")
    }
    readonly property string displayedSecret: {
        if (root.activating && root.pendingActivationMask.length > 0)
            return root.pendingActivationMask
        if (root.licenseController.displayedSecret !== undefined)
            return String(root.licenseController.displayedSecret)
        return root.maskedSecret.length > 0
                ? root.maskedSecret : qsTr("Protected · plaintext not returned")
    }
    readonly property string secretHelp: root.activationCompleted && root.licenseController.activationSecretAvailable
            ? qsTr("Activation returned the key once. Copy it from the activation dialog; it is never stored on this device and automatic status checks never recover it.")
            : root.activationCompleted && root.revealConsumed
              ? qsTr("The one-time plaintext is no longer available: the service did not return it, or it was already copied and cleared. Automatic status checks never recover it.")
              : qsTr("Automatic status checks do not return plaintext. Activate a key to copy it once through the native activation dialog.")
    readonly property string activatedText: root.license.activatedAt && root.license.activatedAt.length > 0
            ? formatDate(root.license.activatedAt) : qsTr("Not returned by this response")
    readonly property string expiryText: {
        if (root.license.expiresAt && root.license.expiresAt.length > 0)
            return formatDate(root.license.expiresAt)
        if (root.license.expiryProvided === true)
            return qsTr("Never")
        return qsTr("Not returned")
    }
    readonly property string expiryDetail: {
        if (!root.license.expiresAt || root.license.expiresAt.length === 0)
            return ""
        const expiry = new Date(root.license.expiresAt)
        if (isNaN(expiry.getTime()))
            return qsTr("The service returned an unrecognized expiry date.")
        const remaining = expiry.getTime() - Date.now()
        const days = Math.ceil(Math.abs(remaining) / 86400000)
        if (remaining < 0)
            return qsTr("Expired %1 day(s) ago").arg(days)
        if (remaining <= 86400000)
            return qsTr("Expires within one day")
        return qsTr("Expires in %1 days").arg(days)
    }
    readonly property string deviceText: {
        if (root.license.reason === "device_mismatch")
            return qsTr("Bound to another device")
        if (root.license.deviceBound === true)
            return qsTr("Bound to this device")
        if (root.licenseFound)
            return qsTr("No device binding returned")
        return qsTr("Not activated")
    }
    readonly property string totalCreditsText: creditsAvailable ? formatCredits(creditValue("totalCredits", "total")) : ""
    readonly property string purchasedCreditsText: creditsAvailable ? formatCredits(creditValue("creditBalance", "purchased")) : ""
    readonly property string bonusCreditsText: creditsAvailable ? formatCredits(creditValue("bonusBalance", "bonus")) : ""
    readonly property var recordRows: [
        { label: qsTr("Name"), value: root.planText },
        { label: qsTr("Secret key"), value: root.displayedSecret, monospace: true },
        { label: qsTr("Created"), value: qsTr("Not returned by the license API") },
        { label: qsTr("Activated"), value: root.activatedText },
        { label: qsTr("Last used"), value: qsTr("CONTRACT · Not exposed"), unavailable: true },
        { label: qsTr("Credits used"), value: qsTr("CONTRACT · Per-key attribution unavailable"), unavailable: true },
        { label: qsTr("Credit limit"), value: qsTr("CONTRACT · Quotas unavailable"), unavailable: true },
        { label: qsTr("Expires"), value: root.expiryText },
        { label: qsTr("Device"), value: root.deviceText }
    ]


    objectName: "accessKeysPage"
    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Access keys")
    Accessible.description: qsTr("Activate and review this device's product license and account credit balance")
    Accessible.focusable: false

    function focusPage() {
        pageHeading.forceActiveFocus(Qt.OtherFocusReason)
    }

    function formatDate(value) {
        const date = new Date(value)
        if (isNaN(date.getTime()))
            return qsTr("Unrecognized date")
        return Qt.formatDateTime(date, "MMM d, yyyy 'at' h:mm AP")
    }

    function formatCredits(value) {
        const numeric = Number(value)
        if (!isFinite(numeric))
            return "0"
        const rounded = Math.round(numeric * 100) / 100
        return rounded.toLocaleString(Qt.locale(), "f", Math.abs(rounded % 1) > 0 ? 2 : 0)
    }

    function creditValue(billingName, snapshotName) {
        const nativeValue = root.licenseController[billingName]
        if (nativeValue !== undefined)
            return Number(nativeValue)
        return Number(root.creditSnapshot[snapshotName] || 0)
    }

    function refreshCredits() {
        if (!root.authenticated || root.authPending)
            return false
        return root.licenseController.refreshCredits() !== 0
    }

    function refreshStatus() {
        if (!root.authenticated || root.authPending || root.statusLoading)
            return false
        return root.licenseController.refreshStatus("") !== 0
    }

    function refresh() {
        if (!root.authenticated || root.authPending)
            return false
        return root.licenseController.refresh()
    }

    function openActivation() {
        if (!root.authenticated || root.activating)
            return
        activationReturnFocus = root.Window.window ? root.Window.window.activeFocusItem : null
        activationDialog.errorText = ""
        activationDialog.focusReturnItem = activationReturnFocus ? activationReturnFocus : activateLicenseButton
        activationDialog.open()
    }

    function restoreActivationFocus() {
        const item = root.activationReturnFocus
        root.activationReturnFocus = null
        Qt.callLater(function() {
            if (!root.Window.window)
                return
            if (item && item.visible && item.enabled && item.Window.window)
                item.forceActiveFocus(Qt.OtherFocusReason)
            else if (activateLicenseButton.enabled)
                activateLicenseButton.forceActiveFocus(Qt.OtherFocusReason)
            else
                root.focusPage()
        })
    }

    function activate(key) {
        if (root.activating)
            return false
        const validationError = activationDialog.validationError(key)
        if (validationError.length > 0) {
            activationDialog.validationRequested = true
            activationDialog.errorText = validationError
            return false
        }
        activationDialog.errorText = ""
        activationDialog.copyStatus = ""
        const operation = root.licenseController.activate(key)
        if (operation === 0 || operation === undefined) {
            activationDialog.errorText = qsTr("The activation request could not be started.")
            return false
        }
        return true
    }


    function resetLicense() {
        root.licenseController.resetLicense()
        if (activationDialog.opened)
            activationDialog.close()
    }

    Component.onCompleted: {
        root.initialized = true
        if (root.autoRefresh)
            root.refresh()
    }

    Connections {
        target: root.licenseController

        function onActivationSucceeded() {
            activationDialog.errorText = ""
            activationDialog.copyStatus = ""
            activationDialog.presentSuccess()
            App.notify(qsTr("Product license activated. Credit balance refresh requested."), "success")
        }

        function onStatusRefreshed() {
        }

        function onOperationFailed(message) {
            activationDialog.errorText = message
        }
    }

    Connections {
        target: root.authSession
        ignoreUnknownSignals: true

        function onAuthenticatedChanged() {
            if (!root.initialized)
                return
            if (root.authenticated) {
                if (root.autoRefresh)
                    root.refresh()
            } else {
                root.resetLicense()
            }
        }

        function onSignedIn() {
            if (root.initialized && root.autoRefresh)
                root.refresh()
        }

        function onSignedOut() {
            root.resetLicense()
        }
    }


    Flickable {
        id: scroll

        anchors.fill: parent
        contentWidth: width
        contentHeight: contentColumn.implicitHeight + 2 * root.pagePadding
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        focusPolicy: Qt.StrongFocus
        Accessible.role: Accessible.Pane
        Accessible.name: qsTr("Access keys content")

        Controls.ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("Access keys vertical scroll bar")
        }

        ColumnLayout {
            id: contentColumn

            x: Math.max(root.pagePadding, (scroll.width - width) / 2)
            y: root.pagePadding
            width: Math.min(Metrics.contentWidthWide, Math.max(0, scroll.width - 2 * root.pagePadding))
            height: Math.max(implicitHeight, scroll.height - 2 * root.pagePadding)
            spacing: Metrics.spacingXl

            GridLayout {
                Layout.fillWidth: true
                columns: root.windowCompact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingLg

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingXs

                    Text {
                        id: pageHeading

                        Layout.fillWidth: true
                        activeFocusOnTab: false
                        text: qsTr("API Keys")
                        color: Colors.foreground
                        font: Theme.fontHeadline
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                        Accessible.focusable: true
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Activate and reconcile the product license for this device, review its expiry, and see the account credit balance returned by the service.")
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        lineHeight: Theme.leadingNormal
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: pageActions.height

                    Row {
                        id: pageActions

                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Metrics.spacingSm

                        SecondaryButton {
                            objectName: "accessKeysRefreshButton"
                            implicitHeight: Metrics.minimumTouchTarget
                            text: qsTr("Revalidate")
                            busy: root.statusLoading
                            enabled: root.authenticated && !root.authPending
                            accessibleDescription: qsTr("Refresh license status and account credits")
                            onClicked: root.refresh()
                        }

                        PrimaryButton {
                            id: activateLicenseButton

                            objectName: "accessKeysActivateButton"
                            implicitHeight: Metrics.minimumTouchTarget
                            text: qsTr("Activate license")
                            enabled: root.authenticated && !root.authPending && !root.activating
                            accessibleDescription: qsTr("Open the product license activation dialog")
                            onClicked: root.openActivation()
                        }
                    }
                }
            }

            AccessKeys.ContractNotice {
                Layout.fillWidth: true
                licenseController: root.licenseController
            }

            Item {
                Layout.fillHeight: true
                Layout.minimumHeight: 0
            }

            Loader {
                id: stateLoader

                Layout.fillWidth: true
                Layout.preferredHeight: root.currentStateItem ? root.currentStateItem.implicitHeight : 0
                sourceComponent: {
                    if (!root.initialized || root.authPending || !root.statusLoaded && root.statusLoading)
                        return loadingComponent
                    if (!root.authenticated)
                        return signInComponent
                    if (!root.statusLoaded && root.statusError.length > 0)
                        return errorComponent
                    if (!root.statusLoaded)
                        return loadingComponent
                    return root.licenseFound ? detailsComponent : emptyComponent
                }
            }

            Item {
                Layout.fillHeight: true
                Layout.minimumHeight: 0
            }

            ErrorState {
                Layout.fillWidth: true
                visible: root.statusLoaded && root.statusError.length > 0
                framed: false
                title: qsTr("License refresh failed")
                message: root.statusError
                retryBusy: root.statusLoading
                onRetry: root.refresh()
            }

            ErrorState {
                Layout.fillWidth: true
                visible: root.authenticated && !root.authPending && root.licenseController.creditsError.length > 0
                framed: false
                title: qsTr("Credit balance refresh failed")
                message: root.licenseController.creditsError
                retryBusy: root.creditsLoading
                onRetry: root.refreshCredits()
            }
        }
    }

    AccessKeys.ActivationDialog {
        id: activationDialog

        platformServices: root.platformServices
        licenseController: root.licenseController
        busy: root.activating
        onActivationRequested: function(key) {
            root.activate(key)
        }
        onCopySucceeded: App.notify(qsTr("License key copied to the system clipboard."), "success")
        onClosed: root.restoreActivationFocus()
    }

    Component {
        id: loadingComponent

        Item {
            implicitHeight: Metrics.spacing6xl

            BusyIndicator {
                anchors.centerIn: parent
                size: Metrics.iconXl
                strokeWidth: Metrics.borderWidthStrong
                text: root.authPending ? qsTr("Restoring your account…") : qsTr("Loading license and credit status…")
                Accessible.name: text
            }
        }
    }

    Component {
        id: errorComponent

        ErrorState {
            title: qsTr("Unable to load license status")
            message: root.statusError
            retryBusy: root.statusLoading
            onRetry: root.refresh()
        }
    }

    Component {
        id: signInComponent

        EmptyState {
            title: qsTr("Sign in to manage your license")
            body: qsTr("License activation and status are tied to your product account. No key is looked up until you sign in.")
            actionText: qsTr("Sign in")
            onAction: App.openAuth()
        }
    }

    Component {
        id: emptyComponent

        EmptyState {
            title: qsTr("No product license found")
            body: qsTr("Activate an issued product license to bind it to this account and device. This screen does not create generic API keys.")
            actionText: qsTr("Activate license")
            actionBusy: root.activating
            onAction: root.openActivation()
        }
    }

    Component {
        id: detailsComponent

        AccessKeys.LicenseDetails {
            planText: root.planText
            statusText: root.statusText
            statusKind: root.statusKind
            maskedSecret: root.displayedSecret
            secretHelp: root.secretHelp
            activatedText: root.activatedText
            expiryText: root.expiryText
            expiryDetail: root.expiryDetail
            deviceText: root.deviceText
            totalCreditsText: root.totalCreditsText
            purchasedCreditsText: root.purchasedCreditsText
            bonusCreditsText: root.bonusCreditsText
            creditsAvailable: root.creditsAvailable
            creditsLoading: root.creditsLoading
            statusLoading: root.statusLoading
            recordRows: root.recordRows
            onRevalidateRequested: root.refresh()
        }
    }
}
