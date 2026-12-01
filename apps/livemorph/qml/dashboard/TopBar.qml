import LiveMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

/**
 * TopBar (Electron ground truth):
 *   h-11 px-4 gap-2 · tier badge exact hex · Swap-Active accent10/20 pill
 *   REC pill bg-black/70 border-error/40 backdrop-blur, text-white/95
 *   credits badge bg-surface-base/70 translucent, error≤0 / warning<600
 *   bell 28×28 rounded-md bordered translucent, hover accent/4
 *   unread badge bg-accent "9+" ring-2 ring-surface-base
 *   avatar: 28px rounded-md pill w/ 22px avatar + chevron, amber when broke
 *   account menu: w-64 (320px) panel-popover w/ balance block
 */
Rectangle {
    id: root
    objectName: "topBar"

    property int notifUnread: Notifier.unseenCount
    property bool notifOpen: false
    property bool narrow: false

    // Tour anchor export + open hook (Electron topup step opens the menu)
    property var tourAccount: accountBtn
    function openAccountMenuForTour() {
        if (!accountMenu.visible)
            accountMenu.open()
    }
    function closeAccountMenu() {
        if (accountMenu.visible)
            accountMenu.close()
    }
    property alias accountMenuOpen: accountMenu.visible
    // True while the menu was driven from the keyboard — on close, focus
    // returns to the trigger (standard menu behavior); mouse outside-click
    // leaves focus wherever the user put it.
    property bool _menuKeysUsed: false

    function toggleAccountMenu() {
        if (accountMenu.visible)
            accountMenu.close()
        else
            accountMenu.open()
    }

    // Single top-up path reused by the top-bar button, the account menu's
    // balance card and its "Top up credits" row.
    function requestTopUp() {
        if (accountMenu.visible)
            accountMenu.close()
        root.openBuyCredits()
    }

    signal openBuyCredits()
    signal openSettings()
    signal openHelp()
    signal openNotifications()
    signal openWhatsNew()

    color: Colors.surfaceRaised
    implicitHeight: Theme.topBarHeight

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Colors.surfaceBorder
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.spacingLg
        anchors.rightMargin: Theme.spacingLg
        spacing: Theme.spacingMd

        HexBadge {
            size: 34
            iconName: "wand-sparkles"
            iconSize: 16
            lineColor: Colors.accent30
            fillColor: Colors.accent10
            iconColor: Colors.accent
            Layout.alignment: Qt.AlignVCenter
        }

        Column {
            Layout.preferredWidth: root.narrow ? 176 : 210
            Layout.maximumWidth: 210
            Layout.alignment: Qt.AlignVCenter
            spacing: 2
            Row {
                spacing: 6
                Hexagon {
                    size: 7
                    lineWidth: 0
                    fillColor: Session.isActive ? Colors.statusSuccess : Colors.textMuted
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: qsTr("CREATIVE WORKSPACE")
                    color: Colors.textMuted
                    font.family: Theme.fontMicro.family; font.pixelSize: Theme.fontMicro.pixelSize
                    font.letterSpacing: 1
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
            Text {
                width: parent.width
                text: Session.activeCharacterName.length ? Session.activeCharacterName : qsTr("Choose your next reality")
                color: Colors.textPrimary
                font.family: Theme.fontSmall.family; font.pixelSize: Theme.fontSmall.pixelSize
                font.weight: Font.Bold
                elide: Text.ElideRight
            }
        }

        StatusPill {
            visible: !root.narrow
            // Clamp so a long translated statusText cannot squeeze the bell +
            // account cluster at mid widths.
            Layout.maximumWidth: 260
            text: Session.statusText
            status: Session.connectionStatus
        }

        // (Electron shows the tier badge only in the account menu — removed here)

        // Swap-Active / REC / credits pills moved INTO the stage HUD (StageFrame)

        Item {
            Layout.fillWidth: true
        }

        Button {
            id: creditsButton
            text: qsTr("Top up credits")
            Accessible.name: text
            Layout.preferredWidth: root.narrow ? 112 : 148
            Layout.preferredHeight: 40
            Layout.alignment: Qt.AlignVCenter
            padding: 0
            hoverEnabled: true
            onClicked: root.openBuyCredits()
            background: Rectangle {
                color: creditsButton.hovered ? Colors.surfaceElevated : Colors.surfaceBase
                border.color: creditsButton.activeFocus ? Colors.accent : Colors.surfaceBorder
                border.width: 1
                radius: Theme.radiusMd
                FocusRing { shown: creditsButton.activeFocus; ringRadius: Theme.radiusMd }
            }
            contentItem: RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                spacing: Theme.spacingSm
                Icon {
                    name: "coins"
                    size: Theme.iconSm
                    color: Colors.textSecondary
                    Layout.alignment: Qt.AlignVCenter
                }
                Column {
                    Layout.fillWidth: true
                    spacing: 0
                    Text {
                        text: (Auth.creditBalance + Auth.bonusBalance).toLocaleString(Qt.locale(I18n.uiLocaleName()), 'f', 0) + " CR"
                        color: Auth.creditBalance + Auth.bonusBalance <= 0 ? Colors.statusError : Colors.textPrimary
                        font.family: Theme.fontSmall.family; font.pixelSize: Theme.fontSmall.pixelSize
                        font.weight: Font.Bold
                        width: parent.width
                        elide: Text.ElideRight
                    }
                    Text {
                        visible: !root.narrow
                        text: qsTr("TOP UP")
                        color: Colors.textMuted
                        font.family: Theme.fontMicro.family; font.pixelSize: Theme.fontMicro.pixelSize
                        font.letterSpacing: 1
                    }
                }
                Icon {
                    name: "plus"
                    size: 12
                    color: Colors.textMuted
                    Layout.alignment: Qt.AlignVCenter
                }
            }
        }

        IconButton {
            name: "help-circle"
            accessibleName: qsTr("Help and keyboard shortcuts")
            width: 36
            height: 36
            Layout.alignment: Qt.AlignVCenter
            onClicked: root.openHelp()
        }

        // ── Notifications bell (28×28 bordered translucent rest-state) ──
        Rectangle {
            id: notifBell
            width: 36
            height: 36
            radius: Theme.radiusMd
            activeFocusOnTab: true
            Accessible.role: Accessible.Button
            Accessible.name: root.notifUnread > 0
                ? qsTr("Notifications, %1 unread").arg(root.notifUnread)
                : qsTr("Notifications")
            // openNotifications toggles the panel in Dashboard, so Return/Space
            // open AND close; Escape closes while open.
            Keys.onReturnPressed: root.openNotifications()
            Keys.onSpacePressed: root.openNotifications()
            Keys.onEscapePressed: { if (root.notifOpen) root.openNotifications() }
            color: root.notifOpen ? Colors.accent12
                 : (notifMa.containsMouse ? Colors.accent06 : Colors.overlay30)
            border.color: (root.notifOpen || notifMa.containsMouse || notifBell.activeFocus) ? Colors.accent30
                        : Colors.surfaceBorderSubtle
            border.width: 1
            FocusRing { shown: notifBell.activeFocus; ringRadius: Theme.radiusMd }

            Icon {
                anchors.centerIn: parent
                name: "bell"
                size: Theme.iconSm
                color: root.notifOpen ? Colors.accentHover
                     : (notifMa.containsMouse ? Colors.textSecondary : Colors.textMuted)
            }

            MouseArea {
                id: notifMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.openNotifications()
            }

            // Unread badge: bg-accent, "9+", ring-2 ring-surface-base
            Rectangle {
                visible: root.notifUnread > 0
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: -6
                anchors.rightMargin: -6
                // Width from the TEXT's implicitWidth — a plain wrapper
                // Rectangle never syncs explicit width into implicitWidth,
                // so the badge collapsed to an 8px sliver.
                width: notifCount.implicitWidth + 10
                height: 16
                radius: Theme.radiusFull
                color: Colors.accent
                border.color: Colors.surfaceBase
                border.width: 2
                Text {
                    id: notifCount
                    anchors.centerIn: parent
                    text: root.notifUnread > 9 ? "9+" : root.notifUnread
                    color: Colors.textOnAccent
                    font.pixelSize: Theme.fontMicro.pixelSize
                    font.weight: Font.Bold
                }
            }

            Tooltip {
                anchors.top: parent.bottom
                anchors.topMargin: 6
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("Notifications")
                shown: notifMa.containsMouse
            }
        }

        // ── Account trigger (28px pill: gradient avatar + chevron) ──
        Rectangle {
            id: accountBtn

            activeFocusOnTab: true
            Accessible.role: Accessible.Button
            Accessible.name: accountMenu.visible ? qsTr("Account, menu open") : qsTr("Account")
            // Keyboard: Return/Space TOGGLE the menu (not just open), Escape closes.
            Keys.onReturnPressed: root.toggleAccountMenu()
            Keys.onSpacePressed: root.toggleAccountMenu()
            Keys.onEscapePressed: { if (accountMenu.visible) accountMenu.close() }
            FocusRing { shown: accountBtn.activeFocus; ringRadius: Theme.radiusMd }

            Tooltip {
                anchors.top: parent.bottom
                anchors.topMargin: 6
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("Account")
                shown: accountMa.containsMouse && !accountMenu.visible
            }

            width: root.narrow ? 40 : 160
            height: 40
            radius: Theme.radiusMd
            // TOTAL balance (credit + bonus) — the same sum the start gate,
            // the credits button and the server's total_credits() use.
            readonly property bool lowCredits: Auth.isAuthenticated
                                               && (Auth.creditBalance + Auth.bonusBalance) <= 0
            color: accountMenu.visible ? Colors.accent12
                : accountMa.containsMouse ? (accountBtn.lowCredits ? Colors.statusWarning06 : Colors.accent06)
                : (accountBtn.lowCredits ? Colors.statusWarning06 : Colors.overlay30)
            border.color: accountMenu.visible || accountBtn.activeFocus ? Colors.accent30
                : accountBtn.lowCredits ? Colors.statusWarning30
                : accountMa.containsMouse ? Colors.accent30
                : Colors.surfaceBorderSubtle
            border.width: 1

            Row {
                anchors.centerIn: parent
                spacing: Theme.spacingXs // gap-1

                // Solid white hexagon avatar with black initials (hex sized to
                // the wrapper so it never overhangs the 22x22 box)
                Item {
                    width: 22
                    height: 22
                    anchors.verticalCenter: parent.verticalCenter
                    Hexagon {
                        anchors.centerIn: parent
                        size: 22
                        lineWidth: 1
                        lineColor: accountMenu.visible ? Colors.accent60 : Colors.accent30
                        fillColor: Colors.accent
                    }
                    Text {
                        anchors.centerIn: parent
                        // Code-point iteration: charAt(0) splits astral-plane
                        // emoji names into a lone surrogate (tofu glyph).
                        text: {
                            const parts = Auth.displayName.trim().split(/\s+/).filter(Boolean)
                            if (!parts.length) return "?"
                            const first = [...parts[0]][0]
                            if (parts.length === 1) return first.toUpperCase()
                            const last = [...parts[parts.length - 1]][0]
                            return (first + last).toUpperCase()
                        }
                        color: Colors.textOnAccent
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                        font.weight: Font.Bold
                    }
                }

                Text {
                    visible: !root.narrow
                    text: Auth.displayName || Auth.email || qsTr("Account")
                    color: Colors.textSecondary
                    font.family: Theme.fontSmall.family; font.pixelSize: Theme.fontSmall.pixelSize
                    // Fill whatever the pill has left after avatar + chevron so
                    // long names elide at the true edge instead of a fixed 82px.
                    width: Math.max(0, accountBtn.width - 22 - 12 - Theme.spacingXs * 2)
                    elide: Text.ElideRight
                    anchors.verticalCenter: parent.verticalCenter
                }

                Icon {
                    visible: !root.narrow
                    name: "chevron-down"
                    size: 12
                    color: accountMenu.visible ? Colors.accentHover
                         : (accountMa.containsMouse ? Colors.textSecondary
                            : Colors.textMuted40)
                    rotation: accountMenu.visible ? 180 : 0
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // Plain toggle — outside-press closing is handled race-free by the
            // Dashboard-level catcher (popups use CloseOnEscape only).
            MouseArea {
                id: accountMa
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                hoverEnabled: true
                onClicked: accountMenu.visible ? accountMenu.close() : accountMenu.open()
            }

        }
    }

    // ── Account menu popover (Obsidian Hex redesign: identity header + tier pill,
    //    clickable balance card, icon-disc action rows, sign out) ──
    Popup {
        id: accountMenu
        x: Math.max(16, root.width - width - 16) // flush with trigger right edge
        y: root.height + 8
        width: Math.min(280, root.width - 32) // never wider than the bar minus margins
        height: menuCol.implicitHeight
        padding: 0
        closePolicy: Popup.CloseOnEscape
        onOpened: {
            // Keyboard-opened menus move focus inside so rows are reachable by
            // Tab; mouse-opened menus leave focus on the trigger.
            root._menuKeysUsed = accountBtn.activeFocus
            if (accountBtn.activeFocus) {
                Qt.callLater(() => {
                    var target = balCard.visible ? balCard
                               : (actionsRep.count > 0 ? actionsRep.itemAt(0) : signoutRow)
                    if (target)
                        target.forceActiveFocus()
                })
            }
        }
        onClosed: {
            // Keyboard close (Escape / row keys) returns focus to the trigger.
            if (root._menuKeysUsed) {
                root._menuKeysUsed = false
                accountBtn.forceActiveFocus()
            }
        }
        background: Rectangle {
            color: Colors.surfaceOverlay
            border.color: Colors.surfaceBorder
            border.width: 1
            radius: Theme.radiusLg
            clip: true
            // Faint honeycomb wash on the popover (signature texture)
            Honeycomb {
                anchors.fill: parent
                cellSize: Theme.honeycombCell
                lineColor: Colors.honeycombLineFaint
                opacity: 0.45
            }
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 1
                color: Colors.insetHighlightSoft
            }
            CornerTicks {
                anchors.fill: parent
                inset: 5
                tickSize: 7
                thickness: 1
                color: Colors.accent30
            }
        }

        ColumnLayout {
            id: menuCol
            anchors.fill: parent
            spacing: 0
            Keys.onEscapePressed: {
                root._menuKeysUsed = true
                accountMenu.close()
            }

            // ── Identity header ──
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 14
                Layout.rightMargin: 14
                Layout.topMargin: 14
                Layout.bottomMargin: Theme.spacingMd
                spacing: Theme.gapCard

                Item {
                    width: 40
                    height: 40
                    Hexagon {
                        anchors.centerIn: parent
                        size: 40
                        lineWidth: 1.5
                        lineColor: Colors.accent40
                        fillColor: Colors.accent
                    }
                    Text {
                        anchors.centerIn: parent
                        text: {
                            const parts = Auth.displayName.trim().split(/\s+/).filter(Boolean)
                            if (!parts.length) return "?"
                            if (parts.length === 1) return [...parts[0]][0].toUpperCase()
                            return ([...parts[0]][0] + [...parts[parts.length - 1]][0]).toUpperCase()
                        }
                        color: Colors.textOnAccent
                        font.pixelSize: Theme.fontSmall.pixelSize
                        font.weight: Font.Bold
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1
                    Text {
                        text: Auth.displayName || Auth.email
                        color: Colors.textPrimary
                        font.pixelSize: Theme.fontSmall.pixelSize
                        font.weight: Font.Bold
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                    Text {
                        visible: (Auth.displayName || "").length > 0
                        text: Auth.email
                        color: Colors.textMuted
                        font.pixelSize: Theme.fontLabel.pixelSize
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                }

                // Tier pill
                Rectangle {
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: 2
                    implicitWidth: tierPillLbl.implicitWidth + 12
                    implicitHeight: 20
                    radius: Theme.radiusFull
                    // Electron te(): pro=amber / starter=emerald / mid=blue / basic=teal
                    color: Auth.tier === "pro" ? Colors.tierProBg
                         : Auth.tier === "starter" ? Colors.tierStarterBg
                         : Auth.tier === "mid" ? Colors.tierMidBg
                         : Auth.tier === "basic" ? Colors.tierBasicBg
                         : Colors.surfaceElevated
                    border.color: Auth.tier === "pro" ? Colors.tierProBorder
                                : Auth.tier === "starter" ? Colors.tierStarterBorder
                                : Auth.tier === "mid" ? Colors.tierMidBorder
                                : Auth.tier === "basic" ? Colors.tierBasicBorder
                                : Colors.surfaceBorder
                    border.width: 1
                    Text {
                        id: tierPillLbl
                        anchors.centerIn: parent
                        text: (Auth.tier || "free").toUpperCase()
                        color: Auth.tier === "pro" ? Colors.tierProText
                             : Auth.tier === "starter" ? Colors.tierStarterText
                             : Auth.tier === "mid" ? Colors.tierMidText
                             : Auth.tier === "basic" ? Colors.tierBasicText
                             : Colors.textMuted
                        font.family: Theme.fontMono.family
                        font.pixelSize: Theme.fontMicro.pixelSize
                        font.weight: Font.Bold
                        font.letterSpacing: 1.0
                    }
                }
            }

            // Skeleton while the profile loads (static — animations are banned)
            ColumnLayout {
                visible: Auth.isAuthenticated && Auth.isLoading
                Layout.leftMargin: 14
                Layout.rightMargin: 14
                Layout.bottomMargin: Theme.spacingSm
                spacing: 6
                Rectangle { Layout.preferredWidth: 48; Layout.preferredHeight: 14; radius: Theme.radiusXs; color: Colors.surfaceElevated }
                Rectangle { Layout.preferredWidth: 32; Layout.preferredHeight: 10; radius: Theme.radiusXs; color: Colors.surfaceElevated }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Colors.surfaceBorderSubtle }

            // ── Balance card (click → top up credits) ──
            Rectangle {
                id: balCard
                // Total balance drives the big number AND its thresholds —
                // credit-only made the card disagree with the top-up button
                // (which shows the total) whenever bonus credits were left.
                readonly property double totalCredits: Auth.creditBalance + Auth.bonusBalance
                visible: Auth.isAuthenticated
                activeFocusOnTab: visible
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Credits balance: %1. Activate to top up.")
                    .arg(balCard.totalCredits.toLocaleString(Qt.locale(I18n.uiLocaleName()), 'f', 0))
                Keys.onReturnPressed: balMa.clicked(null)
                Keys.onSpacePressed: balMa.clicked(null)
                Layout.fillWidth: true
                Layout.leftMargin: Theme.gapCard
                Layout.rightMargin: Theme.gapCard
                Layout.topMargin: Theme.gapCard
                Layout.bottomMargin: 6
                implicitHeight: balCol.implicitHeight + 20
                radius: Theme.radiusMd
                color: balMa.containsMouse ? Colors.surfaceHover : Colors.surfaceElevated
                border.width: 1
                border.color: balCard.activeFocus ? Colors.focusRing
                            : balMa.containsMouse ? Colors.surfaceBorder
                            : Colors.surfaceBorderSubtle
                FocusRing { shown: balCard.activeFocus; ringRadius: Theme.radiusMd }

                ColumnLayout {
                    id: balCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.leftMargin: Theme.spacingMd
                    anchors.rightMargin: Theme.spacingMd
                    anchors.topMargin: Theme.gapCard
                    spacing: 6

                    // Credits row: eyebrow label left, big mono value right
                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: qsTr("CREDITS")
                            color: Colors.textMuted
                            font.family: Theme.fontMono.family
                            font.pixelSize: Theme.fontMicro.pixelSize
                            font.letterSpacing: 1.5
                        }
                        Item { Layout.fillWidth: true }
                        Text {
                            text: balCard.totalCredits.toLocaleString(Qt.locale(I18n.uiLocaleName()), 'f', 0)
                            color: balCard.totalCredits <= 0 ? Colors.statusError
                                 : balCard.totalCredits < Constants.lowCreditThreshold ? Colors.statusWarning
                                 : Colors.textPrimary
                            font.family: Theme.fontMono.family
                            font.pixelSize: Theme.fontTitle.pixelSize
                            font.weight: Font.Bold
                        }
                    }

                    // Free-credits row (spent before paid credits)
                    RowLayout {
                        visible: Auth.bonusBalance > 0
                        Layout.fillWidth: true
                        spacing: 6
                        Text {
                            text: qsTr("FREE")
                            color: Colors.textMuted
                            font.family: Theme.fontMono.family
                            font.pixelSize: Theme.fontMicro.pixelSize
                            font.letterSpacing: 1.5
                        }
                        Rectangle {
                            radius: Theme.radiusFull
                            color: Colors.statusSuccess10
                            border.color: Colors.statusSuccess30
                            border.width: 1
                            implicitWidth: bonusLbl.implicitWidth + 10
                            implicitHeight: 16
                            Text {
                                id: bonusLbl
                                anchors.centerIn: parent
                                text: "+" + Auth.bonusBalance.toLocaleString(Qt.locale(I18n.uiLocaleName()), 'f', 0)
                                color: Colors.statusSuccess
                                font.family: Theme.fontMono.family
                                font.pixelSize: Theme.fontMicro.pixelSize
                                font.weight: Font.Bold
                            }
                        }
                        Text {
                            text: qsTr("used before paid credits")
                            color: Colors.textMuted
                            font.pixelSize: Theme.fontMicro.pixelSize
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                        }
                    }

                    // Low-balance nudge (total balance, matching the number above)
                    Text {
                        visible: balCard.totalCredits <= 0
                        text: qsTr("You're out of credits — top up to keep morphing.")
                        color: Colors.statusWarning
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }
                }

                MouseArea {
                    id: balMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.requestTopUp() // shared with the "Top up credits" row
                }
            }

            // ── Actions ── (explicit height: ColumnLayout+Repeater implicit is 0)
            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingSm
                Layout.rightMargin: Theme.spacingSm
                Layout.topMargin: 2
                Layout.bottomMargin: Theme.spacingXs
                Layout.preferredHeight: actionsRep.count * 36 + Math.max(0, actionsRep.count - 1) * 2
                spacing: 2

                Repeater {
                    id: actionsRep
                    model: [
                        { label: qsTr("Top up credits"), action: "buy", icon: "credit-card", external: false, accent: true },
                        { label: qsTr("Account & usage"), action: "account", icon: "gauge", external: false },
                        { label: qsTr("What's new"), action: "whatsnew", icon: "sparkles", external: false },
                        { label: qsTr("Help"), action: "help", icon: "help-circle", external: false },
                        { label: qsTr("Settings"), action: "settings", icon: "settings", external: false },
                        { label: qsTr("Join our Discord"), action: "discord", icon: "messages-square", external: true }
                    ]
                    delegate: Rectangle {
                        id: rowRect
                        required property var modelData
                        required property int index
                        Layout.fillWidth: true
                        height: 36
                        radius: Theme.radiusSm
                        readonly property bool broke: modelData.action === "buy"
                                                      && (Auth.creditBalance + Auth.bonusBalance) <= 0
                        // Keyboard-accessible menu row: Tab to it, Return/Space
                        // activates, Up/Down move between rows, focus ring shown.
                        activeFocusOnTab: true
                        Accessible.role: Accessible.Button
                        Accessible.name: modelData.label
                        Keys.onReturnPressed: { root._menuKeysUsed = true; itemMa.clicked(null) }
                        Keys.onSpacePressed: { root._menuKeysUsed = true; itemMa.clicked(null) }
                        Keys.onUpPressed: {
                            root._menuKeysUsed = true
                            if (index > 0)
                                actionsRep.itemAt(index - 1).forceActiveFocus()
                            else if (balCard.visible)
                                balCard.forceActiveFocus()
                            else
                                signoutRow.forceActiveFocus()
                        }
                        Keys.onDownPressed: {
                            root._menuKeysUsed = true
                            var n = actionsRep.itemAt(index + 1)
                            if (n)
                                n.forceActiveFocus()
                            else
                                signoutRow.forceActiveFocus()
                        }
                        FocusRing { shown: rowRect.activeFocus; ringRadius: Theme.radiusSm }
                        color: itemMa.containsMouse || rowRect.activeFocus
                               ? (modelData.accent
                                  ? (broke ? Colors.statusWarning10 : Colors.accent10)
                                  : Colors.overlay50)
                               : Colors.transparent
                        border.width: rowRect.activeFocus ? 1 : 0
                        border.color: Colors.focusRing

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spacingSm
                            anchors.rightMargin: Theme.gapCard
                            spacing: Theme.gapCard

                            // Hex icon badge
                            HexBadge {
                                size: 26
                                iconName: modelData.icon
                                iconSize: 13
                                lineWidth: 1
                                lineColor: itemMa.containsMouse
                                           ? (modelData.accent
                                              ? (broke ? Colors.statusWarning40 : Colors.accent30)
                                              : Colors.surfaceBorder)
                                           : Colors.surfaceBorderSubtle
                                fillColor: itemMa.containsMouse
                                           ? (modelData.accent
                                              ? (broke ? Colors.statusWarning20 : Colors.accent12)
                                              : Colors.overlay60)
                                           : Colors.surfaceElevated
                                iconColor: modelData.accent
                                         ? (broke ? Colors.statusWarning : Colors.accentHover)
                                         : (itemMa.containsMouse ? Colors.textSecondary : Colors.textMuted)
                            }

                            Text {
                                Layout.fillWidth: true
                                text: modelData.label
                                color: modelData.accent
                                     ? (broke ? Colors.statusWarning : Colors.accentHover)
                                     : (itemMa.containsMouse ? Colors.textPrimary : Colors.textSecondary)
                                font.pixelSize: Theme.fontMono.pixelSize
                                font.weight: modelData.accent ? Font.Bold : Font.Normal
                                elide: Text.ElideRight
                            }
                            Icon {
                                visible: modelData.external
                                name: "external-link"
                                size: 12
                                color: Colors.textMuted40
                            }
                        }

                        MouseArea {
                            id: itemMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                accountMenu.close()
                                switch (modelData.action) {
                                case "settings": root.openSettings(); break
                                case "buy": root.requestTopUp(); break
                                case "account": App.openAccountUsage(); break
                                case "discord": Backend.openExternal(Constants.urlDiscord); break
                                case "help": root.openHelp(); break
                                case "whatsnew": root.openWhatsNew(); break
                                }
                            }
                        }
                    }
                }
            }

            // ── Divider + sign out ──
            Rectangle { Layout.fillWidth: true; height: 1; color: Colors.surfaceBorderSubtle }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingSm
                Layout.rightMargin: Theme.spacingSm
                Layout.topMargin: Theme.spacingXs
                Layout.bottomMargin: 6
                spacing: 2

                Rectangle {
                    id: signoutRow
                    Layout.fillWidth: true
                    height: 36
                    radius: Theme.radiusSm
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Sign out")
                    Keys.onReturnPressed: { root._menuKeysUsed = true; signoutMa.clicked(null) }
                    Keys.onSpacePressed: { root._menuKeysUsed = true; signoutMa.clicked(null) }
                    Keys.onUpPressed: {
                        root._menuKeysUsed = true
                        var last = actionsRep.itemAt(actionsRep.count - 1)
                        if (last)
                            last.forceActiveFocus()
                        else if (balCard.visible)
                            balCard.forceActiveFocus()
                    }
                    Keys.onDownPressed: {
                        root._menuKeysUsed = true
                        if (balCard.visible)
                            balCard.forceActiveFocus()
                        else if (actionsRep.count > 0)
                            actionsRep.itemAt(0).forceActiveFocus()
                    }
                    FocusRing { shown: signoutRow.activeFocus; ringRadius: Theme.radiusSm }
                    color: signoutMa.containsMouse || signoutRow.activeFocus ? Colors.statusError10 : Colors.transparent
                    border.width: signoutRow.activeFocus ? 1 : 0
                    border.color: Colors.focusRing

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.spacingSm
                        anchors.rightMargin: Theme.gapCard
                        spacing: Theme.gapCard

                        HexBadge {
                            size: 26
                            iconName: "log-out"
                            iconSize: 13
                            lineWidth: 1
                            lineColor: signoutMa.containsMouse ? Colors.statusError40 : Colors.surfaceBorderSubtle
                            fillColor: signoutMa.containsMouse ? Colors.statusError20 : Colors.surfaceElevated
                            iconColor: signoutMa.containsMouse ? Colors.statusError
                                     : Colors.statusError60
                        }
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Sign out")
                            color: signoutMa.containsMouse ? Colors.statusError
                                 : Colors.statusError60
                            font.pixelSize: Theme.fontMono.pixelSize
                        }
                    }

                    MouseArea {
                        id: signoutMa
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            accountMenu.close()
                            // Destructive (stops session + camera) — confirm first.
                            signOutConfirm.open()
                        }
                    }
                }
            }
        }
    }

    ConfirmDialog {
        id: signOutConfirm
        objectName: "signOutConfirm"
        modalId: "sign-out-confirm"
        title: qsTr("Sign out?")
        message: qsTr("This stops any running swap and turns the camera off.")
        confirmText: qsTr("Sign out")
        destructive: true
        onAccepted: Auth.signOut()
    }
}
