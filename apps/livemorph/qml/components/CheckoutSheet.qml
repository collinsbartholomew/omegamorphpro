import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import LiveMorph

Item {
    id: root
    objectName: "checkoutSheet"
    anchors.fill: parent
    visible: open
    z: Theme.zSheet

    property bool open: false
    property string checkoutUrl: ""
    property string orderId: ""
    // Server-stored provider reference (Paystack reference / NOWPayments
    // payment_id) for this order — forwarded with `completed` so the verify
    // call addresses the right upstream transaction.
    property string providerRef: ""
    property string statusText: qsTr("COMPLETE PAYMENT BELOW")
    property bool verifying: false
    property var previousFocus: null

    signal closed()
    signal completed(string orderId, string reference)

    function checkoutHostAllowed(url) {
        var host = url.substring(8).split("/")[0].toLowerCase()
        if (!host)
            return false
        var apiHost = ""
        try {
            apiHost = String(Config.apiBaseUrl).replace(/^https?:\/\//, "").split("/")[0].toLowerCase()
        } catch (error) {}
        if (apiHost && host === apiHost)
            return true
        return host === "paystack.com" || host.endsWith(".paystack.com")
            || host === "nowpayments.io" || host.endsWith(".nowpayments.io")
            // Flutterwave v4 card orders carry a 3-D Secure redirect (the
            // backend surfaces next_action.redirect_url as authorization_url);
            // that page is hosted by Flutterwave itself (checkout + the
            // sandbox redirect service in the v4 docs).
            || host === "flutterwave.com" || host.endsWith(".flutterwave.com")
            || host === "flutterwave.cloud" || host.endsWith(".flutterwave.cloud")
    }

    function openCheckout(url, oid, ref) {
        var cleanUrl = (url || "").trim()
        if (!cleanUrl.length || cleanUrl.indexOf("https://") !== 0) {
            App.notify(qsTr("INVALID CHECKOUT URL"), "error", "payment")
            return
        }
        if (!checkoutHostAllowed(cleanUrl)) {
            App.notify(qsTr("REFUSING CHECKOUT URL FROM AN UNRECOGNIZED HOST"), "error", "payment")
            return
        }
        previousFocus = Window.window ? Window.window.activeFocusItem : null
        checkoutUrl = cleanUrl
        orderId = oid || ""
        // Explicit ref wins; otherwise look up the provider_ref BackendClient
        // stored when the order was created (deep-link returns etc.).
        providerRef = (ref || "")
        if (!providerRef.length && orderId.length && Backend.providerRefForOrder)
            providerRef = Backend.providerRefForOrder(orderId)
        verifying = false
        open = true
        statusText = qsTr("BROWSER OPENED. RETURN HERE WHEN YOUR PAYMENT IS COMPLETE.")
        Backend.openExternal(checkoutUrl)
        Qt.callLater(closeButton.forceActiveFocus)
    }

    onOpenChanged: {
        if (open)
            App.modalOpened("checkout")
        else
            App.modalClosed("checkout")
    }
    Component.onDestruction: App.modalClosed("checkout")

    function close() {
        open = false
        verifying = false
        verifyWatchdog.stop()
        checkoutUrl = ""
        orderId = ""
        providerRef = ""
        statusText = qsTr("COMPLETE PAYMENT BELOW")
        closed()
        if (previousFocus) {
            var target = previousFocus
            previousFocus = null
            if (target)
                Qt.callLater(target.forceActiveFocus)
        }
    }

    // Verify state is RESPONSE-DRIVEN: the button stays busy until a verify /
    // status response for THIS order arrives (or the request fails). The
    // watchdog only fires when no response ever came back (network hang).
    function orderMatches(result) {
        if (!root.open || !root.orderId.length)
            return false
        var oid = String(result.order_id || result.id || "")
        return oid.length > 0 && oid === root.orderId
    }

    function statusTextFor(result) {
        const st = String(result.status || result.crypto_status || "").toLowerCase()
        if (st === "provisioned" || result.provisioned === true)
            return qsTr("PAYMENT CONFIRMED — CREDITS ADDED")
        if (st === "failed" || st === "expired" || st === "cancelled" || st === "refunded")
            return qsTr("PAYMENT %1 — NO CREDITS WERE ADDED. START A NEW ORDER.").arg(st)
        if (result.in_flight || st === "pending" || st === "creating" || st === "paid"
            || st === "confirming" || st === "sending" || st === "waiting")
            return qsTr("STILL PROCESSING — THE PAYMENT HAS NOT SETTLED YET")
        return root.statusText
    }

    function onVerifyResponse(result) {
        if (!root.orderMatches(result))
            return
        root.verifying = false
        verifyWatchdog.stop()
        var txt = statusTextFor(result)
        if (txt.length)
            root.statusText = txt
    }

    Accessible.role: Accessible.Dialog
    Accessible.name: qsTr("SECURE CHECKOUT")
    Keys.onTabPressed: closeButton.forceActiveFocus()
    Keys.onBacktabPressed: closeButton.forceActiveFocus()

    Rectangle {
        anchors.fill: parent
        color: Colors.overlayScrim
        MouseArea { anchors.fill: parent; onClicked: root.close() }
    }

    Rectangle {
        id: card
        anchors.centerIn: parent
        width: Math.min(parent.width - 48, 560)
        height: Math.min(parent.height - 48, 500)
        radius: Theme.radiusLg
        color: Colors.surfaceOverlay
        border.color: Colors.surfaceBorderStrong
        border.width: 1
        clip: true
        MouseArea { anchors.fill: parent }

        CornerTicks {
            anchors.fill: parent
            inset: 10
            tickSize: 10
            thickness: 1
            color: Colors.accent40
            z: Theme.zLocal2
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 88
                clip: true

                Honeycomb {
                    anchors.fill: parent
                    cellSize: Theme.honeycombCellLg
                    lineColor: Colors.honeycombLineFaint
                    focusX: width * 0.85
                    focusY: height * 0.5
                    fadeRadius: width * 0.55
                    depthEvery: 7
                    circuitEvery: 11
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 24
                    anchors.rightMargin: 16
                    spacing: Theme.spacingMd
                    HexBadge {
                        size: 42
                        iconName: "shield-check"
                        iconSize: 19
                        lineWidth: 1.5
                        lineColor: Colors.accent40
                        fillColor: Colors.accent10
                        iconColor: Colors.accent
                        Layout.alignment: Qt.AlignVCenter
                    }
                    Column {
                        Layout.fillWidth: true
                        spacing: 3
                        Text {
                            text: qsTr("SECURE PAYMENT")
                            color: Colors.textMuted
                            font.family: Theme.fontLabel.family
                            font.pixelSize: Theme.fontLabel.pixelSize
                            font.weight: Font.Bold
                            font.letterSpacing: 1.2
                        }
                        Text {
                            width: parent.width
                            text: qsTr("CHECKOUT")
                            color: Colors.textPrimary
                            font.family: Theme.fontHeadline.family
                            font.pixelSize: Theme.fontHeadline.pixelSize
                            font.weight: Font.Bold
                            elide: Text.ElideRight
                        }
                    }
                    IconButton {
                        id: closeButton
                        name: "x"
                        accessibleName: qsTr("CLOSE CHECKOUT")
                        onClicked: root.close()
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: Colors.surfaceBorder
            }

            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                contentWidth: width
                contentHeight: checkoutContent.implicitHeight + 40
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: StyledScrollBar { thin: true }

                ColumnLayout {
                    id: checkoutContent
                    x: 24
                    y: 20
                    width: parent.width - 48
                    spacing: Theme.spacingXl

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingSm
                        Repeater {
                            model: [
                                { number: "01", label: qsTr("PAY ONLINE") },
                                { number: "02", label: qsTr("RETURN") },
                                { number: "03", label: qsTr("CONFIRM") }
                            ]
                            delegate: RowLayout {
                                required property var modelData
                                required property int index
                                Layout.fillWidth: true
                                spacing: Theme.spacingSm
                                HexBadge {
                                    size: 28
                                    iconName: index === 0 ? "external-link" : index === 1 ? "undo-2" : "check"
                                    iconSize: 13
                                    lineColor: index === 0 ? Colors.accent : Colors.surfaceBorder
                                    fillColor: index === 0 ? Colors.accent10 : Colors.surfaceRaised
                                    iconColor: index === 0 ? Colors.accent : Colors.textMuted
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: modelData.number + "  " + modelData.label
                                    color: index === 0 ? Colors.textPrimary : Colors.textMuted
                                    font.family: Theme.fontSmall.family
                                    font.pixelSize: Theme.fontSmall.pixelSize
                                    font.weight: index === 0 ? Font.Bold : Font.Normal
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: statusBlock.implicitHeight + 28
                        color: Colors.surfaceRaised
                        border.color: Colors.surfaceBorderSubtle
                        border.width: 1
                        radius: Theme.radiusMd

                        Column {
                            id: statusBlock
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: 16
                            spacing: Theme.spacingMd
                            Text {
                                width: parent.width
                                text: root.statusText
                                color: Colors.textPrimary
                                font.family: Theme.fontUi.family
                                font.pixelSize: Theme.fontUi.pixelSize
                                font.weight: Font.Bold
                                wrapMode: Text.WordWrap
                                lineHeight: 1.4
                            }
                            Text {
                                width: parent.width
                                text: qsTr("COMPLETE THE HOSTED PAYMENT IN YOUR BROWSER. YOUR ORDER STAYS LINKED HERE, SO YOU CAN VERIFY IT WITHOUT CHECKING OUT AGAIN.")
                                color: Colors.textSecondary
                                font.family: Theme.fontUi.family
                                font.pixelSize: Theme.fontSmall.pixelSize
                                wrapMode: Text.WordWrap
                                lineHeight: 1.45
                            }
                        }
                    }

                    Rectangle {
                        visible: root.orderId.length > 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: 40
                        color: Colors.surfaceBase
                        border.color: Colors.surfaceBorderSubtle
                        border.width: 1
                        radius: Theme.radiusMd
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            Text {
                                text: qsTr("ORDER")
                                color: Colors.textMuted
                                font.family: Theme.fontMicro.family
                                font.pixelSize: Theme.fontMicro.pixelSize
                                font.letterSpacing: 1
                            }
                            Text {
                                Layout.fillWidth: true
                                text: root.orderId
                                color: Colors.textSecondary
                                font.family: Theme.fontMono.family
                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                elide: Text.ElideMiddle
                            }
                        }
                    }

                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 44
                        iconName: "external-link"
                        text: qsTr("REOPEN SECURE CHECKOUT")
                        enabled: root.checkoutUrl.length > 0
                        onClicked: if (root.checkoutUrl.length) Backend.openExternal(root.checkoutUrl)
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 68
                color: Colors.surfaceRaised
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: 1
                    color: Colors.surfaceBorder
                }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 20
                    anchors.rightMargin: 20
                    spacing: Theme.spacingMd
                    GhostButton {
                        // "Close", not "Cancel": nothing is being cancelled —
                        // the order stays pending server-side and can be
                        // resumed from the in-flight banner / drawer.
                        text: qsTr("CLOSE")
                        onClicked: root.close()
                    }
                    Item { Layout.fillWidth: true }
                    PrimaryButton {
                        Layout.preferredWidth: 220
                        Layout.preferredHeight: 44
                        iconName: "refresh"
                        text: root.verifying ? qsTr("CHECKING PAYMENT") : qsTr("RECHECK PAYMENT")
                        busy: root.verifying
                        enabled: root.orderId.length > 0 && !root.verifying
                        onClicked: {
                            if (root.verifying)
                                return
                            root.verifying = true
                            root.statusText = qsTr("CHECKING PAYMENT…")
                            // Forward the provider_ref captured at order
                            // creation (or passed in) — never a blank ref.
                            root.completed(root.orderId, root.providerRef)
                            // Watchdog only: real reset comes from the
                            // response handlers above.
                            verifyWatchdog.restart()
                        }
                        Timer {
                            id: verifyWatchdog
                            interval: 60000
                            onTriggered: {
                                root.verifying = false
                                root.statusText = qsTr("NO RESPONSE FROM THE SERVER — TRY AGAIN")
                            }
                        }
                    }
                }
            }
        }
    }

    // Response-driven verify state + terminal payment statuses for this order.
    Connections {
        target: Backend
        function onPaymentOrderVerified(result) { root.onVerifyResponse(result) }
        function onPaymentOrderStatusReceived(status) { root.onVerifyResponse(status) }
        function onRequestFailed(ep, err) {
            if (!root.open || !root.verifying)
                return
            if (!ep.endsWith("/payments/orders/verify"))
                return
            root.verifying = false
            verifyWatchdog.stop()
            root.statusText = qsTr("COULD NOT VERIFY THE PAYMENT: %1").arg(err)
        }
    }
}
