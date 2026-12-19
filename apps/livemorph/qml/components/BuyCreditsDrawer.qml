import LiveMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

/**
 * BuyCredits drawer — original BuyCredits-*.js uses:
 *   fixed inset-0 + bg-black/70 backdrop
 *   panel-drawer w-[500px] slide-in-right
 */
Item {
    id: root
    objectName: "buyCreditsDrawer"

    property bool open: false
    property bool showRedemption: false
    property bool paymentFailed: false
    // Guards against double-click creating multiple paid orders.
    property bool creatingOrder: false
    property int pollCount: 0      // crypto poll counter (capped, like the banner)
    property bool cancelling: false
    property bool redeeming: false
    property string selectedKey: "mid"
    // Electron: NOTHING preselected — CTA stays "Pick a payment method above"
    // until the user chooses; Crypto is listed FIRST.
    property string payMethod: ""
    // Switching rails (or closing the drawer) must not leave plaintext card
    // data sitting in the form fields.
    onPayMethodChanged: flutterwaveCardForm.clear()
    // A method is only offered when the backend's /payments/packages response
    // advertises its provider. An empty list means "not fetched yet" — show
    // everything rather than hiding all methods on cold start.
    function providerAvailable(name) {
        var prov = (typeof Backend !== "undefined" && Backend.paymentProviders) ? Backend.paymentProviders : [];
        if (!prov || prov.length === 0)
            return true;
        return prov.indexOf(name) >= 0;
    }
    readonly property var methodModel: {
        var m = [];
        if (providerAvailable("nowpayments") || providerAvailable("crypto"))
            m.push({
            "id": "usdt",
            "label": qsTr("PAY WITH CRYPTO"),
            "subtitle": qsTr("USDT, USDC, SOL, TRX, TON & MORE · CONFIRMS IN <1 MIN · WORLDWIDE")
        });
        if (providerAvailable("paystack"))
            m.push({
            "id": "paystack",
            "label": qsTr("PAY IN NGN"),
            "subtitle": qsTr("NIGERIAN-ISSUED CARDS ONLY")
        });
        // v4 has no hosted checkout: the card rail collects the card fields
        // in-app (FlutterwaveCardForm); the backend encrypts them server-side
        // (the merchant key never ships in this binary). Offer the rail only
        // when the backend advertises it — never present a rail that would 400
        // at order time.
        if (providerAvailable("flutterwave"))
            m.push({
            "id": "flutterwave",
            "label": qsTr("PAY BY CARD (INTL)"),
            "subtitle": qsTr("VISA/MASTERCARD VIA FLUTTERWAVE · WORLDWIDE")
        });
        return m;
    }
    property string pendingOrderId: ""
    onPendingOrderIdChanged: {
        App.pendingPaymentOrderId = pendingOrderId
        // The provider ref belongs to the order — drop it with the order id.
        if (!pendingOrderId)
            pendingProviderRef = ""
    }
    // Server-stored provider reference (Paystack reference / NOWPayments
    // payment_id) of the pending order — used for the reopen/copy checkout
    // link (?iid= must be the provider's invoice id, NOT our order id) and
    // for verify calls.
    property string pendingProviderRef: ""
    property string cryptoAddress: ""
    property real cryptoAmount: 0
    property string cryptoCurrency: ""
    property string cryptoStatus: ""
    property real paymentStartedAt: 0
    property bool paymentSuccess: false
    property int lastPurchasedCredits: 0
    property string linkCopiedFlash: ""
    property string reason: ""
    // Electron: inline phase messages (paystackTimeout / cryptoTimeout /
    // cryptoStillProcessing / failure) rendered in the section, not toasts
    property string inlineError: ""
    property string inlineWarning: ""
    property int elapsedSecs: 0
    // Price-size ladder + static subtitle tags only — credit amounts and swap
    // durations are computed live from the backend package catalog (the "per"
    // field), so they can never drift from what the server actually grants.
    readonly property var tierConfig: ({
        "basic":   { "priceSize": 24, "subtitle": "" },
        "starter": { "priceSize": 25, "subtitle": "" },
        "mid":     { "priceSize": 27, "subtitle": qsTr("MOST CREATORS LAND HERE.") },
        "pro":     { "priceSize": 29, "subtitle": qsTr("FOR STUDIOS AND FULL SESSION DAYS.") }
    })
    // Electron HD_PACKAGE_KEYS: starter, mid, pro
    readonly property var hdTiers: ["starter", "mid", "pro"]
    // Coin brand colors/symbols live in Constants.cryptoLogos (single source).
    readonly property var coinLogos: Constants.cryptoLogos
    // One normalizer for BOTH sources: the live backend catalog (numeric
    // price_usd / price_ngn_kobo) and the Constants fallback (display strings
    // "$5" / "₦7,500", string credits "1,200"). Without this the fallback rows
    // lacked priceUsdNum/hd, breaking the savings badge and the CTA price.
    function normalizePackage(p) {
        // 0 means "rate not loaded yet"; never fabricate a burn rate, because
        // a placeholder would render as the real one. The pack rows degrade to
        // an empty duration until the backend bootstrap pushes the rate.
        const cps = (typeof Session !== "undefined" && Session.creditsPerSecond > 0) ? Session.creditsPerSecond : 0;
        const cred = Number(String(p.credits || 0).replace(/,/g, "")) || 0;
        var usd = (p.price_usd !== undefined && p.price_usd !== null && p.price_usd !== "")
            ? Number(p.price_usd)
            : Number(String(p.priceUsd || "0").replace(/[^0-9.]/g, ""));
        if (!isFinite(usd) || usd < 0) usd = 0;
        var naira = (p.price_ngn_kobo !== undefined && p.price_ngn_kobo !== null && p.price_ngn_kobo !== "")
            ? Number(p.price_ngn_kobo) / 100
            : Number(String(p.priceNgn || "0").replace(/[^0-9.]/g, ""));
        if (!isFinite(naira) || naira < 0) naira = 0;
        const key = String(p.key || "");
        const cfg = root.tierConfig[key] || {};
        return {
            "key": key,
            "name": String(p.name || key),
            "credits": cred,
            // Always derived from the live burn rate so it can never drift;
            // with no rate yet the label stays empty, never a guessed duration.
            "per": cps > 0 ? root.formatDuration(cred / cps) : "",
            "priceUsd": "$" + root.formatUsd(usd),
            "priceUsdNum": usd,
            "priceNgn": "\u20A6" + naira.toLocaleString(),
            "popular": !!p.popular,
            "hd": root.hdTiers.indexOf(key) >= 0,
            "subtitle": cfg.subtitle || "",
            "priceSize": cfg.priceSize || 18
        };
    }
    // Prefer the backend package catalog (live prices/credits); fall back to
    // Constants only until the first /payments/packages response arrives.
    readonly property var packageList: {
        const live = (typeof Backend !== "undefined" && Backend.paymentPackages && Backend.paymentPackages.length > 0);
        const src = live ? Backend.paymentPackages : Constants.creditPackages;
        const out = [];
        for (let i = 0; i < src.length; i++)
            out.push(root.normalizePackage(src[i]));
        return out;
    }
    // Stale-catalog guard: when the live catalog replaces the fallback (or
    // refreshes), a selected key that no longer exists must not leave a
    // price-less CTA — reselect the popular pack, else the first.
    onPackageListChanged: {
        var found = false;
        for (var i = 0; i < root.packageList.length; i++) {
            if (root.packageList[i].key === root.selectedKey) { found = true; break; }
        }
        if (!found && root.packageList.length > 0) {
            var pick = root.packageList[0];
            for (var j = 0; j < root.packageList.length; j++) {
                if (root.packageList[j].popular) { pick = root.packageList[j]; break; }
            }
            root.selectedKey = pick.key;
        } else if (!found) {
            root.selectedKey = "";
        }
    }

    // "$20" for whole dollars, "$19.99" otherwise — never rounds up to a
    // whole dollar the way toFixed(0) did for $19.995.
    function formatUsd(v) {
        var s = Number(v).toFixed(2);
        if (s.endsWith(".00")) s = s.slice(0, -3);
        else if (s.endsWith("0")) s = s.slice(0, -1);
        return s;
    }

    function resultOrderId(result) {
        return String(result.order_id || result.id || "")
    }

    function isCurrentOrder(result) {
        if (!root.pendingOrderId)
            return false
        const incoming = resultOrderId(result)
        return !incoming || incoming === root.pendingOrderId
    }

    function applyPaymentResult(result) {
        const balance = result.balance || {}
        if (balance.credit_balance === undefined)
            return
        const granted = Number(result.credits)
        if (result.credits !== undefined && isFinite(granted) && granted >= 0)
            root.lastPurchasedCredits = granted
        Auth.applyBalance(Number(balance.credit_balance), Number(balance.bonus_balance || 0))
        root.paymentFailed = false
        root.paymentSuccess = true
    }

    function showCryptoTracker() {
        if (root.cryptoAddress.length > 0)
            packagesFlick.contentY = Math.max(0, cryptoInvoicePanel.y - 12)
    }

    onCryptoAddressChanged: {
        if (root.cryptoAddress.length > 0)
            Qt.callLater(root.showCryptoTracker)
    }

    function formatElapsed(totalSecs) {
        var m = Math.floor(totalSecs / 60)
        var s = totalSecs % 60
        return m + ":" + (s < 10 ? "0" : "") + s
    }

    // Electron formatDuration: floor minutes, then compact "1h 23m" past an
    // hour — NO "~" prefix and no decimals.
    function formatDuration(totalSecs) {
        var mins = Math.floor(totalSecs / 60)
        if (mins < 60)
            return qsTr("%1 MIN").arg(mins)
        var h = Math.floor(mins / 60)
        var m = mins % 60
        return m > 0 ? qsTr("%1H %2M").arg(h).arg(m) : qsTr("%1H").arg(h)
    }

    function savingsPercent(idx) {
        if (idx === 0 || root.packageList.length < 2) return 0
        var base = root.packageList[0]
        var cur = root.packageList[idx]
        // Guard zero/NaN prices or credits (fallback rows pre-normalization)
        if (!(base.priceUsdNum > 0) || !(base.credits > 0)
            || !(cur.priceUsdNum > 0) || !(cur.credits > 0))
            return 0
        var basePerCredit = base.priceUsdNum / base.credits
        var thisPerCredit = cur.priceUsdNum / cur.credits
        if (!(basePerCredit > 0) || !isFinite(thisPerCredit))
            return 0
        return Math.round((1 - thisPerCredit / basePerCredit) * 100)
    }

    // Mirror the server normalization (trim + uppercase + no inner spaces) so
    // a pasted "ck-xxxx xxxx" still matches the stored hash.
    function normalizeCreditKey(raw) {
        return String(raw || "").replace(/\s+/g, "").toUpperCase()
    }

    function redeemKey() {
        if (root.redeeming) return
        var key = normalizeCreditKey(creditKeyInput.text)
        // Min length + charset check BEFORE the request: the server hashes
        // whatever it gets, so a malformed key would just burn a rate-limit
        // slot and return a generic 409.
        if (key.length < 8 || !/^[A-Z0-9-]+$/.test(key)) {
            root.inlineError = qsTr("ENTER A VALID CREDIT KEY (LETTERS, NUMBERS AND DASHES, AT LEAST 8 CHARACTERS)")
            App.notify(root.inlineError, "warning", "payment")
            return
        }
        root.inlineError = ""
        root.redeeming = true
        App.notify(qsTr("ACTIVATING CREDIT KEY\u2026"), "info", "payment")
        Backend.redeemCreditKey(key)
    }

    anchors.fill: parent
    visible: open

    // Poller must stop when the drawer closes (the resume banner owns polling).
    // Reopening with no pending order clears stale inline messages.
    onOpenChanged: {
        if (!open) {
            cryptoPoll.stop()
            // Never leave plaintext card data in the form behind a closed drawer.
            flutterwaveCardForm.clear()
        } else if (root.pendingOrderId.length > 0) {
            root.pollCount = 0
            cryptoPoll.restart() // resume polling a pending invoice on reopen
            if (root.cryptoAddress.length > 0)
                Qt.callLater(root.showCryptoTracker)
        } else {
            root.inlineError = ""
            root.inlineWarning = ""
        }
    }
    z: Theme.zDrawer

    // Escalation messages timer
    Timer {
        id: escalationTimer

        interval: 600000 // 10 minutes
        repeat: true
        running: root.open && root.pendingOrderId.length > 0 && root.cryptoAddress.length > 0
        onTriggered: {
            var elapsed = (Date.now() - root.paymentStartedAt) / 1000
            if (elapsed > 1800) {
                App.notify(qsTr("PAYMENT PENDING FOR OVER 30 MIN - CONTACT SUPPORT IF THIS PERSISTS"), "warning", "payment")
            } else {
                App.notify(qsTr("PAYMENT PENDING - ENSURE EXACT AMOUNT WAS SENT TO THE ADDRESS"), "info", "payment")
            }
        }
    }

    Timer {
        id: cryptoPoll

        interval: 10000
        repeat: true
        onTriggered: {
            if (root.pendingOrderId.length > 0 && root.cryptoAddress.length > 0) {
                if (++root.pollCount >= 360) { // ~60 min cap, same as the banner
                    cryptoPoll.stop();
                    root.inlineWarning = qsTr("STILL CONFIRMING ON THE NETWORK — YOU CAN CLOSE THIS PANEL; CREDITS LAND AUTOMATICALLY.");
                    return;
                }
                Backend.fetchOrderStatus(root.pendingOrderId);
            }
        }
    }


    Timer {
        id: elapsedTimer
        interval: 1000
        repeat: true
        running: root.open && root.cryptoAddress.length > 0 && root.paymentStartedAt > 0
        onTriggered: root.elapsedSecs = Math.floor((Date.now() - root.paymentStartedAt) / 1000)
    }

    // Scrim — original bg-black/70
    Rectangle {
        anchors.fill: parent
        color: Colors.overlayScrim
        opacity: root.open ? 1 : 0

        MouseArea {
            anchors.fill: parent
            onClicked: root.open = false
        }


    }

    // Drawer panel — panel-drawer w-[500px]
    Rectangle {
        id: drawer

        width: Math.min(Theme.buyCreditsDrawerWidth, root.width * 0.92)
        height: parent.height
        x: open ? root.width - width : root.width
        y: 0
        // Electron panel-drawer background: #17171f (surface-overlay)
        color: Colors.surfaceOverlay
        border.color: Colors.surfaceBorder
        border.width: 0

        Honeycomb {
            anchors.fill: parent
            cellSize: Theme.honeycombCell
            lineColor: Colors.honeycombLineFaint
            opacity: 0.18
        }

        // Panel hairline — solid white rule with hex ticks at the ends
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 1
            z: Theme.zLocal1
            color: Colors.white35
        }
        Hexagon {
            size: 8
            lineWidth: 1.5
            lineColor: Colors.accent
            anchors.left: parent.left
            anchors.leftMargin: Theme.spacingMd
            anchors.top: parent.top
            anchors.topMargin: -3
            z: Theme.zLocal1
        }
        Hexagon {
            size: 8
            lineWidth: 1.5
            lineColor: Colors.accent
            anchors.right: parent.right
            anchors.rightMargin: Theme.spacingMd
            anchors.top: parent.top
            anchors.topMargin: -3
            z: Theme.zLocal1
        }

        // Left edge border
        Rectangle {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: 1
            color: Colors.surfaceBorder
        }

        // Hex-tech corner frame (signature motif on drawer panels)
        CornerTicks {
            anchors.fill: parent
            inset: 6
            tickSize: 8
            thickness: 1
            color: Colors.accent30
            z: Theme.zLocal1
        }

        Rectangle {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.leftMargin: 1
            width: 1
            color: Colors.insetHighlightSoft
            opacity: 0.5
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            // Sticky header
            Rectangle {
                Layout.fillWidth: true
                height: Theme.drawerHeaderHeight
                color: Colors.surfaceRaised

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 1
                    color: Colors.surfaceBorder
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.padSection
                    anchors.rightMargin: Theme.spacingMd
                    spacing: Theme.spacingMd

                    HexBadge {
                        size: 38
                        iconName: "coins"
                        iconSize: 18
                        lineWidth: 1
                        lineColor: Colors.accent30
                        fillColor: Colors.accent12
                        iconColor: Colors.accentHover
                    }

                    ColumnLayout {
                        spacing: 2
                        Layout.fillWidth: true

                        Text {
                            text: qsTr("BUY CREDITS")
                            color: Colors.textPrimary
                            font.family: Theme.fontHeading.family
                            font.pixelSize: Theme.fontHeading.pixelSize
                            font.weight: Font.Bold
                        }

                    }

                    // Shared accessible close button (same component as the
                    // Settings drawer header) instead of a custom rectangle.
                    IconButton {
                        name: "x"
                        accessibleName: qsTr("CLOSE")
                        iconSize: 14
                        emphasis: true
                        width: 28; height: 28
                        radius: Theme.radiusFull
                        hoverColor: Colors.overlay50
                        onClicked: root.open = false
                    }

                }

            }

            // Reason banner (Electron: minToStart etc.) — in-flow strip below the
            // header so it never paints over the balance bar
            Rectangle {
                visible: root.reason.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: visible ? reasonLbl.implicitHeight + 20 : 0
                radius: Theme.radiusSm
                clip: true
                color: Colors.statusWarning05
                border.color: Colors.statusWarning20
                border.width: 1
                Text {
                    id: reasonLbl
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Theme.gapCard
                    text: root.reason
                    color: Colors.statusWarning
                    font.pixelSize: Theme.fontMono.pixelSize
                    wrapMode: Text.WordWrap
                }
            }

            // Balance bar (Electron: px-6 py-2.5 border-b bg-surface-base/50)
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 40
                color: Colors.base50
                Rectangle { anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom; height: 1; color: Colors.surfaceBorderSubtle }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.spacingXl
                    anchors.rightMargin: Theme.spacingXl
                    spacing: Theme.spacingSm

                                        SectionHeader {
                        text: qsTr("BALANCE");
                        Layout.fillWidth: true;
                    }
                    Item { Layout.fillWidth: true }
                    Text {
                        text: Auth.creditBalance.toLocaleString(Qt.locale(I18n.uiLocaleName()), 'f', 0)
                        color: Colors.textPrimary
                        font.family: Theme.fontMono.family
                        font.pixelSize: Theme.fontXl.pixelSize
                        font.weight: Font.Bold
                    }
                    Text {
                        text: qsTr("(%n MINUTE)", "(%n minutes)", Math.max(0, Math.floor((Auth.creditBalance + Auth.bonusBalance) / Math.max(0.1, Session.creditsPerSecond * 60))))
                        color: Colors.textMuted
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                    }
                }
            }

            // Package list (vertical for drawer density)
            Flickable {
                id: packagesFlick
                objectName: "packagesFlick"
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.topMargin: Theme.spacingMd
                contentWidth: width
                contentHeight: packagesCol.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: StyledScrollBar { thin: true }

                ColumnLayout {
                    id: packagesCol

                    spacing: Theme.gapCard
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: Theme.padSection
                    anchors.rightMargin: Theme.padSection

                    Repeater {
                        model: root.packageList

                        Rectangle {
                         property bool isSelected: root.selectedKey === modelData.key
                         activeFocusOnTab: true
                         Accessible.role: Accessible.Button
                         Accessible.name: modelData.name + " " + modelData.priceUsd
                         Accessible.focusable: true
                         Keys.onReturnPressed: root.selectedKey = modelData.key
                         Keys.onSpacePressed: root.selectedKey = modelData.key

                         Layout.fillWidth: true
                         Layout.preferredHeight: Math.max(64, pkgCol.implicitHeight + 24)
                         radius: Theme.radiusMd
                         color: isSelected ? Colors.accent06
                         : (pkgMa.containsMouse ? Colors.surfaceHover
                         : Colors.surfaceRaised)
                         border.color: isSelected ? Colors.accent
                         : (pkgMa.containsMouse ? Colors.accent40 : Colors.surfaceBorder)
                         border.width: isSelected ? 2 : 1

                         FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusMd }

                         // Selection corner ticks (selected only, no glow)
                         CornerTicks {
                             anchors.fill: parent
                             visible: isSelected
                             inset: 6
                             tickSize: 10
                             thickness: 2
                             color: Colors.accent
                             z: Theme.zLocal2
                         }

                         RowLayout {
                         anchors.fill: parent
                         anchors.leftMargin: 14
                         anchors.rightMargin: 14
                         spacing: Theme.spacingMd

                         // Index label
                         Text {
                         text: String(index + 1).padStart(2, "0")
                         color: isSelected ? Colors.accentMuted : Colors.textMuted
                         font.pixelSize: Theme.fontMonoTiny.pixelSize
                         font.family: Theme.fontMono.family
                         font.letterSpacing: 1
                         opacity: 0.5
                         }

                         ColumnLayout {
                         id: pkgCol
                         spacing: 1
                         Layout.fillWidth: true

                         RowLayout {
                          spacing: 6
                          Layout.fillWidth: true
                          Text {
                          text: modelData.name
                          Layout.fillWidth: true
                          elide: Text.ElideRight
                          color: Colors.textPrimary
                          font.pixelSize: modelData.popular ? 15 : 13
                          font.weight: Font.Bold
                          }
                          Rectangle {
                          visible: modelData.popular
                          height: 16
                          width: popLbl.implicitWidth + 10
                          radius: Theme.radiusFull
                          color: Colors.tierProBg
                          border.color: Colors.tierProBorder
                          border.width: 1
                          Layout.alignment: Qt.AlignVCenter
                          Text {
                          id: popLbl
                          anchors.centerIn: parent
                          text: qsTr("POPULAR")
                          color: Colors.tierProText
                          font.pixelSize: Theme.fontMicro.pixelSize
                          font.family: Theme.fontMono.family
                          font.weight: Font.Bold
                          font.letterSpacing: 1.0
                          }
                          }
                          Rectangle {
                          // HD badge by tier key AND server-side HD ladder
                          // (fail closed: hidden until bootstrap proves HD exists)
                          visible: modelData.hd === true && Backend.hdMultiplier > 1
                          height: 16
                          width: hdLabel.implicitWidth + 10
                          radius: Theme.radiusFull
                          color: Colors.surfaceElevated
                          border.color: Colors.surfaceBorder
                          border.width: 1
                          Layout.alignment: Qt.AlignVCenter
                          Text {
                          id: hdLabel
                          anchors.centerIn: parent
                          text: qsTr("HD")
                          color: Colors.textSecondary
                          font.pixelSize: Theme.fontMicro.pixelSize
                          font.family: Theme.fontMono.family
                          font.weight: Font.Bold
                          font.letterSpacing: 0.5
                          }
                          }
                         }

                                    Text {
                                        text: (modelData.per || "").length > 0
                                            ? qsTr("%1 CR · %2").arg(modelData.credits, modelData.per)
                                            : qsTr("%1 CR").arg(modelData.credits)
                                        color: Colors.textMuted
                                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                                        font.family: Theme.fontMono.family
                                    }

                                    Text {
                                        visible: (modelData.subtitle || "").length > 0
                                        text: modelData.subtitle || ""
                                        color: Colors.textSecondary
                                        font.pixelSize: Theme.fontLabel.pixelSize
                                        wrapMode: Text.WordWrap
                                        Layout.maximumWidth: 340 // ~36ch at 11px
                                    }
                                }

                                ColumnLayout {
                                    spacing: 1
                                    Layout.alignment: Qt.AlignRight

                                    RowLayout {
                                        spacing: 2
                                        Layout.alignment: Qt.AlignRight

                                        Text {
                                            visible: false
                                            text: "$"
                                            color: isSelected ? Colors.accentMuted : Colors.textMuted
                                            font.pixelSize: Theme.fontUi.pixelSize
                                            font.weight: Font.Normal
                                            Layout.alignment: Qt.AlignBottom
                                            bottomPadding: 3
                                        }

                                        Text {
                                            id: priceText
                                            text: modelData.priceUsd
                                            color: isSelected ? Colors.accent : Colors.textPrimary
                                            font.pixelSize: modelData.priceSize || 18
                                            font.weight: Font.Bold
                                            font.family: Theme.fontMono.family
                                            font.letterSpacing: -0.5
                                        }
                                    }

                                    Text {
                                        visible: root.savingsPercent(index) > 0
                                        // Electron: "Save N%" word order; with the default
                                        // pricing ladder the badge never shows (hidden).
                                        text: qsTr("SAVE %1%").arg(root.savingsPercent(index))
                                        color: Colors.accent80
                                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                                        font.family: Theme.fontMono.family
                                        Layout.alignment: Qt.AlignRight
                                    }
                                }
                            }

                            MouseArea {
                                id: pkgMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.selectedKey = modelData.key
                            }
                        }
                    }

                    // Crypto invoice tracker — Electron PaymentTracker:
                    // phase circle + 3-step progress + escalation boxes + actions
                    Rectangle {
                        id: cryptoInvoicePanel
                        objectName: "cryptoInvoicePanel"

                        visible: root.cryptoAddress.length > 0
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.padSection
                        Layout.rightMargin: Theme.padSection
                        Layout.bottomMargin: Theme.spacingSm
                        Layout.preferredHeight: visible ? Math.max(420, cryptoCol.implicitHeight + 28) : 0
                        radius: Theme.radiusMd
                        color: Colors.surfaceRaised
                        border.color: Colors.surfaceBorder
                        border.width: 1

                        readonly property bool stepSent: root.cryptoStatus === "confirming" || root.cryptoStatus === "confirmed"
                                                            || root.cryptoStatus === "sending" || root.cryptoStatus === "finished"
                                                            || root.cryptoStatus === "provisioned"
                        readonly property bool stepSeen: root.cryptoStatus === "confirmed" || root.cryptoStatus === "sending"
                                                            || root.cryptoStatus === "finished" || root.cryptoStatus === "provisioned"
                        readonly property bool stepLanded: root.cryptoStatus === "finished" || root.cryptoStatus === "provisioned"

                        ColumnLayout {
                            id: cryptoCol

                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: 14
                            spacing: Theme.gapCard

                            // Phase circle + headline + waiting pill
                            RowLayout {
                                spacing: Theme.spacingMd
                                Rectangle {
                                    width: 40; height: 40; radius: Theme.radiusFull
                                    color: cryptoInvoicePanel.stepLanded ? Colors.statusSuccess10 : Colors.accent10
                                    border.color: cryptoInvoicePanel.stepLanded ? Colors.statusSuccess30 : Colors.accent30
                                    border.width: 1
                                    Icon {
                                        anchors.centerIn: parent
                                        name: cryptoInvoicePanel.stepLanded ? "check" : "sparkles"
                                        size: 18
                                        color: cryptoInvoicePanel.stepLanded ? Colors.statusSuccess : Colors.accent
                                    }
                                }
                                ColumnLayout {
                                    spacing: 2
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    Text {
                                        text: cryptoInvoicePanel.stepLanded ? qsTr("PAYMENT CREDITED")
                                            : qsTr("CRYPTO PAYMENT IN PROGRESS")
                                        color: Colors.textPrimary
                                        font.pixelSize: Theme.fontUi.pixelSize
                                        font.weight: Font.Bold
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                    Text {
                                        // amount stays visible for the send step
                                        text: qsTr("SEND %1 %2").arg(root.cryptoAmount > 0 ? Number(root.cryptoAmount).toFixed(6) : "—").arg(root.cryptoCurrency || "USDT")
                                        color: Colors.textSecondary
                                        font.pixelSize: Theme.fontLabel.pixelSize
                                        font.family: Theme.fontMono.family
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                }
                                // Waiting pill (mono tabular m:ss) — explicit
                                // geometry so it never resizes the phase row.
                                Rectangle {
                                    visible: !cryptoInvoicePanel.stepLanded
                                    radius: Theme.radiusFull
                                    color: Colors.accent10
                                    border.color: Colors.accent30
                                    border.width: 1
                                    width: waitLbl.implicitWidth + 12
                                    height: 22
                                    Layout.alignment: Qt.AlignVCenter
                                    Text {
                                        id: waitLbl
                                        anchors.centerIn: parent
                                        text: qsTr("WAITING %1").arg(root.formatElapsed(Math.floor(root.elapsedSecs || 0)))
                                        color: Colors.accentHover
                                        font.family: Theme.fontMono.family
                                        font.pixelSize: Theme.fontMicro.pixelSize
                                        font.weight: Font.Bold
                                        font.letterSpacing: 1.0
                                    }
                                }
                            }

                            // PaymentTracker (Electron TSX: vertical list, 24px
                            // circles — pending shows the INDEX NUMBER, active step
                            // shows a 10px hint under its 12px title)
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.gapCard

                                Repeater {
                                    model: [
                                        { n: 1, title: qsTr("PAYMENT SENT FROM YOUR WALLET"),
                                          done: cryptoInvoicePanel.stepSent, active: !cryptoInvoicePanel.stepSent,
                                          hint: qsTr("SEND EXACTLY THE AMOUNT ABOVE IN ONE TRANSFER.") },
                                        { n: 2, title: qsTr("CONFIRMED ON BLOCKCHAIN"),
                                          done: cryptoInvoicePanel.stepSeen, active: cryptoInvoicePanel.stepSent && !cryptoInvoicePanel.stepSeen,
                                          hint: qsTr("WAITING FOR THE NETWORK TO CONFIRM YOUR TRANSACTION.") },
                                        { n: 3, title: qsTr("CREDITED TO YOUR ACCOUNT"),
                                          done: cryptoInvoicePanel.stepLanded, active: cryptoInvoicePanel.stepSeen && !cryptoInvoicePanel.stepLanded,
                                          hint: qsTr("CREDITS ARE ADDED THE MOMENT SETTLEMENT LANDS.") }
                                    ]
                                    delegate: RowLayout {
                                        id: stepRow
                                        required property var modelData
                                        required property int index
                                        Layout.fillWidth: true
                                        spacing: Theme.gapCard

                                        // Circle: done = check, pending = index number
                                        Rectangle {
                                            width: 24; height: 24; radius: Theme.radiusFull
                                            color: modelData.done ? Colors.statusSuccess15 // success/15
                                                 : modelData.active ? Colors.accent10
                                                 : Colors.surfaceOverlay
                                            border.width: 1
                                            border.color: modelData.done ? Colors.statusSuccess30
                                                        : modelData.active ? Colors.accent40
                                                        : Colors.surfaceBorder
                                            Icon {
                                                anchors.centerIn: parent
                                                visible: modelData.done
                                                name: "check"
                                                size: 12
                                                emphasis: true
                                                color: Colors.statusSuccess
                                            }
                                            Text {
                                                anchors.centerIn: parent
                                                visible: !modelData.done
                                                text: modelData.n
                                                color: modelData.active ? Colors.accent : Colors.textMuted
                                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                                font.weight: Font.Bold
                                                font.family: Theme.fontMono.family
                                            }
                                        }

                                        // Connector between steps
                                        Rectangle {
                                            visible: index < 2
                                            Layout.fillWidth: true
                                            Layout.alignment: Qt.AlignTop
                                            Layout.topMargin: Theme.spacingXl
                                            height: 2
                                            color: (index + 1 < 3 && [cryptoInvoicePanel.stepSent, cryptoInvoicePanel.stepSeen, cryptoInvoicePanel.stepLanded][index + 1])
                                                   ? Colors.accent40 : Colors.surfaceBorder
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            Layout.alignment: Qt.AlignVCenter
                                            spacing: 2
                                            Text {
                                                text: modelData.title
                                                color: modelData.done ? Colors.statusSuccess
                                                     : modelData.active ? Colors.textPrimary
                                                     : Colors.textMuted
                                                font.pixelSize: Theme.fontMono.pixelSize
                                                font.weight: modelData.active ? Font.Bold : Font.Normal
                                            }
                                            Text {
                                                visible: modelData.active
                                                text: modelData.hint
                                                color: Colors.textMuted
                                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                                wrapMode: Text.WordWrap
                                                Layout.fillWidth: true
                                            }
                                        }
                                    }
                                }
                            }

                            // Address (tap to copy)
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 40
                                radius: Theme.radiusSm
                                color: addrMa.containsMouse ? Colors.surfaceHover : Colors.surfaceBase
                                border.color: addrMa.containsMouse ? Colors.surfaceBorderStrong : Colors.surfaceBorderSubtle
                                border.width: 1
                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Theme.gapCard
                                    anchors.rightMargin: Theme.gapCard
                                    spacing: Theme.spacingSm
                                    Icon {
                                        name: "copy"
                                        size: 13
                                        color: addrMa.containsMouse ? Colors.textSecondary : Colors.textMuted
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: root.cryptoAddress
                                        color: Colors.textSecondary
                                        font.pixelSize: Theme.fontLabel.pixelSize
                                        font.family: Theme.fontMono.family
                                        elide: Text.ElideMiddle
                                    }
                                }
                                MouseArea {
                                    id: addrMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        Backend.copyToClipboard(root.cryptoAddress);
                                        App.notify(qsTr("ADDRESS COPIED"), "success");
                                    }
                                }
                            }

                            // Escalation boxes (10 min / 30 min)
                            Rectangle {
                                visible: root.elapsedSecs > 600
                                Layout.fillWidth: true
                                Layout.preferredHeight: esc10.implicitHeight + 16
                                radius: Theme.radiusSm
                                color: Colors.surfaceBase
                                border.color: Colors.surfaceBorderSubtle
                                border.width: 1
                                Text {
                                    id: esc10
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: Theme.spacingSm
                                    wrapMode: Text.WordWrap
                                    text: qsTr("CRYPTO SETTLEMENT TYPICALLY COMPLETES WITHIN 15 MINUTES. YOU CAN CLOSE THIS PANEL. CREDITS LAND IN YOUR ACCOUNT AUTOMATICALLY WHEN THE NETWORK FINISHES.")
                                    color: Colors.textMuted
                                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                                }
                            }
                            Rectangle {
                                visible: root.elapsedSecs > 1800
                                Layout.fillWidth: true
                                Layout.preferredHeight: esc30.implicitHeight + 16
                                radius: Theme.radiusSm
                                color: Colors.statusWarning10
                                border.color: Colors.statusWarning30
                                border.width: 1
                                Text {
                                    id: esc30
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: Theme.spacingSm
                                    wrapMode: Text.WordWrap
                                    text: qsTr("STILL NO SETTLEMENT AFTER 30 MINUTES. THE NETWORK CAN BE BUSY, BUT CREDITS TYPICALLY STILL ARRIVE WITHIN AN HOUR. IF YOUR PAYMENT IS MISSING AFTER AN HOUR, CONTACT SUPPORT WITH YOUR TRANSACTION HASH AND WE WILL RESOLVE IT MANUALLY.")
                                    color: Colors.statusWarning
                                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                                }
                            }

                            Flow {
                                Layout.fillWidth: true
                                spacing: Theme.spacingSm

                                SecondaryButton {
                                    // Electron: recheck appears only after 5 minutes
                                    visible: root.elapsedSecs >= 300
                                    text: recheckBusy.running ? qsTr("RE-CHECKING…") : qsTr("RE-CHECK PAYMENT STATUS")
                                    onClicked: {
                                        recheckBusy.restart()
                                        Backend.fetchOrderStatus(root.pendingOrderId)
                                    }
                                    Timer {
                                        id: recheckBusy
                                        interval: 4000
                                        onTriggered: root.linkCopiedFlash = qsTr("STILL PROCESSING — WE'LL KEEP WATCHING.")
                                    }
                                }

                                SecondaryButton {
                                    text: qsTr("REOPEN CHECKOUT")
                                    visible: root.pendingOrderId.length > 0
                                    onClicked: {
                                        const ref = Backend.providerRefForOrder(root.pendingOrderId)
                                        const iid = ref.length > 0 ? ref : root.pendingOrderId
                                        Backend.openExternal(Constants.urlNowPayments + "?iid=" + encodeURIComponent(iid))
                                    }
                                }

                                SecondaryButton {
                                    text: root.linkCopiedFlash === qsTr("LINK COPIED") ? qsTr("LINK COPIED") : qsTr("COPY LINK")
                                    onClicked: {
                                        const ref = Backend.providerRefForOrder(root.pendingOrderId)
                                        const iid = ref.length > 0 ? ref : root.pendingOrderId
                                        Backend.copyToClipboard(Constants.urlNowPayments + "?iid=" + encodeURIComponent(iid));
                                        root.linkCopiedFlash = qsTr("LINK COPIED");
                                        linkSwap.start()
                                    }
                                    Timer { id: linkSwap; interval: 1800; onTriggered: root.linkCopiedFlash = "" }
                                }

                                SecondaryButton {
                                    text: qsTr("CANCEL THIS PAYMENT")
                                    destructive: true
                                    visible: root.pendingOrderId.length > 0
                                    onClicked: {
                                        // Wait for the server response before clearing/toasting —
                                        // onPaymentOrderCancelled does the real cleanup (a 409
                                        // "already settled" must surface as an error, not "cancelled").
                                        if (root.cancelling) return
                                        root.cancelling = true
                                        root.inlineError = ""
                                        Backend.cancelPaymentOrder(root.pendingOrderId)
                                    }
                                }

                                Text {
                                    visible: root.linkCopiedFlash.length > 0 && root.elapsedSecs >= 300
                                        && root.linkCopiedFlash !== qsTr("LINK COPIED")
                                    text: root.linkCopiedFlash
                                    color: Colors.textMuted
                                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                                    width: parent.width
                                    wrapMode: Text.WordWrap
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                visible: root.pendingOrderId.length > 0
                                text: qsTr("YOUR WALLET WON'T BE CHARGED. IF YOU'VE ALREADY SENT CRYPTO, THOSE CREDITS WILL STILL ARRIVE WHEN THE NETWORK CONFIRMS.")
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                wrapMode: Text.WordWrap
                            }
                    }

                    }

                }

            }

            // PAYMENT METHOD — hidden while the tracker is active (Electron)
            SectionHeader {
                visible: root.cryptoAddress.length === 0 && !root.paymentSuccess
                Layout.fillWidth: true
                Layout.leftMargin: Theme.padSection
                Layout.rightMargin: Theme.padSection
                Layout.topMargin: Theme.spacingLg
                text: qsTr("PAYMENT METHOD")
            }
            Text {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.padSection
                Layout.rightMargin: Theme.padSection
                Layout.topMargin: Theme.spacingXs
                Layout.bottomMargin: Theme.spacingSm
                visible: root.methodModel.length > 0
                text: qsTr("OUTSIDE NIGERIA? PICK CRYPTO.")
                color: Colors.textMuted
                font.pixelSize: Theme.fontLabel.pixelSize
            }
            // Provider availability empty state — when the backend advertises
            // no usable provider, say so instead of showing a dead CTA.
            Text {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.padSection
                Layout.rightMargin: Theme.padSection
                Layout.topMargin: Theme.spacingXs
                Layout.bottomMargin: Theme.spacingSm
                visible: root.methodModel.length === 0
                text: qsTr("NO PAYMENT METHODS ARE AVAILABLE RIGHT NOW — PLEASE TRY AGAIN LATER.")
                color: Colors.statusWarning
                font.pixelSize: Theme.fontLabel.pixelSize
                wrapMode: Text.WordWrap
            }

            // Payment method cards (hidden while tracker active)
            ColumnLayout {
                visible: root.cryptoAddress.length === 0 && !root.paymentSuccess
                Layout.fillWidth: true
                Layout.leftMargin: Theme.padSection
                Layout.rightMargin: Theme.padSection
                Layout.topMargin: Theme.spacingLg
                spacing: Theme.spacingSm

                Repeater {
                    model: root.methodModel

                    Rectangle {
                        readonly property bool isSelected: root.payMethod === modelData.id
                        activeFocusOnTab: true
                        Accessible.role: Accessible.Button
                        Accessible.name: modelData.label
                        Accessible.focusable: true
                        Keys.onReturnPressed: root.payMethod = modelData.id
                        Keys.onSpacePressed: root.payMethod = modelData.id

                        Layout.fillWidth: true
                        // Same card metrics as the package cards above:
                        // 1px border, 2px accent when selected, height grows
                        // with the wrapped subtitle instead of a fixed 60.
                        Layout.preferredHeight: Math.max(60, methodCol.implicitHeight + 24)
                        radius: Theme.radiusMd
                        // Electron: selected method = bg-accent/[0.12] + border-accent 2px;
                        // unselected hover adds border-accent/40
                        color: isSelected ? Colors.accent12 : Colors.surfaceBase
                        border.color: isSelected ? Colors.accent
                                     : (methodMa.containsMouse ? Colors.accent40 : Colors.surfaceBorder)
                        border.width: isSelected ? 2 : 1

                        FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusMd }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spacingMd
                            anchors.rightMargin: Theme.spacingMd
                            spacing: Theme.spacingMd

                            Rectangle {
                                width: 40
                                height: 40
                                radius: Theme.radiusSm
                                color: modelData.id === "usdt" ? Colors.accent10 : Colors.surfaceOverlay
                                border.color: modelData.id === "usdt" ? Colors.accent30 : Colors.surfaceBorderSubtle
                                border.width: 1

                                Icon {
                                    anchors.centerIn: parent
                                    name: modelData.id === "usdt" ? "coins" : "credit-card"
                                    size: 20
                                    color: modelData.id === "usdt" ? Colors.accentHover : Colors.textSecondary
                                }
                            }

                            ColumnLayout {
                                id: methodCol
                                spacing: 2
                                Layout.fillWidth: true

                                Text {
                                    text: modelData.label
                                    color: Colors.textPrimary
                                    font.pixelSize: Theme.fontUi.pixelSize
                                    font.weight: Font.Normal
                                }

                                Text {
                                    text: modelData.subtitle || ""
                                    color: Colors.textMuted
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                }
                            }

                            // Coin stack (Electron crypto row: 20px coins,
                            // -space-x-1.5 overlap, ring-2 ring-surface-base).
                            // Monochrome glyphs: no brand colors — every coin is
                            // the same surface fill with a muted symbol.
                            Row {
                                visible: modelData.id === "usdt"
                                spacing: -6
                                Layout.alignment: Qt.AlignVCenter
                                Repeater {
                                    model: ["usdc", "sol", "trx", "ton"].map(function (k) {
                                        return { t: root.coinLogos[k].symbol }
                                    })
                                    Rectangle {
                                        required property var modelData
                                        width: 20; height: 20; radius: Theme.radiusFull
                                        color: Colors.surfaceOverlay
                                        border.width: 2
                                        border.color: Colors.surfaceBase
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.t
                                            color: Colors.textSecondary
                                            font.pixelSize: Theme.fontMicro.pixelSize
                                            font.weight: Font.Bold
                                        }
                                    }
                                }
                            }
                        }

                        MouseArea {
                            id: methodMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.payMethod = modelData.id
                        }
                    }
                }
            }

            // Flutterwave v4 card collection — v4 has no hosted checkout, so
            // the card is typed here and the plaintext fields are posted over
            // TLS when the order is created; the backend encrypts them
            // AES-256-GCM server-side. Shown only while the card rail is
            // selected.
            FlutterwaveCardForm {
                id: flutterwaveCardForm
                visible: root.payMethod === "flutterwave" && root.cryptoAddress.length === 0 && !root.paymentSuccess
                Layout.fillWidth: true
                Layout.leftMargin: Theme.padSection
                Layout.rightMargin: Theme.padSection
                Layout.topMargin: Theme.spacingMd
            }

            // Footer with CTA
            Rectangle {
                Layout.fillWidth: true
                height: footCol.implicitHeight + 32
                color: Colors.surfaceRaised

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: 1
                    color: Colors.surfaceBorder
                }

                ColumnLayout {
                    id: footCol
                    anchors.fill: parent
                    anchors.leftMargin: Theme.padSection
                    anchors.rightMargin: Theme.padSection
                    anchors.topMargin: Theme.spacingLg
                    anchors.bottomMargin: Theme.spacingLg
                    spacing: Theme.gapCard

                    // Electron: fast-settling cryptos only (crypto selected)
                    Text {
                        visible: root.payMethod === "usdt"
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                        text: qsTr("WE ACCEPT FAST-SETTLING CRYPTOS ONLY. BTC AND ETHEREUM TAKE 30+ MINUTES TO CONFIRM — USE USDT, USDC, SOL, TRX OR TON FOR FAST SETTLEMENT.")
                        color: Colors.textMuted
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                    }

                    // Inline error box
                    Rectangle {
                        visible: root.inlineError.length > 0
                        Layout.fillWidth: true
                        height: inlineErrLbl.implicitHeight + 16
                        radius: Theme.radiusMd
                        color: Colors.statusError10
                        border.color: Colors.statusError30
                        border.width: 1
                        RowLayout {
                            anchors.fill: parent
                            anchors.margins: Theme.spacingSm
                            spacing: Theme.spacingSm
                            Icon {
                                name: "alert-circle"
                                size: 14
                                color: Colors.statusError
                                Layout.alignment: Qt.AlignTop
                            }
                            Text {
                                id: inlineErrLbl
                                Layout.fillWidth: true
                                text: root.inlineError
                                color: Colors.statusError
                                font.pixelSize: Theme.fontLabel.pixelSize
                                wrapMode: Text.WordWrap
                            }
                        }
                    }

                    // Inline warning box
                    Rectangle {
                        visible: root.inlineWarning.length > 0
                        Layout.fillWidth: true
                        height: inlineWarnLbl.implicitHeight + 16
                        radius: Theme.radiusMd
                        color: Colors.statusWarning10
                        border.color: Colors.statusWarning30
                        border.width: 1
                        RowLayout {
                            anchors.fill: parent
                            anchors.margins: Theme.spacingSm
                            spacing: Theme.spacingSm
                            Icon {
                                name: "alert-circle"
                                size: 14
                                color: Colors.statusWarning
                                Layout.alignment: Qt.AlignTop
                            }
                            Text {
                                id: inlineWarnLbl
                                Layout.fillWidth: true
                                text: root.inlineWarning
                                color: Colors.statusWarning
                                font.pixelSize: Theme.fontLabel.pixelSize
                                wrapMode: Text.WordWrap
                            }
                        }
                    }

                    // CTA (hidden while the crypto tracker is active) — the
                    // shared PrimaryButton, so it is a real keyboard/AT target
                    // with the standard focus ring and corner-tick chrome.
                    PrimaryButton {
                        visible: root.cryptoAddress.length === 0 && !root.paymentSuccess
                        Layout.fillWidth: true
                        heightOverride: 48
                        cta: true
                        iconName: "arrow-right"
                        busy: root.creatingOrder
                        enabled: root.payMethod.length > 0 && root.selectedKey.length > 0 && !root.creatingOrder && root.pendingOrderId.length === 0
                        text: {
                            if (root.paymentFailed) return qsTr("TRY AGAIN")
                            if (root.creatingOrder) return qsTr("CREATING ORDER…")
                            if (!root.payMethod) return qsTr("PICK A PAYMENT METHOD ABOVE")
                            var pkg = null;
                            for (var i = 0; i < root.packageList.length; i++) {
                                if (root.packageList[i].key === root.selectedKey) { pkg = root.packageList[i]; break; }
                            }
                            if (!pkg) return qsTr("CONTINUE");
                            return qsTr("CONTINUE WITH %1 · %2").arg(pkg.name, pkg.priceUsd);
                        }
                        onClicked: {
                            if (root.creatingOrder)
                                return
                            if (!Backend.reachable) {
                                App.notify(qsTr("BACKEND OFFLINE - CANNOT CREATE ORDER"), "error", "payment");
                                return;
                            }
                            if (!Auth.isAuthenticated) {
                                App.notify(qsTr("SIGN IN REQUIRED"), "warning");
                                App.navigateTo("auth");
                                return;
                            }
                            var pkg = null;
                            for (var i = 0; i < root.packageList.length; i++) {
                                if (root.packageList[i].key === root.selectedKey) { pkg = root.packageList[i]; break; }
                            }
                            if (pkg) {
                                var prov = root.payMethod === "usdt" ? "nowpayments" : root.payMethod;
                                var cardPayload = {};
                                if (prov === "flutterwave") {
                                    // v4: validate the card client-side FIRST.
                                    // A validation failure leaves the form's
                                    // inline error visible and creates NO order
                                    // (nothing is charged). The backend encrypts
                                    // the plaintext fields server-side.
                                    cardPayload = flutterwaveCardForm.tryCard();
                                    if (Object.keys(cardPayload).length === 0)
                                        return;
                                }
                                root.creatingOrder = true
                                App.notify(qsTr("CREATING ORDER FOR %1\u2026").arg(pkg.name), "info", "payment");
                                Backend.createPaymentOrder(pkg.key, prov, cardPayload);
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingSm

                        Text {
                            text: root.payMethod === "usdt"
                                  ? qsTr("PAY ANY SUPPORTED CRYPTO AT THE USD EQUIVALENT. WORKS FROM ANY COUNTRY.")
                                  : root.payMethod === "paystack"
                                    ? qsTr("CHARGED IN NGN AT TODAY'S RATE. FOREIGN CARDS WILL BE DECLINED.")
                                    : root.payMethod === "flutterwave"
                                      ? qsTr("YOUR CARD DETAILS ARE SENT OVER AN ENCRYPTED CONNECTION TO OUR PAYMENT SERVER. SOME BANKS MAY ASK FOR 3-D SECURE IN YOUR BROWSER.")
                                      : qsTr("CHOOSE A PAYMENT METHOD ABOVE TO CONTINUE")
                            color: Colors.textMuted
                            font.pixelSize: Theme.fontLabel.pixelSize
                            Layout.fillWidth: true
                            wrapMode: Text.WordWrap
                        }

                        GhostButton {
                            text: root.showRedemption ? qsTr("HIDE KEY") : qsTr("USE KEY")
                            onClicked: root.showRedemption = !root.showRedemption
                        }

                        SecondaryButton {
                            text: qsTr("RECHECK")
                            enabled: root.pendingOrderId.length > 0
                            onClicked: {
                                App.notify(qsTr("RECHECKING PAYMENT STATUS\u2026"), "info", "payment");
                                if (root.cryptoAddress.length > 0)
                                    Backend.fetchOrderStatus(root.pendingOrderId);
                                else
                                    Backend.verifyPaymentOrder(root.pendingOrderId, root.pendingProviderRef);
                            }
                        }
                    }
                }
            }

            // Credit key redemption
            Rectangle {
                visible: root.showRedemption
                Layout.fillWidth: true
                Layout.leftMargin: Theme.padSection
                Layout.rightMargin: Theme.padSection
                Layout.bottomMargin: Theme.spacingSm
                height: creditKeyCol.implicitHeight + 24
                radius: Theme.radiusMd
                color: Colors.surfaceRaised
                border.color: Colors.surfaceBorder
                border.width: 1

                ColumnLayout {
                    id: creditKeyCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Theme.spacingMd
                    spacing: Theme.spacingSm

                    RowLayout {
                        spacing: Theme.spacingSm
                        Rectangle {
                            width: 26; height: 26
                            radius: Theme.radiusSm
                            color: Colors.overlay40
                            border.color: Colors.surfaceBorderSubtle
                            border.width: 1
                            Icon {
                                anchors.centerIn: parent
                                name: "key"
                                size: 13
                                color: Colors.textMuted
                            }
                        }
                        Text {
                            text: qsTr("HAVE A MANUAL CREDIT KEY?")
                            color: Colors.textSecondary
                            font.pixelSize: Theme.fontMono.pixelSize
                            font.weight: Font.Bold
                            Layout.fillWidth: true
                        }
                    }

                    RowLayout {
                        spacing: Theme.spacingSm

                        TextField {
                            id: creditKeyInput
                            Accessible.name: qsTr("CREDIT KEY")
                            Layout.fillWidth: true
                            placeholderText: qsTr("CK-XXXX-XXXX")
                            color: Colors.textPrimary
                            font.pixelSize: Theme.fontSmall.pixelSize
                            font.family: Theme.fontMono.family
                            inputMethodHints: Qt.ImhUppercaseOnly | Qt.ImhNoPredictiveText
                            background: Rectangle {
                                radius: Theme.radiusSm
                                color: Colors.surfaceOverlay
                                border.color: creditKeyInput.activeFocus ? Colors.accent : Colors.surfaceBorder
                                border.width: 1
                            }
                            onAccepted: redeemKey()
                        }

                        GhostButton {
                            text: qsTr("ACTIVATE")
                            enabled: creditKeyInput.text.length > 0 && !root.redeeming
                            onClicked: redeemKey()
                        }
                    }
                }
            }

        }

        // Success (Electron inline section: circle + title + mono credits)
        Rectangle {
            id: successPanel

            visible: root.paymentSuccess
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.topMargin: 96 // below header (56) + balance bar (40)
            color: Colors.surfaceOverlay // covers body, header stays visible
            z: Theme.zDialog

            Column {
            anchors.centerIn: parent
            spacing: Theme.gapCard

            HexBadge {
            size: 56
            iconName: "check"
            iconSize: 26
            lineWidth: 1
            lineColor: Colors.statusSuccess30
            fillColor: Colors.statusSuccess10
            iconColor: Colors.statusSuccess
            emphasis: true
            anchors.horizontalCenter: parent.horizontalCenter
            }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: qsTr("PAYMENT CONFIRMED")
                    color: Colors.textPrimary
                    font.pixelSize: Theme.fontLg.pixelSize
                    font.weight: Font.Bold
                }

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    radius: Theme.radiusFull
                    color: Colors.statusSuccess10
                    border.color: Colors.statusSuccess30
                    border.width: 1
                    // Explicit pill geometry (never implicit-only).
                    width: succLbl.implicitWidth + 16
                    height: 26
                    Text {
                        id: succLbl
                        anchors.centerIn: parent
                        text: qsTr("+%1 CREDITS ADDED").arg(Number(root.lastPurchasedCredits).toFixed(0))
                        color: Colors.statusSuccess
                        font.pixelSize: Theme.fontMono.pixelSize
                        font.family: Theme.fontMono.family
                        font.weight: Font.Bold
                    }
                }

                SecondaryButton {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: qsTr("DONE")
                    onClicked: {
                        root.paymentSuccess = false
                        root.pendingOrderId = ""
                        Auth.refreshProfile()
                    }
                }

                Timer {
                    running: root.paymentSuccess
                    repeat: false
                    onTriggered: { root.paymentSuccess = false; root.pendingOrderId = ""; Auth.refreshProfile(); }
                    interval: 4000
                }
            }
        }


    }

    Connections {
        function onPaymentOrderCreated(order) {
            if (root.pendingOrderId && resultOrderId(order) !== root.pendingOrderId)
                return
            root.creatingOrder = false
            root.paymentFailed = false
            root.inlineError = ""
            root.inlineWarning = ""
            root.pollCount = 0
            for (var i = 0; i < root.packageList.length; i++) {
                if (root.packageList[i].key === root.selectedKey) {
                    root.lastPurchasedCredits = root.packageList[i].credits || 0
                    break
                }
            }
            root.pendingOrderId = order.order_id || order.id || "";
            root.cryptoAddress = order.pay_address || "";
            root.cryptoAmount = order.pay_amount || 0;
            root.cryptoCurrency = order.pay_currency || "";
            root.cryptoStatus = order.crypto_status || order.status || "";
            root.paymentStartedAt = Date.now()
            var url = order.authorization_url || order.authorizationUrl || "";
            var provider = (order.provider || "").toLowerCase();
            if (url.length) {
                var win = Window.window;
                if (win && win.startPaymentFlight)
                    win.startPaymentFlight(root.pendingOrderId, "card");

                if (win && win.openCheckout)
                    win.openCheckout(url, root.pendingOrderId);
                else if (url.startsWith("https://"))
                    Backend.openExternal(url); // checkout fallback must be TLS
                App.notify(qsTr("COMPLETE PAYMENT IN YOUR BROWSER, THEN RECHECK"), "info", "payment");
            } else if (provider === "nowpayments" || provider === "crypto") {
                var w2 = Window.window;
                if (w2 && w2.startPaymentFlight)
                    w2.startPaymentFlight(root.pendingOrderId, "crypto");

                App.notify(qsTr("SEND EXACTLY THE AMOUNT SHOWN TO THE USDT ADDRESS"), "info", "payment");
                cryptoPoll.restart();
            } else if (provider === "manual") {
                Backend.verifyPaymentOrder(root.pendingOrderId);
            } else if (provider === "flutterwave") {
                // No redirect URL: the charge was created against the
                // tokenized card and settles upstream (bank/3DS-free flow).
                // Recheck verifies it through the order's own charge id.
                App.notify(qsTr("CARD PAYMENT SUBMITTED — CONFIRMING WITH YOUR BANK. USE RECHECK IF CREDITS DO NOT ARRIVE SHORTLY."), "info", "payment");
            } else {
                App.notify(qsTr("ORDER CREATED — USE RECHECK AFTER PAYING"), "info", "payment");
            }
        }

        function onPaymentOrderVerified(result) {
            if (!root.isCurrentOrder(result))
                return
            if (result.in_flight) {
                root.cryptoStatus = result.crypto_status || root.cryptoStatus;
                return ;
            }
            cryptoPoll.stop();
            root.cryptoAddress = "";
            root.pendingOrderId = ""; // order settled — stop the poller tracking it
            root.applyPaymentResult(result);
        }

        function onPaymentOrderStatusReceived(status) {
            if (!root.isCurrentOrder(status))
                return
            root.cryptoStatus = status.crypto_status || status.status || root.cryptoStatus;
            if (status.pay_address)
                root.cryptoAddress = status.pay_address;

            // Terminal failure states — stop the poller, surface the error, release the tracker.
            const st = (status.status || status.crypto_status || "").toLowerCase()
            if (st === "failed" || st === "expired" || st === "refunded" || st === "cancelled") {
                cryptoPoll.stop();
                root.cryptoAddress = "";
                root.pendingOrderId = "";
                root.paymentFailed = true;
                root.inlineError = qsTr("PAYMENT %1 — NO CREDITS WERE ADDED. START A NEW ORDER.").arg(st);
                Notifier.push(qsTr("PAYMENT %1").arg(st), qsTr("NO CREDITS WERE ADDED."), "error", "payment");
                return;
            }

            if (status.provisioned || status.status === "provisioned") {
                cryptoPoll.stop();
                root.cryptoAddress = "";
                root.pendingOrderId = ""; // settled — release the tracker
                root.paymentFailed = false;
                root.pollCount = 0;
                root.applyPaymentResult(status);
            }
        }

        function onPaymentOrderCancelled(result) {
            if (!root.isCurrentOrder(result))
                return
            root.cancelling = false;
            const errStr = (result.error !== undefined) ? String(result.error) : ""
            const ok = (result.ok === true) || (result.cancelled === true)
                       || String(result.status || "").toLowerCase() === "cancelled"
            if (ok) {
                root.pendingOrderId = "";
                root.cryptoAddress = "";
                root.cryptoStatus = "";
                root.elapsedSecs = 0;
                root.paymentStartedAt = 0;
                cryptoPoll.stop();
                escalationTimer.stop();
                var win = Window.window
                if (win && win.stopPaymentFlight)
                    win.stopPaymentFlight()
                Notifier.push(qsTr("ORDER CANCELLED"), "", "info", "payment");
            } else {
                root.inlineError = errStr.length > 0
                    ? errStr
                    : qsTr("COULD NOT CANCEL THE ORDER (IT MAY ALREADY BE SETTLED).")
                Notifier.push(qsTr("CANCEL FAILED"), root.inlineError, "error", "payment");
            }
        }

        function onRequestFailed(ep, err) {
            if (ep.indexOf("payment") >= 0) {
                // Only payment CREATE failures enter Try-again — status polls
                // fail spuriously on flaky links and must not wedge the CTA
                // or kill the invoice poller.
                if (ep.endsWith("/orders") && !ep.endsWith("/verify")) {
                    root.paymentFailed = true
                    root.creatingOrder = false
                    root.inlineError = qsTr("PAYMENT FAILED. NO FUNDS WERE CHARGED.");
                    cryptoPoll.stop();
                }
                if (ep.endsWith("/cancel")) {
                    root.cancelling = false
                    root.inlineError = err
                    Notifier.push(qsTr("CANCEL FAILED"), err, "error", "payment")
                }
            }
            if (ep.indexOf("credits/add") >= 0) {
                root.redeeming = false
                Notifier.push(qsTr("CREDIT KEY REJECTED"), err, "error", "payment")
            }
        }

        // Electron phase messages (driven by the poller/timeouts)
        function onCreditKeyRedeemed(result) {
            root.redeeming = false
            if (result.error) {
                Notifier.push(String(result.error), "", "error", "payment")
                return
            }
            creditKeyInput.text = ""
            var added = result.credits_added || result.creditsAdded || 0
            Notifier.push(qsTr("CREDIT KEY ACTIVATED - %1 CREDITS ADDED").arg(added), "", "success", "payment")
            Auth.refreshProfile()
        }

        target: Backend
    }

}
