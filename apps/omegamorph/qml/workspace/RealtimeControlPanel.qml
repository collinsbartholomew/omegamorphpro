pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ColumnLayout {
    id: root

    objectName: "realtimeControlPanel"

    readonly property bool compact: width < Metrics.mobileBreakpoint

    // Transient "Stopping…" state (original vocabulary): armed when the stop
    // button is pressed and cleared when the session actually ends or after
    // a grace period so a failed stop never latches the label.
    property bool stopping: false
    readonly property bool sessionActive: Session.active === true
    onSessionActiveChanged: if (!root.sessionActive) { root.stopping = false; stopGraceTimer.stop() }
    Timer {
        id: stopGraceTimer
        interval: 5000
        onTriggered: root.stopping = false
    }

    property string modelFamily: "lucy"
    property string modelId: ""
    property var version: null
    property var stageControls: null
    property bool requireInput: true
    property alias promptComposer: promptComposer

    readonly property bool authenticated: App.authenticated !== undefined ? Boolean(App.authenticated) : true
    readonly property bool maintenance: App.maintenanceMode !== undefined ? Boolean(App.maintenanceMode) : false
    readonly property bool rtcAvailable: Config.rtcEnabled !== undefined ? Boolean(Config.rtcEnabled) : typeof Config.hasCapability === "function" ? Config.hasCapability("rtc") : true
    readonly property bool recordingAvailable: typeof Config.hasCapability === "function" ? Config.hasCapability("recording") : true
    readonly property string recordingUnavailableReason: typeof Config.capabilityUnavailableReason === "function" ? Config.capabilityUnavailableReason("recording") : ""
    readonly property bool generationSupported: root.booleanVersionField(["generationSupported", "realtimeSupported"], true)
    readonly property bool supportsReference: {
        const configured = root.versionField(["supportsReferenceImages", "supportsReference", "referenceImages"], undefined)
        if (configured !== undefined)
            return Boolean(configured)
        return root.modelFamily !== "lucy-restyle" && root.modelId !== "lucy-2.1"
    }
    readonly property bool supportsEnhance: root.booleanVersionField(["supportsEnhancePrompt", "supportsEnhance"], true)
    readonly property real standardRate: root.creditRate(false)
    readonly property real fastRate: root.creditRate(true)
    readonly property bool supportsFastHd: {
        const configured = root.versionField(["supportsFastHd", "supportsFastMode", "fastSupported"], undefined)
        return configured !== undefined ? Boolean(configured) : root.fastRate > 0
    }
    readonly property string startDisabledReason: {
        if (root.modelId.length === 0)
            return qsTr("SELECT A MODEL VERSION BEFORE STARTING")
        if (!root.generationSupported)
            return root.generationDisabledReason()
        if (root.maintenance)
            return App.maintenanceMessage !== undefined && String(App.maintenanceMessage).length > 0 ? String(App.maintenanceMessage) : qsTr("REALTIME GENERATION IS TEMPORARILY UNAVAILABLE")
        if (Session.stateName === "maintenance")
            return Session.lastError.length > 0 ? Session.lastError : qsTr("REALTIME GENERATION IS UNDER MAINTENANCE")
        if (Session.stateName === "insufficient_credits")
            return Session.lastError.length > 0 ? Session.lastError : qsTr("NOT ENOUGH CREDITS TO START A REALTIME SESSION")
        if (!root.authenticated)
            return qsTr("SIGN IN BEFORE STARTING A REALTIME SESSION")
        if (!root.rtcAvailable)
            return typeof Config.capabilityUnavailableReason === "function" ? Config.capabilityUnavailableReason("rtc") : qsTr("REALTIME MEDIA IS UNAVAILABLE IN THIS BUILD")
        if (root.requireInput && !Media.sourceActive)
            return qsTr("CHOOSE A CAMERA, UPLOADED VIDEO, OR BUNDLED EXAMPLE BEFORE STARTING")
        if (Session.canStart !== undefined && !Session.canStart && !Session.active)
            return qsTr("THE SESSION IS NOT READY TO START")
        return ""
    }
    readonly property bool canStart: root.startDisabledReason.length === 0 && !Session.active
    readonly property bool reconnectNowAvailable: Session.canReconnectNow !== undefined ? Boolean(Session.canReconnectNow) : true
    readonly property string pricingText: {
        if (root.standardRate <= 0)
            return ""
        if (root.supportsFastHd && root.fastRate > 0)
            return qsTr("720P: %1 CREDITS/SEC STANDARD, %2 CREDITS/SEC FAST HD").arg(root.rateText(root.standardRate)).arg(root.rateText(root.fastRate))
        return qsTr("720P: %1 CREDITS/SEC").arg(root.rateText(root.standardRate))
    }
    readonly property string sessionDetail: {
        if (Session.queuePosition !== undefined && Session.queuePosition > 0)
            return qsTr("QUEUE POSITION %1 OF %2").arg(Session.queuePosition).arg(Session.queueSize)
        if (Session.reconnecting && Session.reconnectAttempt !== undefined)
            return qsTr("RECONNECT ATTEMPT %1 OF %2").arg(Session.reconnectAttempt).arg(Session.maxReconnectAttempts)
        if (Session.generationSeconds !== undefined && Number(Session.generationSeconds) > 0)
            return qsTr("GENERATED %1 SECONDS").arg(Math.round(Number(Session.generationSeconds)))
        return ""
    }
    signal startRequested()
    signal signInRequested()
    signal addCreditsRequested()
    signal stopRequested()

    function versionField(names, fallback) {
        if (root.version === null || root.version === undefined || typeof root.version !== "object")
            return fallback
        for (let index = 0; index < names.length; ++index) {
            const value = root.version[names[index]]
            if (value !== undefined && value !== null)
                return value
        }
        return fallback
    }

    function booleanVersionField(names, fallback) {
        return Boolean(root.versionField(names, fallback))
    }

    function generationDisabledReason() {
        const reason = String(root.versionField(["generationDisabledReason", "disabledReason", "unavailableReason"], ""))
        return reason.length > 0 ? reason : qsTr("THIS MODEL VERSION DOES NOT SUPPORT REALTIME GENERATION")
    }

    function creditRate(fast) {
        const serverRate = Number(App.billingCreditsPerSecond)
        if (isFinite(serverRate) && serverRate > 0) {
            if (!fast)
                return serverRate
            const multiplier = Number(App.billingHdMultiplier)
            if (isFinite(multiplier) && multiplier > 0)
                return serverRate * multiplier
        }
        const directNames = fast ? ["fastCreditsPerSecond", "fastCredits", "hdCreditsPerSecond"] : ["standardCreditsPerSecond", "creditsPerSecond", "standardCredits"]
        const direct = Number(root.versionField(directNames, 0))
        if (isFinite(direct) && direct > 0)
            return direct
        const rates = root.versionField(["creditRates", "rates"], [])
        if (rates !== null && rates !== undefined && rates.length !== undefined) {
            for (let index = 0; index < rates.length; ++index) {
                const rate = rates[index]
                if (rate === null || rate === undefined || typeof rate !== "object")
                    continue
                const value = Number(fast ? rate.fastCreditsPerSecond : rate.standardCreditsPerSecond)
                if (isFinite(value) && value > 0)
                    return value
            }
        }
        return 0
    }

    function rateText(value) {
        return Number(value).toLocaleString(Qt.locale(), "f", Number(value) % 1 === 0 ? 0 : 2)
    }

    function toggleRecording() {
        if (Media.recording)
            return Media.stopRecording("user")
        if (!root.recordingAvailable || !Session.active)
            return false
        return Media.startRecording("")
    }

    function openRecording() {
        if (root.stageControls !== null && root.stageControls !== undefined && Media.recordingPath.length > 0)
            root.stageControls.downloadRecording()
    }

    function applyVersionCapabilities() {
        if (Session.active)
            return
        if (!root.supportsFastHd && Session.fastHd)
            Session.setFastHd(false)
        if (!root.supportsReference && String(Session.referenceImage).length > 0)
            Session.clearReferenceImage()
    }

    spacing: Metrics.spacingLg

    onVersionChanged: applyVersionCapabilities()
    onModelIdChanged: applyVersionCapabilities()
    Component.onCompleted: applyVersionCapabilities()

    RowLayout {
        Layout.fillWidth: true
        spacing: Metrics.spacingSm

        ConnectionPill {
            Layout.alignment: Qt.AlignVCenter
        }

        Text {
            Layout.fillWidth: true
            visible: root.sessionDetail.length > 0
            text: root.sessionDetail
            color: Colors.mutedForeground
            font: Theme.fontSmall
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideRight
            textFormat: Text.PlainText
        }
    }

    Text {
        Layout.fillWidth: true
        visible: Session.statusText.length > 0
        text: Session.statusText
        color: Session.stateName === "error" || Session.stateName === "insufficient_credits" ? Colors.destructive : Colors.mutedForeground
        font: Theme.fontSmall
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        Accessible.role: Accessible.StatusBar
        Accessible.name: text
    }

    Flow {
        Layout.fillWidth: true
        spacing: Metrics.spacingSm

        PrimaryButton {
            visible: !Session.active
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("START SESSION")
            accessibleName: qsTr("START REALTIME")
            enabled: root.canStart
            accessibleDescription: root.canStart ? qsTr("START THE SELECTED NATIVE REALTIME SESSION") : root.startDisabledReason
            onClicked: root.startRequested()
        }

        SecondaryButton {
            objectName: "controlStopButton"
            visible: Session.active
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: root.stopping ? qsTr("STOPPING…") : qsTr("STOP SESSION")
            enabled: !root.stopping
            accessibleName: qsTr("STOP SESSION")
            accessibleDescription: qsTr("STOP THE REALTIME SESSION AND ITS RECORDING")
            onClicked: {
                root.stopping = true
                stopGraceTimer.restart()
                root.stopRequested()
            }
        }

        SecondaryButton {
            visible: !root.authenticated
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("SIGN IN")
            accessibleDescription: qsTr("OPEN THE ACCOUNT PAGE BEFORE STARTING REALTIME GENERATION")
            onClicked: {
                root.signInRequested()
                if (typeof App.openAuth === "function")
                    App.openAuth()
            }
        }

        SecondaryButton {
            visible: Session.stateName === "insufficient_credits"
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("ADD CREDITS")
            accessibleDescription: qsTr("OPEN BILLING TO RESOLVE THE INSUFFICIENT CREDIT STATE")
            onClicked: {
                root.addCreditsRequested()
                if (typeof App.openBilling === "function")
                    App.openBilling()
            }
        }

        SecondaryButton {
            objectName: "reconnectNowButton"
            visible: Session.active && Session.reconnecting
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("RECONNECT NOW")
            enabled: root.reconnectNowAvailable
            accessibleDescription: enabled ? qsTr("SKIP THE REMAINING RECONNECT DELAY AND RETRY THE NATIVE REALTIME CONNECTION") : qsTr("REALTIME CREDENTIALS ARE ALREADY BEING REFRESHED, OR RECONNECTION IS PAUSED WHILE THE APPLICATION IS SUSPENDED")
            onClicked: Session.reconnect()
        }
    }

    Text {
        Layout.fillWidth: true
        visible: !Session.active && !root.canStart
        text: root.startDisabledReason
        color: Colors.mutedForeground
        font: Theme.fontSmall
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        Accessible.description: text
    }

    Text {
        Layout.fillWidth: true
        visible: Session.lastError.length > 0
        text: Session.lastError
        color: Colors.destructive
        font: Theme.fontSmall
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        Accessible.role: Accessible.AlertMessage
        Accessible.name: qsTr("SESSION ERROR: %1").arg(Session.lastError)
    }

    RealtimePromptComposer {
        id: promptComposer

        Layout.fillWidth: true
        maximumPromptCharacters: Number(root.versionField(["maximumPromptCharacters"], 3500))
        allowToggleEnhance: root.supportsEnhance
        showImageReference: root.supportsReference
        showFastHd: root.supportsFastHd
        disabled: !root.generationSupported
        placeholderText: root.modelFamily === "lucy-vton" ? qsTr("DESCRIBE THE CHANGES YOU WANT TO MAKE...") : root.modelFamily === "lucy-restyle" ? qsTr("DESCRIBE THE STYLE YOU WANT TO APPLY...") : qsTr("DESCRIBE THE EDITS YOU WANT TO APPLY...")
        onSubmitted: function(prompt, accepted) {
            if (typeof Session.notifyUserActivity === "function")
                Session.notifyUserActivity()
        }
    }

    GridLayout {
        Layout.fillWidth: true
        visible: root.pricingText.length > 0
        columns: root.compact ? 1 : 2
        columnSpacing: Metrics.spacingSm
        rowSpacing: Metrics.spacingSm

        Text {
            Layout.fillWidth: true
            text: root.pricingText
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
        }

        Text {
            Layout.fillWidth: root.compact
            visible: Session.active && Session.creditsPerSecond !== undefined && Session.creditsPerSecond > 0
            text: qsTr("LIVE RATE: %1 CREDITS/SEC").arg(root.rateText(Session.creditsPerSecond))
            color: Colors.foreground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
        }

        // Persistent credit balance beside the live rate (original
        // "Credits: " / "Credit Balance" header).
        CreditBalance {
            Layout.fillWidth: root.compact
            visible: root.authenticated
            showLabel: true
            credits: Billing.totalCredits
        }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: Metrics.dividerHeight
        color: Colors.border
        Accessible.ignored: true
    }

    Flow {
        Layout.fillWidth: true
        spacing: Metrics.spacingSm

        SecondaryButton {
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("CHANGE INPUT")
            accessibleDescription: qsTr("CHOOSE A CAMERA, UPLOADED VIDEO, OR BUNDLED EXAMPLE")
            onClicked: root.changeInputRequested()
        }

        SecondaryButton {
            visible: Media.sourceActive && (Media.sourceType === "upload" || Media.sourceType === "example")
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: Media.playing ? qsTr("PAUSE INPUT") : qsTr("PLAY INPUT")
            accessibleDescription: qsTr("CONTROL PLAYBACK OF THE LOCAL INPUT VIDEO")
            onClicked: Media.playing ? Media.pause() : Media.play()
        }

        SecondaryButton {
            visible: Media.cameraActive !== undefined && Media.cameraActive
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("TURN CAMERA OFF")
            accessibleDescription: qsTr("STOP THE ACTIVE CAMERA WITHOUT STOPPING THE REALTIME SESSION")
            onClicked: Media.stopCamera()
        }

        CheckBox {
            visible: Media.sourceType === "camera"
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("MIRROR CAMERA")
            checked: Media.mirrored !== undefined ? Media.mirrored : true
            enabled: Media.sourceType === "camera"
            font: Theme.fontSmall
            Accessible.role: Accessible.CheckBox
            Accessible.checkable: true
            Accessible.checked: Media.mirrored !== undefined ? Media.mirrored : true
            Accessible.name: qsTr("MIRROR CAMERA PREVIEW")
            Accessible.description: qsTr("FLIP ONLY THE LOCAL CAMERA PREVIEW HORIZONTALLY")
            onClicked: Media.mirrored = checked
        }
    }

    signal changeInputRequested()

    Flow {
        Layout.fillWidth: true
        spacing: Metrics.spacingSm

        PrimaryButton {
            visible: !Media.recording
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("START RECORDING")
            enabled: root.recordingAvailable && Session.active
            normalBackground: Colors.secondary
            hoveredBackground: Colors.surfaceHover
            pressedBackground: Colors.surfaceActive
            foregroundColor: Colors.foreground
            accessibleDescription: !root.recordingAvailable ? root.recordingUnavailableReason : Session.active ? qsTr("RECORD REMOTE OUTPUT FRAMES FOR UP TO FIVE MINUTES") : qsTr("START A REALTIME SESSION BEFORE RECORDING")
            onClicked: {
                if (!root.toggleRecording() && Media.lastError.length > 0)
                    App.notify(Media.lastError, "error")
            }
        }

        SecondaryButton {
            visible: Media.recording
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("STOP RECORDING")
            accessibleDescription: qsTr("FINISH AND SAVE THE CURRENT RECORDING")
            onClicked: root.toggleRecording()
        }

        SecondaryButton {
            visible: !Media.recording && Media.recordingPath.length > 0
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("DOWNLOAD RECORDING")
            accessibleDescription: qsTr("OPEN THE SAVED LOCAL RECORDING")
            onClicked: root.openRecording()
        }

        Text {
            width: Math.min(parent.width, implicitWidth)
            text: Media.recording ? qsTr("RECORDING OUTPUT; FIVE-MINUTE MAXIMUM") : Media.recordingPath.length > 0 ? qsTr("RECORDING SAVED LOCALLY") : root.recordingAvailable ? qsTr("RECORDING IS AVAILABLE DURING A REALTIME SESSION") : root.recordingUnavailableReason
            color: Media.recording ? Colors.success : Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
        }
    }

    Text {
        Layout.fillWidth: true
        visible: Media.lastError.length > 0 && Media.errorCode !== undefined && String(Media.errorCode).indexOf("recording") >= 0
        text: Media.lastError
        color: Colors.destructive
        font: Theme.fontSmall
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
    }

    Rectangle {
        objectName: "idleConfirmationBanner"
        Layout.fillWidth: true
        visible: Session.idleConfirmationOpen && App.activeDialog !== "idle-disconnect"
        color: Colors.warningMuted
        radius: Metrics.radiusBase
        border.color: Colors.warning
        border.width: Metrics.borderWidth
        implicitHeight: idleRow.implicitHeight + 2 * Metrics.spacingMd

        GridLayout {
            id: idleRow

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: Metrics.spacingMd
            columns: root.compact ? 1 : 2
            columnSpacing: Metrics.spacingMd
            rowSpacing: Metrics.spacingMd

            Text {
                Layout.fillWidth: true
                text: qsTr("STILL THERE? CONFIRM TO KEEP THE REALTIME SESSION CONNECTED (%1S).").arg(Session.idleSecondsRemaining)
                color: Colors.foreground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            PrimaryButton {
                Layout.fillWidth: root.compact
                Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                text: qsTr("KEEP SESSION")
                compact: true
                onClicked: Session.confirmActive()
            }
        }
    }
}
