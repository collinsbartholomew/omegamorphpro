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
    property var apiKeys: licenseController.apiKeys !== undefined && licenseController.apiKeys !== null
            ? licenseController.apiKeys : []
    property bool apiKeysLoading: licenseController.apiKeysLoading === true
    property string apiKeysError: licenseController.apiKeysError !== undefined && licenseController.apiKeysError !== null
            ? String(licenseController.apiKeysError) : ""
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
            ? root.license.plan : qsTr("PRODUCT LICENSE")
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
            return qsTr("WRONG DEVICE")
        if (root.license.expired === true)
            return qsTr("EXPIRED")
        if (root.licenseValid)
            return qsTr("ACTIVE")
        if (root.licenseFound)
            return qsTr("INACTIVE")
        return qsTr("NOT ACTIVATED")
    }
    readonly property string displayedSecret: {
        if (root.activating && root.pendingActivationMask.length > 0)
            return root.pendingActivationMask
        if (root.licenseController.displayedSecret !== undefined)
            return String(root.licenseController.displayedSecret)
        return root.maskedSecret.length > 0
                ? root.maskedSecret : qsTr("PROTECTED · PLAINTEXT NOT RETURNED")
    }
    readonly property string secretHelp: root.activationCompleted && root.licenseController.activationSecretAvailable
            ? qsTr("ACTIVATION RETURNED THE KEY ONCE. COPY IT FROM THE ACTIVATION DIALOG; IT IS NEVER STORED ON THIS DEVICE AND AUTOMATIC STATUS CHECKS NEVER RECOVER IT.")
            : root.activationCompleted && root.revealConsumed
              ? qsTr("THE ONE-TIME PLAINTEXT IS NO LONGER AVAILABLE: THE SERVICE DID NOT RETURN IT, OR IT WAS ALREADY COPIED AND CLEARED. AUTOMATIC STATUS CHECKS NEVER RECOVER IT.")
              : qsTr("AUTOMATIC STATUS CHECKS DO NOT RETURN PLAINTEXT. ACTIVATE A KEY TO COPY IT ONCE THROUGH THE NATIVE ACTIVATION DIALOG.")
    readonly property string activatedText: root.license.activatedAt && root.license.activatedAt.length > 0
            ? formatDate(root.license.activatedAt) : qsTr("NOT RETURNED BY THIS RESPONSE")
    readonly property string expiryText: {
        if (root.license.expiresAt && root.license.expiresAt.length > 0)
            return formatDate(root.license.expiresAt)
        if (root.license.expiryProvided === true)
            return qsTr("NEVER")
        return qsTr("NOT RETURNED")
    }
    readonly property string expiryDetail: {
        if (!root.license.expiresAt || root.license.expiresAt.length === 0)
            return ""
        const expiry = new Date(root.license.expiresAt)
        if (isNaN(expiry.getTime()))
            return qsTr("THE SERVICE RETURNED AN UNRECOGNIZED EXPIRY DATE.")
        const remaining = expiry.getTime() - Date.now()
        const days = Math.ceil(Math.abs(remaining) / 86400000)
        if (remaining < 0)
            return qsTr("EXPIRED %1 DAY(S) AGO").arg(days)
        if (remaining <= 86400000)
            return qsTr("EXPIRES WITHIN ONE DAY")
        return qsTr("EXPIRES IN %1 DAYS").arg(days)
    }
    readonly property string deviceText: {
        if (root.license.reason === "device_mismatch")
            return qsTr("BOUND TO ANOTHER DEVICE")
        if (root.license.deviceBound === true)
            return qsTr("BOUND TO THIS DEVICE")
        if (root.licenseFound)
            return qsTr("NO DEVICE BINDING RETURNED")
        return qsTr("NOT ACTIVATED")
    }
    readonly property string totalCreditsText: creditsAvailable ? formatCredits(creditValue("totalCredits", "total")) : ""
    readonly property string purchasedCreditsText: creditsAvailable ? formatCredits(creditValue("creditBalance", "purchased")) : ""
    readonly property string bonusCreditsText: creditsAvailable ? formatCredits(creditValue("bonusBalance", "bonus")) : ""
    readonly property var recordRows: [
        { label: qsTr("NAME"), value: root.planText },
        { label: qsTr("SECRET KEY"), value: root.displayedSecret, monospace: true },
        { label: qsTr("CREATED"), value: qsTr("NOT RETURNED BY THE LICENSE API") },
        { label: qsTr("ACTIVATED"), value: root.activatedText },
        { label: qsTr("LAST USED"), value: qsTr("CONTRACT · NOT EXPOSED"), unavailable: true },
        { label: qsTr("CREDITS USED"), value: qsTr("CONTRACT · PER-KEY ATTRIBUTION UNAVAILABLE"), unavailable: true },
        { label: qsTr("CREDIT LIMIT"), value: qsTr("CONTRACT · QUOTAS UNAVAILABLE"), unavailable: true },
        { label: qsTr("EXPIRES"), value: root.expiryText },
        { label: qsTr("DEVICE"), value: root.deviceText }
    ]


    objectName: "accessKeysPage"
    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("ACCESS KEYS")
    Accessible.description: qsTr("ACTIVATE AND REVIEW THIS DEVICE'S PRODUCT LICENSE AND ACCOUNT CREDIT BALANCE")
    Accessible.focusable: false

    function focusPage() {
        pageHeading.forceActiveFocus(Qt.OtherFocusReason)
    }

    function formatDate(value) {
        const date = new Date(value)
        if (isNaN(date.getTime()))
            return qsTr("UNRECOGNIZED DATE")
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
            activationDialog.errorText = qsTr("THE ACTIVATION REQUEST COULD NOT BE STARTED.")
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
            App.notify(qsTr("PRODUCT LICENSE ACTIVATED. CREDIT BALANCE REFRESH REQUESTED."), "success")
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
        Accessible.name: qsTr("ACCESS KEYS CONTENT")

        Controls.ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("ACCESS KEYS VERTICAL SCROLL BAR")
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
                        text: qsTr("API KEYS")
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
                        text: qsTr("ACTIVATE AND RECONCILE THE PRODUCT LICENSE FOR THIS DEVICE, REVIEW ITS EXPIRY, AND SEE THE ACCOUNT CREDIT BALANCE RETURNED BY THE SERVICE.")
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
                            text: qsTr("REVALIDATE")
                            busy: root.statusLoading
                            enabled: root.authenticated && !root.authPending
                            accessibleDescription: qsTr("REFRESH LICENSE STATUS AND ACCOUNT CREDITS")
                            onClicked: root.refresh()
                        }

                        PrimaryButton {
                            id: activateLicenseButton

                            objectName: "accessKeysActivateButton"
                            implicitHeight: Metrics.minimumTouchTarget
                            text: qsTr("ACTIVATE LICENSE")
                            enabled: root.authenticated && !root.authPending && !root.activating
                            accessibleDescription: qsTr("OPEN THE PRODUCT LICENSE ACTIVATION DIALOG")
                            onClicked: root.openActivation()
                        }
                    }
                }
            }

            AccessKeys.ContractNotice {
                Layout.fillWidth: true
                licenseController: root.licenseController
            }

            // Account API keys (GET /user/api-keys/list). Plaintext secrets are
            // never served; each entry carries its id, plan, device binding,
            // credits and expiry only.
            Rectangle {
                id: apiKeysSection

                Layout.fillWidth: true
                Layout.topMargin: Metrics.spacingXl
                visible: root.authenticated && !root.authPending
                implicitHeight: apiKeysColumn.implicitHeight + 2 * Metrics.spacingLg
                color: Colors.card
                border.color: Colors.border
                border.width: Metrics.borderWidth
                radius: Metrics.radiusBase

                ColumnLayout {
                    id: apiKeysColumn

                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Metrics.spacingLg
                    spacing: Metrics.spacingMd

                    RowLayout {
                        Layout.fillWidth: true

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("API KEYS ON THIS ACCOUNT")
                            color: Colors.foreground
                            font: Theme.fontTitle
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                        }

                        SecondaryButton {
                            objectName: "apiKeysRefreshButton"
                            implicitHeight: Metrics.minimumTouchTarget
                            text: qsTr("REFRESH")
                            busy: root.apiKeysLoading
                            accessibleDescription: qsTr("RELOAD THE API KEYS ON THIS ACCOUNT")
                            onClicked: licenseController.refreshApiKeys()
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("THE SERVICE RETURNS KEY IDS, PLANS, DEVICE BINDINGS AND EXPIRY. SECRET VALUES ARE NEVER SHOWN.")
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    BusyIndicator {
                        visible: root.apiKeysLoading && root.apiKeys.length === 0
                        Layout.alignment: Qt.AlignHCenter
                        size: Metrics.iconLg
                        strokeWidth: Metrics.borderWidthStrong
                        text: qsTr("LOADING API KEYS…")
                        Accessible.name: text
                    }

                    ErrorState {
                        Layout.fillWidth: true
                        visible: !root.apiKeysLoading && root.apiKeysError.length > 0 && root.apiKeys.length === 0
                        framed: false
                        title: qsTr("FAILED TO LOAD API KEYS")
                        message: root.apiKeysError
                        retryBusy: root.apiKeysLoading
                        onRetry: licenseController.refreshApiKeys()
                    }

                    EmptyState {
                        Layout.fillWidth: true
                        visible: !root.apiKeysLoading && root.apiKeysError.length === 0 && root.apiKeys.length === 0
                        title: qsTr("NO API KEYS FOUND")
                        body: qsTr("NO API KEYS HAVE BEEN CREATED FOR THIS ACCOUNT YET")
                    }

                    Repeater {
                        model: root.apiKeys

                        Rectangle {
                            required property var model
                            readonly property string keyPlan: String(model.plan !== undefined && model.plan !== null && String(model.plan).length > 0 ? model.plan : "")
                            readonly property string keyId: String(model.id !== undefined && model.id !== null ? model.id : "")
                            readonly property string keyExpiry: {
                                const raw = model.expires_at
                                if (raw === undefined || raw === null || String(raw).length === 0)
                                    return ""
                                const parsed = new Date(String(raw))
                                if (isNaN(parsed.getTime()))
                                    return ""
                                return Qt.formatDate(parsed, Qt.DefaultLocaleShortDate)
                            }
                            readonly property bool keyActive: model.active === true
                            readonly property real granted: Number(model.credits_granted !== undefined ? model.credits_granted : 0)
                            readonly property real consumed: Number(model.credits_consumed !== undefined ? model.credits_consumed : 0)

                            Layout.fillWidth: true
                            implicitHeight: keyCardRow.implicitHeight + 2 * Metrics.spacingMd
                            color: Colors.surfaceRaised
                            border.color: Colors.borderSubtle
                            border.width: Metrics.borderWidth
                            radius: Metrics.radiusMd

                            RowLayout {
                                id: keyCardRow

                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.margins: Metrics.spacingMd
                                spacing: Metrics.spacingMd

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: Metrics.spacing2xs

                                    Text {
                                        Layout.fillWidth: true
                                        text: keyPlan.length > 0 ? keyPlan : qsTr("PRODUCT LICENSE")
                                        color: Colors.foreground
                                        font: Theme.fontButton
                                        elide: Text.ElideRight
                                        textFormat: Text.PlainText
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: keyId.length > 0 ? qsTr("DCT_%1%2").arg(keyId.substring(0, 7)).arg("•".repeat(24)) : qsTr("UNAVAILABLE")
                                        color: Colors.mutedForeground
                                        font.family: Theme.fontMono.family
                                        font.pixelSize: Theme.fontSmall.pixelSize
                                        elide: Text.ElideRight
                                        textFormat: Text.PlainText
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        visible: keyExpiry.length > 0
                                        text: keyExpiry.length > 0 ? qsTr("EXPIRES %1").arg(keyExpiry) : ""
                                        color: Colors.mutedForeground
                                        font.family: Theme.fontMono.family
                                        font.pixelSize: Theme.fontSmall.pixelSize
                                        elide: Text.ElideRight
                                        textFormat: Text.PlainText
                                    }
                                }

                                ColumnLayout {
                                    Layout.alignment: Qt.AlignVCenter
                                    spacing: Metrics.spacing2xs

                                    StatusPill {
                                        status: keyActive ? "active" : "idle"
                                        text: keyActive ? qsTr("ACTIVE") : qsTr("INACTIVE")
                                    }

                                    Text {
                                        color: Colors.mutedForeground
                                        font: Theme.fontSmall
                                        text: qsTr("%1 GRANTED · %2 USED").arg(Math.round(granted)).arg(Math.round(consumed))
                                        horizontalAlignment: Text.AlignRight
                                        textFormat: Text.PlainText
                                    }
                                }
                            }
                        }
                    }
                }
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
                title: qsTr("LICENSE REFRESH FAILED")
                message: root.statusError
                retryBusy: root.statusLoading
                onRetry: root.refresh()
            }

            ErrorState {
                Layout.fillWidth: true
                visible: root.authenticated && !root.authPending && root.licenseController.creditsError.length > 0
                framed: false
                title: qsTr("CREDIT BALANCE REFRESH FAILED")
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
        onCopySucceeded: App.notify(qsTr("LICENSE KEY COPIED TO THE SYSTEM CLIPBOARD."), "success")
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
                text: root.authPending ? qsTr("RESTORING YOUR ACCOUNT…") : qsTr("LOADING LICENSE AND CREDIT STATUS…")
                Accessible.name: text
            }
        }
    }

    Component {
        id: errorComponent

        ErrorState {
            title: qsTr("UNABLE TO LOAD LICENSE STATUS")
            message: root.statusError
            retryBusy: root.statusLoading
            onRetry: root.refresh()
        }
    }

    Component {
        id: signInComponent

        EmptyState {
            title: qsTr("SIGN IN TO MANAGE YOUR LICENSE")
            body: qsTr("LICENSE ACTIVATION AND STATUS ARE TIED TO YOUR PRODUCT ACCOUNT. NO KEY IS LOOKED UP UNTIL YOU SIGN IN.")
            actionText: qsTr("SIGN IN")
            onAction: App.openAuth()
        }
    }

    Component {
        id: emptyComponent

        EmptyState {
            title: qsTr("NO PRODUCT LICENSE FOUND")
            body: qsTr("ACTIVATE AN ISSUED PRODUCT LICENSE TO BIND IT TO THIS ACCOUNT AND DEVICE. THIS SCREEN DOES NOT CREATE GENERIC API KEYS.")
            actionText: qsTr("ACTIVATE LICENSE")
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
