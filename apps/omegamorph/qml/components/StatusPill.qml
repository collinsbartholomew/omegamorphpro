import OmegaMorph
import QtQuick

Rectangle {
    id: root

    property string text: ""
    property string status: "idle"
    property bool showDot: true
    property real maxWidth: 260
    readonly property string effectiveText: text.length > 0 ? text : statusLabel
    readonly property string normalizedStatus: status.toLowerCase()
    readonly property bool error: normalizedStatus === "error" || normalizedStatus === "critical"
            || normalizedStatus === "failed" || normalizedStatus === "failure"
            || normalizedStatus === "offline" || normalizedStatus === "disconnected"
            || normalizedStatus === "insufficient_credits" || normalizedStatus === "insufficient-credits"
    readonly property bool active: normalizedStatus === "connected" || normalizedStatus === "live"
            || normalizedStatus === "generating" || normalizedStatus === "active"
            || normalizedStatus === "online" || normalizedStatus === "success"
            || normalizedStatus === "complete" || normalizedStatus === "completed"
            || normalizedStatus === "submitted"
    readonly property bool pending: normalizedStatus === "connecting" || normalizedStatus === "cooldown"
            || normalizedStatus === "pending" || normalizedStatus === "warning"
            || normalizedStatus === "poor" || normalizedStatus === "unstable"
    readonly property bool informative: normalizedStatus === "info" || normalizedStatus === "information"
    readonly property color successColor: Colors.statusSuccess
    readonly property color warningColor: Colors.statusWarning
    readonly property color accentColor: error ? Colors.destructive
            : active ? successColor
            : pending ? warningColor
            : informative ? Colors.accent
            : Colors.mutedForeground
    readonly property string statusLabel: {
        switch (normalizedStatus) {
        case "idle": return qsTr("IDLE")
        case "connecting": return qsTr("CONNECTING")
        case "connected": return qsTr("CONNECTED")
        case "live": return qsTr("LIVE")
        case "generating": return qsTr("GENERATING")
        case "cooldown": return qsTr("COOLDOWN")
        case "error": return qsTr("ERROR")
        case "critical": return qsTr("POOR CONNECTION")
        case "poor":
        case "unstable": return qsTr("UNSTABLE CONNECTION")
        case "offline": return qsTr("OFFLINE")
        case "disconnected": return qsTr("DISCONNECTED")
        case "online": return qsTr("ONLINE")
        case "success": return qsTr("SUCCESS")
        case "complete":
        case "completed": return qsTr("COMPLETE")
        case "submitted": return qsTr("SUBMITTED")
        case "pending": return qsTr("PENDING")
        case "warning": return qsTr("WARNING")
        case "info":
        case "information": return qsTr("INFORMATION")
        case "insufficient_credits":
        case "insufficient-credits": return qsTr("INSUFFICIENT CREDITS")
        default: return root.status
        }
    }

    implicitWidth: Math.min(maxWidth, row.implicitWidth + 2 * Metrics.spacingSm)
    implicitHeight: Math.max(Metrics.spacingLg + Metrics.spacingXs, label.implicitHeight + Metrics.spacingXs)
    width: implicitWidth
    height: implicitHeight
    clip: true
    color: normalizedStatus === "idle" || normalizedStatus === "neutral" || normalizedStatus.length === 0
            ? Colors.secondary
            : error ? Colors.statusErrorMuted
            : active ? Colors.statusSuccessMuted
            : pending ? Colors.statusWarningMuted
            : informative ? Colors.accentMuted
            : Colors.secondary
    border.width: Metrics.borderWidth
    border.color: normalizedStatus === "idle" || normalizedStatus === "neutral" || normalizedStatus.length === 0
            ? Colors.border
            : error ? Colors.statusErrorMuted
            : active ? Colors.statusSuccessMuted
            : pending ? Colors.statusWarningMuted
            : informative ? Colors.accentMuted
            : Colors.border
    radius: Metrics.radiusFull

    Accessible.role: Accessible.StatusBar
    Accessible.name: root.effectiveText

    Row {
        id: row

        anchors.centerIn: parent
        spacing: root.showDot ? Metrics.spacingSm : 0

        // Hex status dot (brand motif): a flat-top hexagon glyph replaces the
        // circular dot, matching the original Obsidian Hex status pill.
        Hexagon {
            size: 9
            lineWidth: 0
            fillColor: root.accentColor
            visible: root.showDot
            anchors.verticalCenter: parent.verticalCenter
            Accessible.ignored: true
        }

        Text {
            id: label

            width: Math.min(implicitWidth, Math.max(0, root.maxWidth - 2 * Metrics.spacingSm
                    - (root.showDot ? Metrics.spacingSm + row.spacing : 0)))
            text: root.effectiveText
            textFormat: Text.PlainText
            color: root.accentColor
            font.family: Theme.fontSmall.family
            font.pixelSize: Theme.fontSmall.pixelSize
            font.weight: Theme.fontWeightMedium
            font.capitalization: Font.AllUppercase
            font.letterSpacing: Theme.trackingWide
            elide: Text.ElideRight
            anchors.verticalCenter: parent.verticalCenter
            Accessible.ignored: true
        }
    }
}
