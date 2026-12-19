pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import OmegaMorph

Rectangle {
    id: root

    property string connectionState: Session.stateName
    property string quality: Session.connectionQuality
    property bool reconnecting: Session.reconnecting
    property real roundTripTimeMs: Session.roundTripTimeMs
    property bool showLabel: true
    property real maxWidth: 260

    signal retryRequested()

    readonly property string lastError: Session.lastError
    readonly property bool errorState: root.connectionState === "error" && !root.reconnecting
    readonly property bool retryAvailable: root.errorState && Session.canReconnectNow === true

    readonly property string label: {
        if (root.reconnecting || root.connectionState === "reconnecting")
            return qsTr("RECONNECTING…")
        if (root.connectionState === "connecting")
            return qsTr("CONNECTING…")
        if (root.connectionState === "idle")
            return qsTr("NOT CONNECTED")
        if (root.errorState) {
            // Original failure vocabulary: timeout / WebSocket / signaling.
            const normalized = root.lastError.toLowerCase()
            if (normalized.indexOf("timeout") >= 0 || normalized.indexOf("timed out") >= 0)
                return qsTr("CONNECTION TIMEOUT - PLEASE TRY AGAIN")
            if (normalized.indexOf("websocket") >= 0 || normalized.indexOf("web socket") >= 0)
                return qsTr("WEBSOCKET CONNECTION FAILED")
            if (normalized.indexOf("signaling ") >= 0 || normalized.indexOf("signalling ") >= 0
                    || normalized === "signaling" || normalized === "signalling")
                return qsTr("SIGNALING ERROR")
            return qsTr("CONNECTION ERROR")
        }
        if (root.quality === "critical")
            return qsTr("POOR CONNECTION")
        if (root.quality === "poor")
            return qsTr("UNSTABLE CONNECTION")
        if (root.quality === "fair")
            return qsTr("FAIR CONNECTION")
        if (root.quality === "good")
            return qsTr("GOOD CONNECTION")
        return qsTr("CONNECTED")
    }
    readonly property string detail: {
        if (root.reconnecting || root.connectionState === "reconnecting")
            return qsTr("CONNECTION LOST. THE STREAM WILL RESUME ONCE IT'S BACK.")
        if (root.connectionState === "connecting")
            return qsTr("ESTABLISHING THE REALTIME MEDIA CONNECTION.")
        if (root.connectionState === "idle")
            return qsTr("NO REALTIME SESSION IS ACTIVE.")
        if (root.connectionState === "error")
            return Session.lastError.length > 0 ? Session.lastError : qsTr("THE REALTIME CONNECTION FAILED.")
        if (root.quality === "critical")
            return qsTr("VIDEO MAY STUTTER OR BLUR. A WIRED CONNECTION OR STRONGER WI-FI WILL HELP.")
        if (root.quality === "poor")
            return qsTr("THE CONNECTION IS UNSTABLE. PAUSE OTHER NETWORK ACTIVITY OR MOVE CLOSER TO YOUR ROUTER.")
        if (root.quality === "fair")
            return qsTr("THE CONNECTION IS USABLE BUT MAY OCCASIONALLY LAG.")
        if (root.quality === "good")
            return qsTr("REALTIME MEDIA IS FLOWING NORMALLY.")
        return qsTr("WAITING FOR CONNECTION QUALITY MEASUREMENTS.")
    }
    readonly property string latencyDetail: root.roundTripTimeMs >= 0 ? qsTr("ROUND TRIP: %1 MS").arg(Math.round(root.roundTripTimeMs)) : ""
    readonly property string fullDetail: root.detail + (root.latencyDetail.length > 0 ? " " + root.latencyDetail : "")
    readonly property int barCount: {
        if (root.reconnecting || root.connectionState === "connecting" || root.connectionState === "idle" || root.connectionState === "error")
            return 0
        if (root.quality === "critical")
            return 1
        if (root.quality === "poor")
            return 2
        if (root.quality === "fair")
            return 3
        if (root.quality === "good")
            return 4
        return 0
    }
    readonly property color tone: {
        if (root.reconnecting || root.connectionState === "reconnecting")
            return Colors.statusWarning
        if (root.connectionState === "error" || root.quality === "critical")
            return Colors.destructive
        if (root.quality === "poor")
            return Colors.statusWarning
        if (root.connectionState === "idle" || root.quality === "unknown")
            return Colors.mutedForeground
        return Colors.foreground
    }

    implicitWidth: Math.min(root.maxWidth, contentRow.implicitWidth + 2 * Metrics.spacingMd)
    implicitHeight: root.retryAvailable
            ? (Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin) + 2 * Metrics.borderWidth
            : Metrics.controlHeightSm
    width: implicitWidth
    height: implicitHeight
    radius: Metrics.radiusFull
    color: Colors.card
    border.color: root.tone === Colors.mutedForeground ? Colors.border : root.tone
    border.width: Metrics.borderWidth
    clip: true

    Accessible.role: Accessible.StaticText
    Accessible.name: root.label
    Accessible.description: root.fullDetail

    Row {
        id: contentRow
        anchors.centerIn: parent
        width: Math.min(implicitWidth, Math.max(0, root.width - 2 * Metrics.spacingMd))
        spacing: Metrics.spacingSm

        Row {
            id: signalBars

            spacing: Metrics.spacing2xs
            anchors.verticalCenter: parent.verticalCenter
            Accessible.ignored: true

            Repeater {
                model: 4
                delegate: Rectangle {
                    required property int index
                    width: Metrics.borderWidthStrong
                    height: Metrics.spacingXs + index * Metrics.borderWidthStrong
                    radius: Metrics.radiusFull
                    color: index < root.barCount ? root.tone : Colors.border
                }
            }
        }

        Text {
            visible: root.showLabel
            width: Math.min(implicitWidth, Math.max(0, contentRow.width - signalBars.width - contentRow.spacing
                    - (retryButton.visible ? retryButton.implicitWidth + contentRow.spacing : 0)))
            text: root.label
            color: root.tone
            font: Theme.fontSmall
            textFormat: Text.PlainText
            elide: Text.ElideRight
            anchors.verticalCenter: parent.verticalCenter
            Accessible.ignored: true
        }

        // Retry affordance while a recoverable failure is shown (original
        // "Reconnecting…" / reload-to-try-again behavior).
        Button {
            id: retryButton

            visible: root.retryAvailable
            text: qsTr("RETRY")
            font: Theme.fontSmall
            padding: Metrics.spacing2xs
            implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            implicitWidth: Math.max(implicitHeight, retryLabel.implicitWidth + 2 * padding)
            focusPolicy: Qt.StrongFocus
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("RETRY THE REALTIME CONNECTION")
            Accessible.description: root.fullDetail
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && retryButton.enabled)
                    retryButton.clicked()
                event.accepted = retryButton.enabled
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && retryButton.enabled)
                    retryButton.clicked()
                event.accepted = retryButton.enabled
            }
            onClicked: {
                Session.reconnect()
                root.retryRequested()
            }

            background: Rectangle {
                radius: Metrics.radiusFull
                color: retryButton.down ? Colors.hoverOverlay
                        : retryButton.hovered ? Colors.hoverOverlay : Colors.transparent
                border.width: retryButton.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                border.color: retryButton.activeFocus ? Colors.focusRingStrong : Colors.border
            }

            contentItem: Text {
                id: retryLabel

                text: retryButton.text
                color: root.tone
                font: retryButton.font
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }
        }
    }

    MouseArea {
        id: hoverArea
        anchors.fill: parent
        acceptedButtons: Qt.NoButton
        hoverEnabled: true
        Accessible.ignored: true
    }

    Tooltip {
        x: Math.max(0, (root.width - width) / 2)
        y: -implicitHeight - Metrics.spacingXs
        text: root.fullDetail
        shown: hoverArea.containsMouse
    }
}
