pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ColumnLayout {
    id: root

    objectName: "realtimeControlPanel"

    readonly property bool compact: width < Metrics.mobileBreakpoint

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
            return qsTr("Select a model version before starting")
        if (!root.generationSupported)
            return root.generationDisabledReason()
        if (root.maintenance)
            return App.maintenanceMessage !== undefined && String(App.maintenanceMessage).length > 0 ? String(App.maintenanceMessage) : qsTr("Realtime generation is temporarily unavailable")
        if (Session.stateName === "maintenance")
            return Session.lastError.length > 0 ? Session.lastError : qsTr("Realtime generation is under maintenance")
        if (Session.stateName === "insufficient_credits")
            return Session.lastError.length > 0 ? Session.lastError : qsTr("Not enough credits to start a realtime session")
        if (!root.authenticated)
            return qsTr("Sign in before starting a realtime session")
        if (!root.rtcAvailable)
            return typeof Config.capabilityUnavailableReason === "function" ? Config.capabilityUnavailableReason("rtc") : qsTr("Realtime media is unavailable in this build")
        if (root.requireInput && !Media.sourceActive)
            return qsTr("Choose a camera, uploaded video, or bundled example before starting")
        if (Session.canStart !== undefined && !Session.canStart && !Session.active)
            return qsTr("The session is not ready to start")
        return ""
    }
    readonly property bool canStart: root.startDisabledReason.length === 0 && !Session.active
    readonly property bool reconnectNowAvailable: Session.canReconnectNow !== undefined ? Boolean(Session.canReconnectNow) : true
    readonly property string pricingText: {
        if (root.standardRate <= 0)
            return ""
        if (root.supportsFastHd && root.fastRate > 0)
            return qsTr("720p: %1 credits/sec standard, %2 credits/sec Fast HD").arg(root.rateText(root.standardRate)).arg(root.rateText(root.fastRate))
        return qsTr("720p: %1 credits/sec").arg(root.rateText(root.standardRate))
    }
    readonly property string sessionDetail: {
        if (Session.queuePosition !== undefined && Session.queuePosition > 0)
            return qsTr("Queue position %1 of %2").arg(Session.queuePosition).arg(Session.queueSize)
        if (Session.reconnecting && Session.reconnectAttempt !== undefined)
            return qsTr("Reconnect attempt %1 of %2").arg(Session.reconnectAttempt).arg(Session.maxReconnectAttempts)
        if (Session.generationSeconds !== undefined && Number(Session.generationSeconds) > 0)
            return qsTr("Generated %1 seconds").arg(Math.round(Number(Session.generationSeconds)))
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
        return reason.length > 0 ? reason : qsTr("This model version does not support realtime generation")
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
            text: qsTr("Start realtime")
            enabled: root.canStart
            accessibleDescription: root.canStart ? qsTr("Start the selected native realtime session") : root.startDisabledReason
            onClicked: root.startRequested()
        }

        SecondaryButton {
            objectName: "controlStopButton"
            visible: Session.active
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("Stop session")
            accessibleName: qsTr("Stop session")
            accessibleDescription: qsTr("Stop the realtime session and its recording")
            onClicked: root.stopRequested()
        }

        SecondaryButton {
            visible: !root.authenticated
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("Sign in")
            accessibleDescription: qsTr("Open the account page before starting realtime generation")
            onClicked: {
                root.signInRequested()
                if (typeof App.openAuth === "function")
                    App.openAuth()
            }
        }

        SecondaryButton {
            visible: Session.stateName === "insufficient_credits"
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("Add credits")
            accessibleDescription: qsTr("Open billing to resolve the insufficient credit state")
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
            text: qsTr("Reconnect now")
            enabled: root.reconnectNowAvailable
            accessibleDescription: enabled ? qsTr("Skip the remaining reconnect delay and retry the native realtime connection") : qsTr("Realtime credentials are already being refreshed, or reconnection is paused while the application is suspended")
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
        Accessible.name: qsTr("Session error: %1").arg(Session.lastError)
    }

    RealtimePromptComposer {
        id: promptComposer

        Layout.fillWidth: true
        maximumPromptCharacters: Number(root.versionField(["maximumPromptCharacters"], 3500))
        allowToggleEnhance: root.supportsEnhance
        showImageReference: root.supportsReference
        showFastHd: root.supportsFastHd
        disabled: !root.generationSupported
        placeholderText: root.modelFamily === "lucy-vton" ? qsTr("Describe the garment or accessory to try on…") : root.modelFamily === "lucy-restyle" ? qsTr("Describe the style (e.g. Cyberpunk city)") : qsTr("Describe how you want to edit the video…")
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
            text: qsTr("Live rate: %1 credits/sec").arg(root.rateText(Session.creditsPerSecond))
            color: Colors.foreground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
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
            text: qsTr("Change input")
            accessibleDescription: qsTr("Choose a camera, uploaded video, or bundled example")
            onClicked: root.changeInputRequested()
        }

        SecondaryButton {
            visible: Media.sourceActive && (Media.sourceType === "upload" || Media.sourceType === "example")
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: Media.playing ? qsTr("Pause input") : qsTr("Play input")
            accessibleDescription: qsTr("Control playback of the local input video")
            onClicked: Media.playing ? Media.pause() : Media.play()
        }

        SecondaryButton {
            visible: Media.cameraActive !== undefined && Media.cameraActive
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("Turn camera off")
            accessibleDescription: qsTr("Stop the active camera without stopping the realtime session")
            onClicked: Media.stopCamera()
        }

        CheckBox {
            visible: Media.sourceType === "camera"
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("Mirror camera")
            checked: Media.mirrored !== undefined ? Media.mirrored : true
            enabled: Media.sourceType === "camera"
            font: Theme.fontSmall
            Accessible.role: Accessible.CheckBox
            Accessible.checkable: true
            Accessible.checked: Media.mirrored !== undefined ? Media.mirrored : true
            Accessible.name: qsTr("Mirror camera preview")
            Accessible.description: qsTr("Flip only the local camera preview horizontally")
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
            text: qsTr("Start recording")
            enabled: root.recordingAvailable && Session.active
            normalBackground: Colors.secondary
            hoveredBackground: Colors.surfaceHover
            pressedBackground: Colors.surfaceActive
            foregroundColor: Colors.foreground
            accessibleDescription: !root.recordingAvailable ? root.recordingUnavailableReason : Session.active ? qsTr("Record remote output frames for up to five minutes") : qsTr("Start a realtime session before recording")
            onClicked: {
                if (!root.toggleRecording() && Media.lastError.length > 0)
                    App.notify(Media.lastError, "error")
            }
        }

        SecondaryButton {
            visible: Media.recording
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("Stop recording")
            accessibleDescription: qsTr("Finish and save the current recording")
            onClicked: root.toggleRecording()
        }

        SecondaryButton {
            visible: !Media.recording && Media.recordingPath.length > 0
            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
            text: qsTr("Open recording")
            accessibleDescription: qsTr("Open the saved local recording")
            onClicked: root.openRecording()
        }

        Text {
            width: Math.min(parent.width, implicitWidth)
            text: Media.recording ? qsTr("Recording output; five-minute maximum") : Media.recordingPath.length > 0 ? qsTr("Recording saved locally") : root.recordingAvailable ? qsTr("Recording is available during a realtime session") : root.recordingUnavailableReason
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
                text: qsTr("Still there? Confirm to keep the realtime session connected (%1s).").arg(Session.idleSecondsRemaining)
                color: Colors.foreground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
            }

            PrimaryButton {
                Layout.fillWidth: root.compact
                Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                text: qsTr("Keep session")
                compact: true
                onClicked: Session.confirmActive()
            }
        }
    }
}
