import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import LiveMorph

/**
 * Payment in-flight banner (Electron M1, ground truth):
 *   bg-accent/[0.06] strip with border-b accent/15 (bottom only)
 *   hex mode badge · bold label · mm:ss elapsed pill · order id
 *   "RESUME" action + dismiss — both shared accessible buttons (44px
 *   banner, ≥36px targets), never mouse-only hit areas.
 */
Rectangle {
    id: root
    property bool active: false
    property string orderId: ""
    property int elapsedSec: 0
    property string mode: "card" // card | crypto
    property string statusHint: ""
    // Poll caps: card 60 × 5s (5 min), crypto 360 × 10s (60 min)
    property int pollCount: 0
    readonly property int pollCap: mode === "crypto" ? 360 : 60

    signal openPanel()

    visible: active
    height: visible ? 44 : 0
    radius: Theme.radiusXs
    color: Colors.accent06 // accent/[0.06]
    border.width: 1
    border.color: Colors.transparent
    Accessible.role: Accessible.StaticText
    Accessible.name: statusLabel.text
    // Electron: border-b accent/15 only
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Colors.accent15
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.spacingLg
        anchors.rightMargin: Theme.spacingXs
        spacing: Theme.gapCard

        // Mode hex badge
        HexBadge {
            size: 24
            iconName: root.mode === "crypto" ? "coins" : "credit-card"
            iconSize: 13
            lineWidth: 1
            lineColor: Colors.accent30
            fillColor: Colors.accent12
            iconColor: Colors.accentHover
            Layout.alignment: Qt.AlignVCenter
        }

        Text {
            id: statusLabel
            text: root.statusHint.length
                  ? root.statusHint
                  : (root.mode === "crypto"
                     ? qsTr("Confirming on blockchain")
                     : qsTr("Payment in progress"))
            color: Colors.textPrimary
            font.family: Theme.fontUi.family
            font.pixelSize: Theme.fontSmall.pixelSize
            font.weight: Font.Bold
            Layout.fillWidth: true
            elide: Text.ElideRight
        }

        // Elapsed pill (mono tabular)
        Rectangle {
            radius: Theme.radiusFull
            color: Colors.surfaceElevated
            border.color: Colors.surfaceBorderSubtle
            border.width: 1
            implicitWidth: elLbl.implicitWidth + 12
            implicitHeight: 22
            Layout.alignment: Qt.AlignVCenter
            Text {
                id: elLbl
                anchors.centerIn: parent
                text: {
                    var m = Math.floor(root.elapsedSec / 60)
                    var s = root.elapsedSec % 60
                    return (m < 10 ? "0" : "") + m + ":" + (s < 10 ? "0" : "") + s
                }
                color: Colors.textMuted
                font.pixelSize: Theme.fontMonoTiny.pixelSize
                font.family: Theme.fontMono.family
            }
        }

        Text {
            visible: root.orderId.length
            text: qsTr("Order %1").arg(root.orderId)
            color: Colors.textMuted
            font.pixelSize: Theme.fontMonoTiny.pixelSize
            font.family: Theme.fontMono.family
            Layout.fillWidth: true
            elide: Text.ElideMiddle
        }
        Item { Layout.fillWidth: !root.orderId.length }

        // "Resume" affordance — shared button reopens the credits drawer
        SecondaryButton {
            compact: true
            Layout.preferredHeight: 36
            text: qsTr("Resume")
            Accessible.name: qsTr("Resume payment in the credits panel")
            onClicked: root.openPanel()
        }

        // Single dismiss — shared icon button with an accessible name
        IconButton {
            name: "x"
            iconSize: 14
            emphasis: true
            accessibleName: qsTr("Dismiss payment banner")
            onClicked: {
                root.active = false
                root.orderId = ""
                root.elapsedSec = 0
                root.pollCount = 0
            }
        }
    }


    Timer {
        running: root.active
        interval: 1000
        repeat: true
        onTriggered: root.elapsedSec++
    }

    // Auto-poll within the backend's per-user status rate limit. The drawer
    // uses the same crypto cadence so simultaneous pollers stay below 20/min.
    Timer {
        running: root.active && root.orderId.length > 0 && root.pollCount < root.pollCap
        interval: root.mode === "crypto" ? 10000 : 5000
        repeat: true
        onTriggered: {
            root.pollCount++
            Backend.fetchOrderStatus(root.orderId)
            if (root.pollCount >= root.pollCap) {
                // Don't leave the banner polling forever — hand back to the
                // user with a notification.
                root.active = false
                root.statusHint = qsTr("Still confirming — check back later")
                Notifier.push(qsTr("Payment still pending"),
                              qsTr("Still confirming — check back later"), "warning", "payment")
            }
        }
    }

    function start(oid, paymentMode) {
        orderId = oid || ""
        mode = paymentMode || "card"
        statusHint = ""
        elapsedSec = 0
        pollCount = 0
        active = true
    }

    // Self-sufficient status handling: even if the window-level handlers miss
    // a poll (e.g. order-id mismatch after a re-login), the banner must stop
    // polling and retire on TERMINAL order states — never poll a dead order
    // until the cap.
    Connections {
        target: Backend
        function onPaymentOrderStatusReceived(status) {
            var oid = String(status.order_id || status.id || "")
            if (root.orderId.length && oid.length && oid !== root.orderId)
                return
            if (!root.active)
                return
            if (status.crypto_status)
                root.statusHint = status.crypto_status
            const s = String(status.status || "").toLowerCase()
            if (s === "provisioned" || s === "failed" || s === "expired"
                || s === "cancelled" || s === "refunded") {
                root.pollCount = root.pollCap // stops the poller (running condition)
                root.active = false
            }
        }
    }
}
