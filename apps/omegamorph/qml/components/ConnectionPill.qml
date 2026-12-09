pragma ComponentBehavior: Bound
import QtQuick
import OmegaMorph

Rectangle {
    id: root

    property string connectionState: Session.stateName
    property string quality: Session.connectionQuality
    property bool reconnecting: Session.reconnecting
    property real roundTripTimeMs: Session.roundTripTimeMs
    property bool showLabel: true
    property real maxWidth: 260

    readonly property string label: {
        if (root.reconnecting || root.connectionState === "reconnecting")
            return qsTr("Reconnecting…")
        if (root.connectionState === "connecting")
            return qsTr("Connecting…")
        if (root.connectionState === "idle")
            return qsTr("Not connected")
        if (root.connectionState === "error")
            return qsTr("Connection error")
        if (root.quality === "critical")
            return qsTr("Poor connection")
        if (root.quality === "poor")
            return qsTr("Unstable connection")
        if (root.quality === "fair")
            return qsTr("Fair connection")
        if (root.quality === "good")
            return qsTr("Good connection")
        return qsTr("Connected")
    }
    readonly property string detail: {
        if (root.reconnecting || root.connectionState === "reconnecting")
            return qsTr("Connection lost. The stream will resume once it's back.")
        if (root.connectionState === "connecting")
            return qsTr("Establishing the realtime media connection.")
        if (root.connectionState === "idle")
            return qsTr("No realtime session is active.")
        if (root.connectionState === "error")
            return Session.lastError.length > 0 ? Session.lastError : qsTr("The realtime connection failed.")
        if (root.quality === "critical")
            return qsTr("Video may stutter or blur. A wired connection or stronger Wi-Fi will help.")
        if (root.quality === "poor")
            return qsTr("The connection is unstable. Pause other network activity or move closer to your router.")
        if (root.quality === "fair")
            return qsTr("The connection is usable but may occasionally lag.")
        if (root.quality === "good")
            return qsTr("Realtime media is flowing normally.")
        return qsTr("Waiting for connection quality measurements.")
    }
    readonly property string latencyDetail: root.roundTripTimeMs >= 0 ? qsTr("Round trip: %1 ms").arg(Math.round(root.roundTripTimeMs)) : ""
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
    implicitHeight: Metrics.controlHeightSm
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
            width: Math.min(implicitWidth, Math.max(0, contentRow.width - signalBars.width - contentRow.spacing))
            text: root.label
            color: root.tone
            font: Theme.fontSmall
            textFormat: Text.PlainText
            elide: Text.ElideRight
            anchors.verticalCenter: parent.verticalCenter
            Accessible.ignored: true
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
